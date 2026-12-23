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

/// Who runs on what: a model and an effort for each role, and a place for the ones that build.
private func workflowRolesChecks() throws {
    // Nothing is set until someone sets it, so an update switches nobody's models.
    var team = WorkflowTeam()
    check(team.roles.isEmpty && team.designerHost == nil, "no role has a model until one is chosen")
    team.useSuggested()
    expectEqual(WorkflowRole.allCases.map { "\($0.rawValue) \(team.runsOn($0).model?.rawValue ?? "-") \(team.runsOn($0).effort?.rawValue ?? "-")" },
                ["lead opus high", "scout opus high", "builder sonnet medium", "designer sonnet high", "reviewer opus xhigh"], "the suggested models and efforts")
    check(team.host == .subagents && team.designerHost == .sessions, "and places")
    let saved = try JSONEncoder().encode(team)
    check(String(decoding: saved, as: UTF8.self).contains(#""scout":{"#), "roles are saved by name")
    expectEqual(try JSONDecoder().decode(WorkflowTeam.self, from: saved), team, "and read back")
    for role in WorkflowRole.allCases { team.set(role, to: WorkflowRunsOn()) }
    check(team.roles.isEmpty, "clearing every role leaves nothing behind")

    // A file written by hand, or by another version.
    let byHand = #"{"isOn":true,"host":"herdr","designerHost":"moon","roles":{"builder":{"model":"haiku","effort":"low"},"scout":{"model":"opus","effort":"max"},"potter":{"model":"opus"},"reviewer":7}}"#
    let read = try JSONDecoder().decode(WorkflowTeam.self, from: Data(byHand.utf8))
    expectEqual(read.roles, [.scout: WorkflowRunsOn(model: .opus)], "Haiku, low effort, unknown roles and nonsense read as not set, and the rest is kept")
    check(read.isOn && read.host == .herdr && read.designerHost == nil, "and so is the team's own part")

    // What Review says.
    var before = Workflow.standard
    before.team.isOn = true
    var after = before
    after.team.useSuggested()
    expectEqual(WorkflowDiff.changes(from: before, to: after),
                ["Builder runs in: Subagents", "Designer runs in: Claude app sessions", "Lead: Opus, high effort", "Scout: Opus, high effort",
                 "Builder: Sonnet, medium effort", "Designer: Sonnet, high effort", "Reviewer: Opus, extra high effort"], "Review names every role that changes")
    expectEqual(WorkflowDiff.changes(from: after, to: before),
                ["Builder runs in: Automatic", "Designer runs in: the same as Builder", "Lead: not set", "Scout: same as the lead", "Builder: same as the lead",
                 "Designer: same as the lead", "Reviewer: same as the lead"], "and every one that's cleared")
    var half = before
    half.team.set(.builder, to: WorkflowRunsOn(model: .opus))
    half.team.set(.scout, to: WorkflowRunsOn(effort: .xhigh))
    expectEqual(WorkflowDiff.changes(from: before, to: half), ["Scout: extra high effort", "Builder: Opus"], "a role can have only one of the two")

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
    check(led.first?.contains("Pass the model and effort every time you start a worker") == true && led.first?.contains("What the owner asks for in a task wins, for that task only") == true
          && led.first?.contains("Where your app can't give a worker what's named here, say so") == true, "the lead is told to pass them on, that the person's word wins, and what to do where an app can't")
    expectEqual(Array(led.dropFirst()), [
        "- Lead: opus at high effort. That's you. If you know you run on something else, say so in one line when you split, and carry on.",
        "- Scout: opus at high effort.",
        "- Builder: sonnet at medium effort.",
        "- Designer, for a lane that is mostly what people see: sonnet at high effort, in sessions (each in its own Claude app session).",
        "- Reviewer: opus at xhigh effort."], "then each role, in the words the tools take")
    check(WorkflowServing.text(after, playbook: book).contains("Host for build workers: subagents. Otherwise you are the lead"), "and the host a lead's skill looks for is still there")

    // With Graphitree's short instructions, where every worker is a subagent.
    after.team.leadSkill = nil
    expectEqual(said(after).dropFirst(4).first, "- Designer, for a lane that is mostly what people see: sonnet at high effort.", "the short instructions name no place")
    check(WorkflowServing.text(after, playbook: book).contains("\"Builder · …\" for a lane, \"Designer · …\" for a lane that is mostly what people see."), "and Designer is one of the names a worker can have")
    check(!WorkflowServing.text(before, playbook: book).contains("Designer"), "only once Designers differ from Builders")

    // Only what's set, and only the workers this team can have.
    var some = after
    some.team.leadSkill = "run-team"
    for role in WorkflowRole.allCases { some.team.set(role, to: WorkflowRunsOn()) }
    expectEqual(Array(said(some).dropFirst()), ["- Designer, for a lane that is mostly what people see: in sessions (each in its own Claude app session)."], "a place alone is said")
    some.team.designerHost = nil
    expectEqual(said(some), [], "with nothing set, nothing is said")
    some.team.set(.scout, to: WorkflowRunsOn(model: .opus))
    some.team.set(.reviewer, to: WorkflowRunsOn(effort: .high))
    expectEqual(Array(said(some).dropFirst()), ["- Scout: opus.", "- Reviewer: your own model at high effort."], "half a setting says only that half")
    func roles(_ split: WorkflowSplit, _ stations: [String]) -> [String] {
        var narrowed = after
        for id in stations { if let index = narrowed.index(of: id) { narrowed.stations[index].split = split } }
        return said(narrowed).dropFirst().map { String($0.dropFirst(2).prefix { $0 != ":" && $0 != "," }) }
    }
    expectEqual(roles(.never, ["build"]), ["Lead", "Scout", "Reviewer"], "no lanes, no one to build them")
    expectEqual(roles(.never, ["shape", "review"]), ["Lead", "Builder", "Designer"], "no read-only workers, no one to look or review")

    // The notes under the table: what won't run as it's set.
    let needsSkill = "Graphitree's short instructions use subagents. Herdr tabs and Claude app sessions need a skill that knows how to run them: pick one below."
    let openHere = "Open the lead in the Claude app. From Herdr it can't start Claude app sessions, so those workers become subagents."
    var placed = WorkflowTeam()
    expectEqual(placed.placeNotes(hasLanes: true), [], "Automatic needs no note")
    placed.useSuggested()
    expectEqual(placed.placeNotes(hasLanes: true), [needsSkill], "with the short instructions, a place needs a skill first")
    expectEqual(placed.placeNotes(hasLanes: false), [], "and with no lanes, nobody runs there")
    placed.leadSkill = "run-team"
    expectEqual(placed.placeNotes(hasLanes: true), [openHere], "the suggested table says where to open the lead")
    placed.set(.designer, to: WorkflowRunsOn(model: .sonnet, effort: .xhigh))
    expectEqual(placed.placeNotes(hasLanes: true), [openHere, "A Claude app session can't go above its lead. Designer is set higher, so it runs as a subagent."], "effort above the lead's is said")
    placed.set(.lead, to: WorkflowRunsOn(model: .sonnet, effort: .xhigh))
    placed.set(.designer, to: WorkflowRunsOn(model: .opus))
    placed.host = .sessions
    placed.set(.builder, to: WorkflowRunsOn(model: .opus, effort: .medium))
    expectEqual(placed.placeNotes(hasLanes: true).last, "A Claude app session can't go above its lead. Builder and Designer are set higher, so they run as subagents.", "so is a model above it, for both")
    placed.designerHost = nil
    expectEqual(placed.placeNotes(hasLanes: true).last, "A Claude app session can't go above its lead. Builder and Designer are set higher, so they run as subagents.", "a Designer with no place of its own runs where Builders do")
    placed.set(.lead, to: WorkflowRunsOn())
    expectEqual(placed.placeNotes(hasLanes: true), [openHere], "with the lead not set, there's nothing to hold them against")
    placed.host = .herdr
    expectEqual(placed.placeNotes(hasLanes: true), [], "Herdr takes any model")
}
