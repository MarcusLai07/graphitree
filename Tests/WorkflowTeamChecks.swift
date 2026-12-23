import Foundation

// Checks for the workflow's work mode: one session or a team, the skills for all work, what
// older playbooks read as, what AI tools read, and a served repo that's set apart. Everything
// happens in made-up repos in a temporary folder. Called from main.swift.

func workflowTeamChecks() throws {
    let manager = FileManager.default
    let base = manager.temporaryDirectory.appendingPathComponent("graphitree-team-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: base) }
    let out = base.appendingPathComponent("graphify-out")
    try manager.createDirectory(at: out, withIntermediateDirectories: true)
    let store = WorkflowServing.storeURL(out)

    // The default, and playbooks from before there were teams.
    let standard = Workflow.standard
    check(!standard.team.isOn && standard.team.workers == 3 && standard.team.host == .auto && standard.team.leadSkill == nil, "the default workflow runs as one session")
    expectEqual(standard.splitStations.map(\.id), ["shape", "build", "review"], "a team may split Shape, Build and Review by default")
    expectEqual(standard.splitStations.map(\.split), [.read, .lanes, .read], "Shape and Review read-only, Build by lane")
    let before = #"{"stations":[{"id":"shape","name":"Shape"},{"id":"build","name":"Build"},{"id":"glaze","name":"Glaze"}]}"#
    let old = try JSONDecoder().decode(Workflow.self, from: Data(before.utf8))
    check(old.team == WorkflowTeam() && old.always.isEmpty, "a workflow saved before teams reads as one session")
    expectEqual(old.stations.map(\.split), [.read, .lanes, .never], "and its stations split as the default's do")
    let odd = #"{"stations":[{"id":"build","name":"Build","split":"never"}],"always":[" house-habits ","house-habits",""],"team":{"isOn":true,"workers":40,"host":"somewhere","leadSkill":"  "}}"#
    let tidied = try JSONDecoder().decode(Workflow.self, from: Data(odd.utf8))
    check(tidied.team.isOn && tidied.team.workers == 5 && tidied.team.host == .auto && tidied.team.leadSkill == nil, "odd team values are brought into range")
    check(tidied.stations[0].split == .never && tidied.always == ["house-habits"], "a station set to never split stays so, and names for all work are tidied")

    func skill(_ name: String, _ about: String) -> PlaybookSkill {
        var skill = PlaybookSkill(name: name)
        skill.description = about
        skill.body = "Body."
        return skill
    }
    var draft = skill("glaze-notes", "Notes on glazes.")
    draft.drafted = true
    var book = Playbook()
    book.skills = [skill("write-spec", "Write the design first."), skill("run-team", "How to lead."), skill("house-habits", "How we work."), draft]
    var workflow = standard
    if let shape = workflow.index(of: "shape") { workflow.stations[shape].skills = ["write-spec"] }
    workflow.always = ["house-habits", "glaze-notes"]
    workflow.team.isOn = true
    workflow.team.workers = 2
    book.workflow = workflow
    expectEqual(try JSONDecoder().decode(Workflow.self, from: JSONEncoder().encode(workflow)), workflow, "the team settings are saved and read back")

    // What AI tools read.
    let solo = WorkflowServing.text(standard, playbook: Playbook())
    check(!solo.contains("Work mode") && !solo.contains("For all work"), "as one session, the text says nothing of teams")
    let short = WorkflowServing.text(workflow, playbook: book)
    let top = short.components(separatedBy: "\n").prefix(40).joined(separator: "\n")
    check(top.contains("\n\nUp to 2 workers at once. A split is allowed at Shape (read-only workers), Build (one worker per lane) and Review (read-only workers). Otherwise you are the lead"), "a team's section says how many workers, where, and who leads")
    check(top.contains("Lanes: none") && top.contains("no push until they ask") && top.contains("that it starts no other worker or session, and reports what more is needed instead"), "with no skill for the lead, Graphitree's instructions are all near the top")
    check(top.contains("## Work mode: team\nIf another session started you, you are not the lead, unless its brief names you one. Do your piece and start nothing: no worker, no session, and no card or proposal for one, even where your app invites every session to offer follow-ups. Put what more is needed and what is still open in your report, and the session that started you decides.\n\n"), "first of all, a session another one started is told it doesn't lead and starts nothing")
    check(top.contains("- One lead, its workers, and nothing below them: only you start workers, and every decision comes back to you. The one exception is a task of two unrelated pieces, each big enough for workers of its own, that share no files and no decisions. Then start one lead per piece, named \"Lead · <piece>\". Its brief says it's a lead, how many workers it may use, that it starts no leads, and that its questions come to you. The most workers at once, 2, is the total across them."), "there's one lead, with one exception, and the limit is for all of them together")
    check(top.contains("- When you split, first rename this session \"Lead · <task>\" if your app has a tool for that. Then name each worker by role, its area or lane, and the task: \"Scout · store · stock list\" for looking things up, \"Reviewer · …\" for a review, \"Builder · …\" for a lane."), "the lead and its workers are named by role first, in the wording that was tested")
    check(top.contains("## For all work\nSkills: `house-habits` (How we work.)."), "skills for all work are listed, drafts left out")
    check((short.range(of: "## Work mode")?.lowerBound ?? short.endIndex) < (short.range(of: "## 1. Orient")?.lowerBound ?? short.startIndex), "both come before the stations")
    var pair = workflow
    pair.team.workers = 1
    let pairText = WorkflowServing.text(pair, playbook: book)
    check(pairText.contains("every decision comes back to you.") && !pairText.contains("one lead per piece"), "with one worker at most, there's nothing for a second lead to share")
    workflow.team.leadSkill = "run-team"
    let led = WorkflowServing.text(workflow, playbook: book)
    check(led.contains("Host for build workers: auto (start them with what this app has: Herdr tabs, Claude app sessions or subagents). Otherwise you are the lead: load the `run-team` skill first, before you shape, write a plan, build a plan or review. If you were already told your work mode, follow that."), "with a skill for the lead, the text names it, in the wording that was tested")
    check(led.contains("## Work mode: team\nIf another session started you, you are not the lead"), "and a session another one started is told first here too")
    check(!led.contains("Lanes: none") && !led.contains("name each worker") && !led.contains("One lead, its workers"), "and leaves the how to the skill")
    let hosts = WorkflowTeam.Host.allCases.map { host in
        var set = workflow
        set.team.host = host
        return WorkflowServing.text(set, playbook: book).components(separatedBy: "Host for build workers: ").last?.components(separatedBy: " Otherwise you are the lead").first ?? ""
    }
    expectEqual(hosts, ["auto (start them with what this app has: Herdr tabs, Claude app sessions or subagents).", "subagents.", "herdr (each in its own Herdr tab).", "sessions (each in its own Claude app session)."], "each host starts with the word the lead's skill looks for, then says what it means")
    check(WorkflowServing.text(workflow, playbook: book, linked: ["write-spec"]).contains("Lanes: none"), "a lead's skill that isn't linked here falls back to the short instructions")
    check(WorkflowServing.text(workflow, playbook: book, linked: ["write-spec"], own: ["run-team"]).contains("load the `run-team` skill first"), "unless the repo has its own skill with that name")
    check(!WorkflowServing.text(workflow, playbook: book, team: false).contains("Work mode"), "a repo set to one session hears nothing of teams")
    var quiet = workflow
    quiet.team.isOn = false
    check(WorkflowServing.text(quiet, playbook: book, team: true).contains("## Work mode: team"), "and one set to a team does, whatever the workflow says")
    var whole = workflow
    for index in whole.stations.indices { whole.stations[index].split = .never }
    check(!WorkflowServing.text(whole, playbook: book).contains("Work mode"), "with no station to split, there's no team")
    var readers = workflow
    readers.team.leadSkill = nil
    if let build = readers.index(of: "build") { readers.stations[build].split = .never }
    let readersText = WorkflowServing.text(readers, playbook: book)
    check(!readersText.contains("Lanes section") && readersText.contains("A read-only worker gets") && readersText.contains("\"Reviewer · …\"") && !readersText.contains("Builder"), "with no lanes allowed, the text leaves lanes out")

    // Which skills are served, and the diff.
    expectEqual(WorkflowServing.uses(workflow).map(\.skill), ["house-habits", "glaze-notes", "write-spec", "run-team"], "for all work first, then the stations', then the lead's")
    expectEqual(WorkflowServing.servable(quiet, playbook: book).map(\.name), ["house-habits", "write-spec", "run-team"], "the lead's skill is served in either mode, and drafts aren't")
    let changes = WorkflowDiff.changes(from: standard, to: readers)
    check(changes.contains("Runs as a team") && changes.contains("Most workers at once: 2") && changes.contains("Build in a team: never split") && changes.contains("For all work: house-habits, glaze-notes"), "the preview says what changes about the team")
    expectEqual(WorkflowDiff.changes(from: standard, to: standard), [], "and nothing when nothing does")

    // A prompt's change leaves the team alone.
    var reply = WorkflowChat.modelJSONObject(workflow)
    var stations = reply["stations"] as? [[String: Any]] ?? []
    stations[3]["name"] = "Make"
    reply["stations"] = stations
    var never = workflow
    if let build = never.index(of: "build") { never.stations[build].split = .never }
    let proposal = WorkflowChat.proposal(from: ["reply": "Renamed it.", "workflow": reply], base: never)
    check(proposal.workflow?.team == never.team && proposal.workflow?.always == never.always && proposal.workflow?.station("build")?.split == .never, "a prompt's change keeps the team settings, the skills for all work and each station's split")
    expectEqual(proposal.changes, ["Renamed Build to Make"], "and shows only what was asked for")

    // Renaming a skill follows it there too.
    var renamed = book
    renamed.workflow = workflow
    for (known, name) in [("run-team", "lead-team"), ("house-habits", "habits")] {
        guard let index = renamed.skills.firstIndex(where: { $0.name == known }) else { continue }
        renamed.skills[index].name = name
        _ = renamed.carrySkillRename(of: renamed.skills[index].id, from: known)
    }
    check(renamed.workflow?.team.leadSkill == "lead-team" && renamed.workflow?.always == ["habits", "glaze-notes"], "a renamed skill stays the lead's, or for all work")

    // A served repo, set apart.
    let repo = WorkflowServing.standard(base.appendingPathComponent("personal/kiln").path)
    try manager.createDirectory(atPath: repo, withIntermediateDirectories: true)
    for arguments in [["init", "-q", repo], ["-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-q", "--allow-empty", "-m", "start"]] {
        let made = try ProcessRunner.run("/usr/bin/git", arguments, timeout: 30)
        check(made.status == 0, "made-up repo: git \(arguments.first ?? "")")
    }
    book.workflow = workflow
    try PlaybookFile.save(book, to: out)
    try WorkflowServing.writeStore(workflow: workflow, playbook: book, outDirectory: out)
    let personal = FolderPurpose.defaults.first { $0.id == "personal" }
    let plan = WorkflowServing.plan(workflow: workflow, playbook: book, repo: repo, project: "personal/kiln", purpose: personal, own: [], covers: [:], store: store)
    expectEqual(plan.serve.map(\.skill), ["house-habits", "write-spec", "run-team"], "a served repo gets the skills for all work and the lead's as well")
    expectEqual(plan.serve.map { $0.use.words(in: workflow) }, ["for all work", "at Shape", "for the lead"], "each saying where it's used")
    var serving = WorkflowServing.Book()
    serving.repos[repo] = try WorkflowServing.apply(plan, repo: repo, covers: [:], previous: nil).record
    serving.repos[repo]?.project = "personal/kiln"
    serving.repos[repo]?.skillPurpose = "personal"
    try WorkflowServing.save(serving, to: out)
    check(WorkflowServing.isTeam(workflow, repo: serving.repos[repo]), "a served repo follows the workflow")
    try WorkflowServing.setTeam(false, repo: repo, outDirectory: out)
    let apart = WorkflowServing.load(from: out).repos[repo]
    check(apart?.team == false && !WorkflowServing.isTeam(workflow, repo: apart), "until it's set to one session")
    if let shape = workflow.index(of: "shape") { workflow.stations[shape].skills = [] }
    book.workflow = workflow
    WorkflowServing.keepCurrent(workflow: workflow, playbook: book, outDirectory: out)
    let current = WorkflowServing.load(from: out).repos[repo]
    check(current?.team == false && current?.links.contains(".agents/skills/write-spec") == false, "which stays when its links change")

    // Worktrees follow their repo, wherever they are.
    let inside = repo + "/.claude/worktrees/one", outside = WorkflowServing.standard(base.appendingPathComponent("elsewhere/two").path)
    for (path, branch) in [(inside, "one"), (outside, "two")] {
        let made = try ProcessRunner.run("/usr/bin/git", ["-C", repo, "worktree", "add", "-q", path, "-b", branch], timeout: 30)
        check(made.status == 0, "made-up worktree \(branch)")
    }
    let found = WorkflowServing.load(from: out)
    check(found.repo(containing: inside)?.path == repo && found.repo(containing: outside + "/src")?.path == repo, "a session in a worktree is in its served repo, in the repo's folder or outside it")
    check(found.repo(containing: base.appendingPathComponent("elsewhere").path) == nil, "and one beside it isn't")

    try workflowRolesChecks()
}

/// Who runs on what and where: a model, an effort and a place for each role, and what this Mac can offer.
private func workflowRolesChecks() throws {
    let gpt = WorkflowModel("codex/gpt-6.3-astra")!
    // Nothing is set until someone sets it, so an update switches nobody's models.
    var team = WorkflowTeam()
    check(team.roles.isEmpty, "no role has a model until one is chosen")
    team.host = .herdr
    team.useSuggested()
    expectEqual(WorkflowRole.allCases.map { "\($0.rawValue) \(team.runsOn($0).model?.id ?? "-") \(team.runsOn($0).effort?.rawValue ?? "-") \(team.host(of: $0).rawValue)" },
                ["lead opus high herdr", "scout opus high herdr", "builder sonnet medium herdr", "designer sonnet high sessions", "reviewer opus xhigh herdr"], "the suggested table leaves the one place for workers alone")
    check(team.isSuggested(), "and is recognised, wherever workers open")
    var noApp = WorkflowTeam()
    noApp.useSuggested(claudeApp: false)
    check(noApp.host(of: .designer) == .auto && noApp.runsOn(.designer).model == .sonnet && noApp.isSuggested(claudeApp: false), "without the Claude app, Designers open where the others do")
    team.set(.builder, to: WorkflowRunsOn(model: gpt, effort: .max))
    let saved = try JSONEncoder().encode(team)
    check(String(decoding: saved, as: UTF8.self).contains(#""scout":{"#), "roles are saved by name")
    expectEqual(try JSONDecoder().decode(WorkflowTeam.self, from: saved), team, "and read back, another AI's model too")
    for role in WorkflowRole.allCases { team.set(role, to: WorkflowRunsOn()) }
    check(team.roles.isEmpty, "clearing every role leaves nothing behind")

    // A file written by hand, or by another version. A model's name ends up in a command, so it's a plain name or nothing.
    let byHand = #"{"isOn":true,"host":"herdr","roles":{"builder":{"model":"haiku","effort":"low"},"scout":{"model":"opus","effort":"ultra","host":"moon"},"designer":{"model":"codex/gpt-6; rm x"},"lead":{"model":"codex/"},"potter":{"model":"opus"},"reviewer":7}}"#
    let read = try JSONDecoder().decode(WorkflowTeam.self, from: Data(byHand.utf8))
    expectEqual(read.roles, [.scout: WorkflowRunsOn(model: .opus)], "Haiku, low effort, unknown roles and nonsense read as not set, and the rest is kept")
    check(read.isOn && read.host == .herdr, "and so is the team's own part")
    expectEqual(["codex/-m", "codex/a b", "codex/\(String(repeating: "a", count: 65))", "potter/x", "claude/haiku", ""].filter { WorkflowModel($0) != nil }, [], "a flag, a space, a long name and an unknown AI aren't models")

    // Before roles, the place was only for the workers that build.
    let older = try JSONDecoder().decode(WorkflowTeam.self, from: Data(#"{"isOn":true,"host":"sessions"}"#.utf8))
    expectEqual(WorkflowRole.allCases.dropFirst().map { older.host(of: $0) }, [.subagents, .sessions, .sessions, .subagents], "a file from before roles keeps Scouts and Reviewers where they were")
    func again(_ team: WorkflowTeam) throws -> WorkflowTeam { try JSONDecoder().decode(WorkflowTeam.self, from: JSONEncoder().encode(team)) }
    var edited = older
    edited.workers = 5
    expectEqual(try again(again(edited)), edited, "and still does after an edit, saved and read back twice")
    var everyone = WorkflowTeam()
    everyone.host = .herdr
    expectEqual(try again(everyone), everyone, "while a new team that opens everyone in Herdr isn't taken for an older file")
    let ledFrom = try JSONDecoder().decode(WorkflowTeam.self, from: Data(#"{"roles":{"lead":{"model":"opus","host":"herdr"}}}"#.utf8))
    expectEqual(ledFrom.runsOn(.lead), WorkflowRunsOn(model: .opus), "a place for the lead means nothing, so it isn't kept")
    let left = try JSONDecoder().decode(WorkflowTeam.self, from: Data(#"{"isOn":true,"host":"auto"}"#.utf8))
    check(left.roles.isEmpty, "and one that left it to the lead still does")

    // A Claude session and the Claude app run only Claude, so GPT beside a Claude lead opens in Herdr.
    var mixed = WorkflowTeam()
    mixed.host = .subagents
    mixed.set(.builder, to: WorkflowRunsOn(model: gpt))
    mixed.set(.designer, to: WorkflowRunsOn(model: gpt, host: .sessions))
    expectEqual(WorkflowRole.allCases.dropFirst().map { mixed.host(of: $0) }, [.subagents, .herdr, .herdr, .subagents], "GPT workers beside a Claude lead open in Herdr, wherever the others do")
    mixed.set(.lead, to: WorkflowRunsOn(model: gpt))
    expectEqual(WorkflowRole.allCases.dropFirst().map { mixed.host(of: $0) }, [.subagents, .subagents, .herdr, .subagents], "beside a GPT lead they can stay inside it, but not in the Claude app")
    mixed.set(.scout, to: WorkflowRunsOn(model: .opus))
    check(mixed.host(of: .scout) == .herdr, "and there a Claude worker is the one that needs Herdr")

    // What this Mac can offer.
    let home = try checkFolder("worker-ais")
    defer { try? FileManager.default.removeItem(at: home) }
    func write(_ text: String, _ path: String, runs: Bool = false) throws {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
        if runs { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
    }
    try write("#!/bin/sh\n", ".local/bin/claude", runs: true)
    try write("#!/bin/sh\n", ".local/bin/codex", runs: true)
    var here = WorkflowChoices.read(home: home.path)
    expectEqual(here.models.map(\.ai), [.claude], "an AI that AI Models doesn't list as connected isn't offered, though its command is here")
    expectEqual(here.models.first?.options.map(\.model.title), ["Sonnet", "Opus", "Fable"], "Claude's models, without Haiku")
    try write(AgentSetup.applying(AgentSetup.block(guidePath: "/made/up/guide.md", root: "/made/up"), to: ""), ".codex/AGENTS.md")
    here = WorkflowChoices.read(home: home.path)
    check(here.models.map(\.ai) == [.claude, .codex] && here.models.last?.options.isEmpty == true, "once it's connected it is, with no models until Codex has listed them")
    // The shape Codex saves its account's models in.
    func level(_ name: String) -> String { #"{"effort":"\#(name)","description":"…"}"# }
    func listed(_ slug: String, _ visibility: String, _ levels: [String], _ priority: Int) -> String {
        #"{"slug":"\#(slug)","display_name":"\#(slug.uppercased())","visibility":"\#(visibility)","priority":\#(priority),"default_reasoning_level":"low","supported_reasoning_levels":[\#(levels.map(level).joined(separator: ","))]}"#
    }
    let models = [listed("gpt-5.5", "list", ["low", "medium", "high", "xhigh"], 14),
                  listed("gpt-6.3-astra", "list", ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"], 1),
                  listed("codex-auto-review", "hide", ["low", "medium"], 43), #"{"slug":7}"#].joined(separator: ",")
    try write(#"{"fetched_at":"2026-12-24T00:00:00Z","etag":"x","models":[\#(models)]}"#, ".codex/models_cache.json")
    try write("#!/bin/sh\n", ".local/bin/hc", runs: true)
    try write("#!/bin/sh\n", ".local/bin/herdr-app", runs: true)
    here = WorkflowChoices.read(home: home.path)
    expectEqual(here.models.last?.options.map { "\($0.model.id) \($0.efforts.map(\.rawValue))" } ?? [],
                [#"codex/gpt-6.3-astra ["medium", "high", "xhigh", "max"]"#, #"codex/gpt-5.5 ["medium", "high", "xhigh"]"#], "Codex's own list, best first, without the hidden ones or the efforts that start more agents")
    expectEqual(here.models.last?.options.map(\.model.title) ?? [], ["GPT-6.3 Astra", "GPT-5.5"], "named as the Usage page names them")
    check(here.hasHerdr, "Herdr is here when both its commands are")

    // A menu's efforts are the picked model's.
    let short = WorkflowModel("codex/gpt-5.5")!
    var picked = WorkflowTeam()
    picked.set(.builder, to: WorkflowRunsOn(model: gpt, effort: .max))
    expectEqual(here.efforts(for: .builder, in: picked), [.medium, .high, .xhigh, .max], "GPT-6.3 Astra goes to max")
    picked.setModel(short, for: .builder, choices: here)
    expectEqual(picked.runsOn(.builder), WorkflowRunsOn(model: short, effort: .xhigh), "a model that stops lower takes the effort down with it")
    picked.set(.scout, to: WorkflowRunsOn(effort: .max))
    picked.setModel(short, for: .lead, choices: here)
    check(here.efforts(for: .scout, in: picked).last == .xhigh && picked.runsOn(.scout).effort == .xhigh, "a role on the lead's model follows the lead's efforts")
    picked.setModel(nil, for: .lead, choices: here)
    check(here.efforts(for: .scout, in: picked).last == .max, "and with no model set, every effort is there")

    // What a menu offers.
    func offered(_ role: WorkflowRole, _ choices: WorkflowChoices, _ team: WorkflowTeam = WorkflowTeam()) -> [String] { choices.models(for: role, in: team).flatMap { $0.options.map(\.model.title) } }
    expectEqual(offered(.builder, here), ["Sonnet", "Opus", "Fable", "GPT-6.3 Astra", "GPT-5.5"], "with both connected, either can be picked")
    var bare = here
    bare.hasHerdr = false
    expectEqual(offered(.builder, bare), ["Sonnet", "Opus", "Fable"], "without Herdr, a worker beside a Claude lead is on Claude")
    expectEqual(offered(.lead, bare), ["Sonnet", "Opus", "Fable", "GPT-6.3 Astra", "GPT-5.5"], "and the lead can be any, since you open it yourself")
    bare.hasClaudeApp = false
    expectEqual(bare.hosts(keeping: nil), [.subagents, .auto], "a place that isn't on this Mac isn't offered")
    expectEqual(bare.hosts(keeping: .herdr), [.herdr, .subagents, .auto], "unless it's the one that's set")

    // The places a row offers. The first follows the one setting.
    func rows(_ role: WorkflowRole, _ team: WorkflowTeam) -> [String] { full.places(for: role, in: team).map(\.title) }
    var full = here
    full.hasClaudeApp = true
    var row = WorkflowTeam()
    row.host = .subagents
    expectEqual(rows(.builder, row), ["As above: Inside the lead's session", "Claude app sub-sessions", "Herdr terminals", "Inside the lead's session", "Let the lead choose"], "a worker on the lead's AI can open anywhere")
    row.set(.builder, to: WorkflowRunsOn(model: gpt, host: .sessions))
    expectEqual(rows(.builder, row), [], "one on another AI has no choice")
    row.set(.lead, to: WorkflowRunsOn(model: gpt))
    expectEqual(rows(.builder, row), ["As above: Inside the lead's session", "Herdr terminals", "Inside the lead's session", "Let the lead choose"], "beside a GPT lead it has one again, without the Claude app")
    check(full.place(of: .builder, in: row) == .herdr, "and shows where it really opens")
    row.host = .sessions
    row.set(.builder, to: WorkflowRunsOn())
    expectEqual(rows(.builder, row).first, "Herdr terminals instead", "one that follows a place it can't use says where it goes")
    check(full.place(of: .builder, in: row) == nil && rows(.lead, row).isEmpty, "while still following it, and the lead has no place to pick")

    // What Review says.
    var before = Workflow.standard
    before.team.isOn = true
    var after = before
    after.team.host = .herdr
    after.team.useSuggested()
    expectEqual(WorkflowDiff.changes(from: before, to: after),
                ["Where workers open: Herdr terminals", "Lead: Opus, high effort", "Scout: Opus, high effort", "Builder: Sonnet, medium effort",
                 "Designer: Sonnet, high effort, opens as a Claude app sub-session", "Reviewer: Opus, extra high effort"], "Review names the place and every role that changes")
    expectEqual(WorkflowDiff.changes(from: after, to: before),
                ["Where workers open: Let the lead choose", "Lead: not set", "Scout: same as the lead", "Builder: same as the lead",
                 "Designer: same as the lead, opens where the lead chooses", "Reviewer: same as the lead"], "and every one that's cleared")
    var half = before
    half.team.set(.builder, to: WorkflowRunsOn(model: gpt))
    half.team.set(.scout, to: WorkflowRunsOn(effort: .max))
    half.team.set(.reviewer, to: WorkflowRunsOn(host: .subagents))
    expectEqual(WorkflowDiff.changes(from: before, to: half), ["Scout: max effort", "Builder: GPT-6.3 Astra, opens in a Herdr terminal", "Reviewer: runs inside the lead's session"], "a role can have only one of the three, and GPT's place is said")
    // A worker that moves is said, whatever moved it.
    func moves(_ from: WorkflowTeam, _ change: (inout WorkflowTeam) -> Void) -> [String] {
        var (old, new) = (before, before)
        old.team = from
        new.team = from
        change(&new.team)
        return WorkflowDiff.changes(from: old, to: new)
    }
    var olderInHerdr = older
    olderInHerdr.host = .herdr
    expectEqual(moves(olderInHerdr) { $0.set(.reviewer, to: WorkflowRunsOn()) }, ["Reviewer: opens in a Herdr terminal"], "a Reviewer that leaves the lead's session, by going back to the one setting")
    expectEqual(moves(olderInHerdr) { $0.useSuggested() },
                ["Lead: Opus, high effort", "Scout: Opus, high effort, runs inside the lead's session", "Builder: Sonnet, medium effort",
                 "Designer: Sonnet, high effort, opens as a Claude app sub-session", "Reviewer: Opus, extra high effort, runs inside the lead's session"], "Use Suggested leaves Scouts and Reviewers where they were")
    var inside = WorkflowTeam()
    inside.host = .subagents
    inside.set(.builder, to: WorkflowRunsOn(model: .sonnet))
    expectEqual(moves(inside) { $0.set(.lead, to: WorkflowRunsOn(model: gpt)) }, ["Lead: GPT-6.3 Astra", "Builder: Sonnet, opens in a Herdr terminal"], "a Builder that a new lead sends to Herdr")
    var inApp = WorkflowTeam()
    inApp.host = .sessions
    expectEqual(moves(inApp) { $0.set(.lead, to: WorkflowRunsOn(model: gpt)) },
                ["Lead: GPT-6.3 Astra", "Scout: opens in a Herdr terminal", "Builder: opens in a Herdr terminal", "Designer: opens in a Herdr terminal", "Reviewer: opens in a Herdr terminal"], "and everyone the Claude app can't run any more")
    expectEqual(moves(inApp) { $0.host = .subagents }, ["Where workers open: Inside the lead's session"], "but not one by one when the one setting says it")
    expectEqual(moves(inApp) { $0 = inApp }, [], "and nothing is said when nothing changed")
    var pinned = WorkflowTeam()
    pinned.host = .herdr
    pinned.set(.lead, to: WorkflowRunsOn(model: gpt))
    pinned.set(.scout, to: WorkflowRunsOn(model: .opus, host: .sessions))
    check(moves(pinned) { $0.host = .sessions; $0.set(.lead, to: WorkflowRunsOn(model: .opus)) }.contains("Scout: Opus, opens as a Claude app sub-session"), "a Scout with its own place moves on its own account")
    expectEqual(moves(inApp) { $0.leadSkill = "run-team" }, ["How to lead: run-team, so workers open where they're set"], "a skill for the lead moves everyone the short instructions kept inside")
    var skilled = inApp
    skilled.leadSkill = "run-team"
    expectEqual(moves(skilled) { $0.leadSkill = nil }, ["How to lead: Graphitree's short instructions, so every worker runs inside the lead's session"], "and leaving it brings them back")
    expectEqual(moves(inside) { $0.leadSkill = "run-team" }, ["How to lead: run-team"], "which isn't said where nobody moves")

    // What the lead reads, with a skill that says how to lead.
    var book = Playbook()
    var skill = PlaybookSkill(name: "run-team")
    skill.description = "How to lead."
    skill.body = "Body."
    book.skills = [skill]
    after.team.leadSkill = "run-team"
    func said(_ workflow: Workflow) -> [String] {
        let lines = WorkflowServing.text(workflow, playbook: book).components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("Who runs on what") }) else { return [] }
        return Array(lines[start...].prefix { !$0.isEmpty })
    }
    let led = said(after)
    check(led.first?.contains("Pass the model and effort every time you start a worker") == true && led.first?.contains("Open each one in the place its line names.") == true
          && led.first?.contains("What the owner asks for in a task wins, for that task only") == true
          && led.first?.contains("Where your app can't give a worker what's named here, say so") == true, "the lead is told to pass them on and where, that the person's word wins, and what to do where an app can't")
    expectEqual(Array(led.dropFirst()), [
        "- Lead: opus at high effort. That's you. If you know you run on something else, say so in one line when you split, and carry on.",
        "- Scout: opus at high effort, in herdr (its own Herdr terminal).",
        "- Builder: sonnet at medium effort, in herdr (its own Herdr terminal).",
        "- Designer, for a lane that is mostly what people see: sonnet at high effort, in sessions (its own Claude app session).",
        "- Reviewer: opus at xhigh effort, in herdr (its own Herdr terminal)."], "then each role, in the words the tools take, with its place")
    check(WorkflowServing.text(after, playbook: book).contains("Host for build workers: herdr (each in its own Herdr tab). Otherwise you are the lead"), "and the host a lead's skill looks for is still there")
    var either = after
    either.team.host = .subagents
    either.team.set(.builder, to: WorkflowRunsOn(model: gpt, effort: .high))
    expectEqual(Array(said(either).dropFirst(2).prefix(2)), ["- Scout: opus at high effort, in subagents (inside your own session).",
                                                          "- Builder: gpt-6.3-astra on Codex at high effort, in herdr (its own Herdr terminal)."], "a GPT worker is named with its tool and the place it needs")
    check(WorkflowServing.text(either, playbook: book).contains("Host for build workers: herdr (each in its own Herdr tab)."), "and the host for build workers says the same as the Builder's line")

    // With Graphitree's short instructions, where every worker is a subagent.
    after.team.leadSkill = nil
    expectEqual(said(after).dropFirst(4).first, "- Designer, for a lane that is mostly what people see: sonnet at high effort.", "the short instructions name no place")
    check(!(said(after).first ?? "").contains("in the place"), "and don't send the lead to one")
    check(WorkflowServing.text(after, playbook: book).contains("\"Builder · …\" for a lane, \"Designer · …\" for a lane that is mostly what people see."), "and Designer is one of the names a worker can have")
    check(!WorkflowServing.text(before, playbook: book).contains("Designer"), "only once something is set")

    // Only what's set, and only the workers this team can have.
    var some = before
    some.team.leadSkill = "run-team"
    expectEqual(said(some), [], "with nothing set, nothing is said")
    some.team = older
    some.team.leadSkill = "run-team"
    expectEqual(said(some), [], "nor for a file from before roles, whose place the host line already gives")
    some.team = WorkflowTeam()
    some.team.isOn = true
    some.team.leadSkill = "run-team"
    some.team.host = .herdr
    expectEqual(Array(said(some).dropFirst()), [
        "- Scout: your own model and effort, in herdr (its own Herdr terminal).", "- Builder: your own model and effort, in herdr (its own Herdr terminal).",
        "- Designer, for a lane that is mostly what people see: your own model and effort, in herdr (its own Herdr terminal).",
        "- Reviewer: your own model and effort, in herdr (its own Herdr terminal)."], "a place alone is said, once Scouts and Reviewers have one, and what isn't set is the lead's own")
    some.team.host = .auto
    some.team.set(.scout, to: WorkflowRunsOn(model: .opus))
    some.team.set(.reviewer, to: WorkflowRunsOn(effort: .high))
    some.team.set(.builder, to: WorkflowRunsOn(model: gpt))
    let ownChoice = said(some)
    expectEqual(Array(ownChoice.dropFirst()), [
        "- Scout: opus at your own effort.", "- Builder: gpt-6.3-astra on Codex at your own effort, in herdr (its own Herdr terminal).",
        "- Designer, for a lane that is mostly what people see: your own model and effort, wherever your app can start it.", "- Reviewer: your own model at high effort."], "the half that isn't set is the lead's own, and the lead chooses where")
    // Tested with real sessions: told only "your own effort", two of two leads at high guessed low. With the command, three of three passed on theirs.
    let ownEffort = "Your own effort is what `printenv CLAUDE_EFFORT` prints: don't guess it, and if it prints nothing, leave the effort out."
    check(ownChoice.first?.contains(ownEffort) == true && !(led.first ?? "").contains("CLAUDE_EFFORT"), "with an effort left to the lead, it's told how to know its own")
    check(WorkflowServing.text(some, playbook: book).contains("Host for build workers: herdr (each in its own Herdr tab)."), "and the host for build workers is the Builder's here too")
    some.team.set(.builder, to: WorkflowRunsOn())
    check(said(some).first?.contains("in the place") == false, "with no place named, none is asked for")
    // With the short instructions, a Designer nobody set follows the lead, as the tab says, and not the Builder.
    var plain = before
    plain.team.set(.builder, to: WorkflowRunsOn(model: .sonnet, effort: .medium))
    expectEqual(Array(said(plain).dropFirst(3).prefix(1)), ["- Designer, for a lane that is mostly what people see: your own model and effort."], "a Designer that isn't set doesn't get the Builder's model")
    check(WorkflowServing.text(plain, playbook: book).contains("\"Designer · …\" for a lane that is mostly what people see."), "and the lead knows to name one")
    some = before
    some.team.leadSkill = "run-team"
    some.team.host = .herdr
    some.team.set(.builder, to: WorkflowRunsOn(host: .subagents))
    some.team.set(.designer, to: WorkflowRunsOn(host: .subagents))
    check(said(some).contains("- Designer, for a lane that is mostly what people see: your own model and effort, in subagents (inside your own session)."), "one with a place of its own is told it, the same as the Builder's or not")
    func roles(_ split: WorkflowSplit, _ stations: [String]) -> [String] {
        var narrowed = after
        for id in stations { if let index = narrowed.index(of: id) { narrowed.stations[index].split = split } }
        return said(narrowed).dropFirst().map { String($0.dropFirst(2).prefix { $0 != ":" && $0 != "," }) }
    }
    expectEqual(roles(.never, ["build"]), ["Lead", "Scout", "Reviewer"], "no lanes, no one to build them")
    expectEqual(roles(.never, ["shape", "review"]), ["Lead", "Builder", "Designer"], "no read-only workers, no one to look or review")

    // The notes under the table: what won't run as it's set.
    let needsSkill = "Graphitree's short instructions run every worker inside the lead's session. To open them anywhere else, pick a skill that knows how, under How to lead."
    let openHere = "Open the lead in the Claude app. From Herdr or a terminal it can't open sub-sessions, so those workers run inside its own session."
    here.hasClaudeApp = true
    var placed = before
    func notes(_ choices: WorkflowChoices? = nil) -> [String] { (choices ?? here).notes(for: placed) }
    expectEqual(notes(), [], "nothing set needs no note")
    placed.team.useSuggested()
    expectEqual(notes(), [needsSkill], "with the short instructions, a place needs a skill first")
    placed.team.leadSkill = "run-team"
    expectEqual(notes(), [openHere], "the suggested table says where to open the lead")
    placed.team.set(.designer, to: WorkflowRunsOn(model: .sonnet, effort: .xhigh, host: .sessions))
    expectEqual(notes(), [openHere, "A Claude app sub-session can't go above its lead. Designer is set higher, so it runs inside the lead's session."], "effort above the lead's is said")
    placed.team.host = .sessions
    placed.team.set(.lead, to: WorkflowRunsOn(model: .sonnet, effort: .xhigh))
    expectEqual(notes().last, "A Claude app sub-session can't go above its lead. Scout and Reviewer are set higher, so they run inside the lead's session.", "so is a model above it, for any worker")
    placed.team.set(.lead, to: WorkflowRunsOn())
    expectEqual(notes(), [openHere], "with the lead not set, there's nothing to hold them against")
    placed.team.host = .herdr
    placed.team.set(.designer, to: WorkflowRunsOn(model: gpt))
    expectEqual(notes(), [], "Herdr takes any model")
    // What this Mac lacks.
    var without = here
    without.models.removeLast()
    expectEqual(notes(without), ["Designer is set to GPT-6.3 Astra, and Codex isn't connected on this Mac. Connect it in AI Models, or pick another model."], "a saved model whose AI isn't connected is said")
    placed.team.set(.designer, to: WorkflowRunsOn(model: WorkflowModel("codex/gpt-4")!))
    expectEqual(notes(), ["Designer is set to GPT-4, which Codex doesn't list for your account. Pick another model."], "so is one Codex no longer has")
    placed.team.set(.designer, to: WorkflowRunsOn())
    without = here
    without.hasHerdr = false
    expectEqual(notes(without), ["Herdr isn't on this Mac, so Scout, Builder, Designer and Reviewer can't open there. Install it, or pick another place or model."], "so is a place that isn't here")
    placed.team.host = .subagents
    expectEqual(notes(without), ["Only the lead can be on GPT for now: a GPT worker opens in Herdr, which isn't on this Mac."], "and why GPT isn't offered to workers")
    without = here
    without.models[1].options = []
    expectEqual(notes(without), ["Codex is connected, but it hasn't listed its models on this Mac yet. Run it once, then come back."], "or to anyone")
    // An effort the model doesn't have, from a file.
    placed.team.host = .herdr
    placed.team.set(.builder, to: WorkflowRunsOn(model: short, effort: .max))
    expectEqual(notes(), ["Builder is set to max effort, which GPT-5.5 doesn't have. Pick another."], "an effort its model doesn't have is said")
    placed.team.set(.builder, to: WorkflowRunsOn(model: short))
    placed.team.set(.lead, to: WorkflowRunsOn(model: .opus, effort: .max))
    expectEqual(notes(), ["Builder follows the lead to max effort, which GPT-5.5 doesn't have. Pick one for it."], "and one it only follows")
    placed.team.set(.lead, to: WorkflowRunsOn())
    // The short instructions can't send anyone to Herdr, so a GPT worker can't run at all.
    placed.team.leadSkill = nil
    placed.team.set(.builder, to: WorkflowRunsOn(model: gpt))
    expectEqual(notes(), [needsSkill + " Until then, Builder can't run on GPT."], "with the short instructions, a worker on another AI is named")
    placed.team = before.team
    // Codex and no Claude.
    without = here
    without.models.removeFirst()
    without.hasHerdr = false
    expectEqual(notes(without), ["Lead isn't set, so it counts as Claude, which isn't connected on this Mac. Set Lead to a GPT model, and the others can be on GPT too."], "with only Codex, the lead comes first")
    placed.team.set(.lead, to: WorkflowRunsOn(model: gpt))
    expectEqual(notes(without), [], "and then nothing is in the way")
    placed.team = before.team
    // The app without its command: AI Models lists it, and there's nothing here to start a worker with.
    without = here
    without.models.removeLast()
    without.withoutCommand = [.codex]
    let findCodex = "Codex is connected, but Graphitree can't find its codex command, which starts a worker. Install Codex's command line tool, then come back."
    expectEqual(notes(without), [findCodex], "an AI without its command says so")
    placed.team.set(.builder, to: WorkflowRunsOn(model: gpt))
    check(notes(without).contains(findCodex) && !notes(without).contains { $0.contains("Connect it in AI Models") }, "without sending anyone to connect what is connected")
    placed.team = before.team
    let appOnly = try checkFolder("apps-without-commands")
    defer { try? FileManager.default.removeItem(at: appOnly) }
    for (app, instructions) in [("Codex.app", ".codex/AGENTS.md"), ("Claude.app", ".claude/CLAUDE.md")] {
        try FileManager.default.createDirectory(at: appOnly.appendingPathComponent("Applications/" + app), withIntermediateDirectories: true)
        let file = appOnly.appendingPathComponent(instructions)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AgentSetup.applying(AgentSetup.block(guidePath: "/made/up/guide.md", root: "/made/up"), to: "").write(to: file, atomically: true, encoding: .utf8)
    }
    let apps = WorkflowChoices.read(home: appOnly.path)
    check(apps.models.contains { $0.ai == .claude } && !apps.withoutCommand.contains(.claude), "the Claude app starts workers itself, so it needs no command")
    // A Mac with Codex in a shared folder has the command whatever the made-up home says.
    if ToolLocator.command(["codex"], home: appOnly.path) == nil {
        check(!apps.models.contains { $0.ai == .codex } && apps.withoutCommand == [.codex], "Codex's app doesn't")
    }
    expectEqual(notes(WorkflowChoices(models: [], hasHerdr: true, hasClaudeApp: true)), ["No AI that can run a worker is connected on this Mac. Connect Claude Code or Codex in AI Models, and their models show here."], "with none at all, it says what to connect")
}
