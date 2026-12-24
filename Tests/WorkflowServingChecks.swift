import Foundation

// Checks for serving the workflow to repos: skills on stations, the skills store, which skills a
// repo gets, the links, the notice and .git/info/exclude, updating and stopping, and what AI tools
// read. Everything happens in made-up repos in a temporary folder. Called from main.swift.

func workflowServingChecks() throws {
    let manager = FileManager.default
    let base = manager.temporaryDirectory.appendingPathComponent("graphitree-serving-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: base) }
    let out = base.appendingPathComponent("graphify-out")
    try manager.createDirectory(at: out, withIntermediateDirectories: true)
    let store = WorkflowServing.storeURL(out)

    func makeRepo(_ name: String) throws -> String {
        let path = base.appendingPathComponent("personal/\(name)").path
        try manager.createDirectory(atPath: path, withIntermediateDirectories: true)
        let made = try ProcessRunner.run("/usr/bin/git", ["init", "-q", path], timeout: 30)
        check(made.status == 0, "made-up repo \(name) is a git repo")
        return path
    }
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    func write(_ text: String, _ path: String) throws {
        try manager.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    // Skills on stations.
    let stationJSON = #"{"id":"glaze","name":"Glaze","skills":[" kiln-check ","kiln-check","",3]}"#
    let readStation = try JSONDecoder().decode(WorkflowStation.self, from: Data(stationJSON.utf8))
    expectEqual(readStation.skills, [], "a skills list with something unreadable in it reads as none")
    let tidyJSON = #"{"id":"glaze","name":"Glaze","skills":[" kiln-check ","kiln-check",""]}"#
    expectEqual(try JSONDecoder().decode(WorkflowStation.self, from: Data(tidyJSON.utf8)).skills, ["kiln-check"], "skill names are trimmed, and blanks and repeats dropped")
    expectEqual(try JSONDecoder().decode(WorkflowStation.self, from: Data(#"{"id":"glaze","name":"Glaze"}"#.utf8)).skills, [], "a station saved before skills reads with none")

    var spec = PlaybookSkill(name: "write-spec")
    spec.description = "Write the design before building."
    spec.body = "Say the problem first."
    spec.files = [SkillFile(path: "templates/spec.md", text: "# Spec\n")]
    var slices = PlaybookSkill(name: "plan-slices")
    slices.description = "Cut approved work into slices."
    slices.body = "One check per slice."
    var draft = PlaybookSkill(name: "glaze-notes")
    draft.description = "Notes on glazes."
    draft.body = "Body."
    draft.drafted = true
    var personal = PlaybookSkill(name: "kiln-habits")
    personal.description = "How the owner works on personal repos."
    personal.body = "Body."
    personal.reach = .personal
    var claudeOnly = PlaybookSkill(name: "review-pass")
    claudeOnly.description = "Review a change before merging."
    claudeOnly.body = "Read the diff."
    claudeOnly.claudeOnly = true
    var book = Playbook()
    book.skills = [spec, slices, draft, personal, claudeOnly]
    var workflow = Workflow.standard
    func setSkills(_ id: String, _ names: [String]) {
        if let index = workflow.index(of: id) { workflow.stations[index].skills = names }
    }
    setSkills("shape", ["write-spec", "missing-skill"])
    setSkills("plan", ["plan-slices", "glaze-notes"])
    setSkills("build", ["kiln-habits", "review-pass"])
    setSkills("prove", ["write-spec"])
    book.workflow = workflow

    check(WorkflowDiff.changes(from: .standard, to: workflow).contains("Shape uses write-spec, missing-skill"), "the diff says which skills a station uses")
    var renamed = WorkflowChat.modelJSONObject(workflow)
    var stations = renamed["stations"] as? [[String: Any]] ?? []
    stations[1]["name"] = "Shaping"
    renamed["stations"] = stations
    let renameProposal = WorkflowChat.proposal(from: ["reply": "Renamed it.", "workflow": renamed], base: workflow)
    expectEqual(renameProposal.workflow?.station("shape")?.skills, ["write-spec", "missing-skill"], "a prompt's change keeps each station's skills, which the model never sees")
    check(!WorkflowChat.modelJSON(workflow).contains("write-spec"), "the model isn't shown skills")

    // The store.
    expectEqual(WorkflowServing.servable(workflow, playbook: book).map(\.name), ["write-spec", "plan-slices", "kiln-habits", "review-pass"], "drafts and missing skills aren't served, and a skill on two stations counts once")
    try WorkflowServing.writeStore(workflow: workflow, playbook: book, outDirectory: out)
    expectEqual(read(store.appendingPathComponent("write-spec/SKILL.md").path), spec.skillText, "the store holds SKILL.md as a repo gets it")
    expectEqual(read(store.appendingPathComponent("write-spec/templates/spec.md").path), "# Spec\n", "and the skill's other files")
    check(!manager.fileExists(atPath: store.appendingPathComponent("glaze-notes").path), "a draft isn't in the store")
    var fewer = workflow
    if let index = fewer.index(of: "plan") { fewer.stations[index].skills = [] }
    try WorkflowServing.writeStore(workflow: fewer, playbook: book, outDirectory: out)
    check(!manager.fileExists(atPath: store.appendingPathComponent("plan-slices").path), "a skill no station uses leaves the store")
    try WorkflowServing.writeStore(workflow: workflow, playbook: book, outDirectory: out)
    expectEqual(((try? manager.contentsOfDirectory(atPath: store.path)) ?? []).filter { $0.hasPrefix(".") }, [], "writing the store leaves nothing half-made")

    // A personal repo with one skill of its own.
    let kiln = try makeRepo("kiln")
    try write("---\nname: kiln-review\ndescription: Review changes before merge.\n---\n\nCheck it.\n", kiln + "/.claude/skills/kiln-review/SKILL.md")
    let own = WorkflowServing.ownSkills(in: kiln, store: store)
    expectEqual(own.map(\.name), ["kiln-review"], "a repo's own skills are found")
    expectEqual(own.first?.description, "Review changes before merge.", "with their descriptions")

    let covers = ["kiln-review": "build", "not-a-skill": "plan"]
    let plan = WorkflowServing.plan(workflow: workflow, playbook: book, repo: kiln, project: "personal/kiln", purpose: .personal, own: own, covers: covers, store: store)
    expectEqual(plan.serve.map(\.skill), ["write-spec", "plan-slices"], "stations its own skills leave empty get Graphitree's skills")
    expectEqual(plan.serve.first?.use, .station("shape"), "a skill on two stations is served for the first")
    expectEqual(plan.serve.first?.links, [
        WorkflowServing.Link(path: ".agents/skills/write-spec", target: store.appendingPathComponent("write-spec").path),
        WorkflowServing.Link(path: ".claude/skills/write-spec", target: "../../.agents/skills/write-spec"),
    ], "each skill is linked for every tool, and for Claude Code through the first link")
    expectEqual(Set(plan.skipped.map(\.skill)), ["missing-skill", "glaze-notes", "kiln-habits", "review-pass"], "the rest are left out")
    check(plan.skipped.first { $0.skill == "kiln-habits" }?.reason.contains("covered by this repo's own kiln-review") == true, "a station its own skill covers gets none of Graphitree's")
    check(plan.skipped.first { $0.skill == "glaze-notes" }?.reason.contains("draft") == true, "a draft is left out, and says why")
    expectEqual(plan.notice, .create("AGENTS.md"), "a repo with no agent file gets a new AGENTS.md")
    expectEqual(plan.exclude, [".agents/skills/write-spec", ".claude/skills/write-spec", ".agents/skills/plan-slices", ".claude/skills/plan-slices"], "the links are kept out of git, and the new file isn't")
    let sharedPlan = WorkflowServing.plan(workflow: workflow, playbook: book, repo: kiln, project: "work/kiln", purpose: .personal, own: own, covers: covers, store: store, isShared: true)
    expectEqual(sharedPlan.exclude, plan.exclude + ["AGENTS.md"], "where others share the repo, the new file is kept out too")

    let uncovered = WorkflowServing.plan(workflow: workflow, playbook: book, repo: kiln, project: "personal/kiln", purpose: .personal, own: own, covers: [:], store: store)
    expectEqual(uncovered.serve.map(\.skill), ["write-spec", "plan-slices", "kiln-habits", "review-pass"], "with no station covered, it gets every ready skill")
    expectEqual(uncovered.serve.last?.links, [WorkflowServing.Link(path: ".claude/skills/review-pass", target: store.appendingPathComponent("review-pass").path)], "a skill for Claude Code alone is linked only for it")
    let theirs = WorkflowServing.plan(workflow: workflow, playbook: book, repo: kiln, project: "personal/kiln", purpose: nil, own: own, covers: [:], store: store)
    check(theirs.skipped.first { $0.skill == "kiln-habits" }?.reason.contains("personal repos only") == true, "a skill for personal repos stays out of someone else's")

    // Serving it.
    let served = try WorkflowServing.apply(plan, repo: kiln, covers: ["kiln-review": "build"], previous: nil, now: Date(timeIntervalSince1970: 1_800_000_000))
    expectEqual(served.problems, [], "serving a made-up repo goes cleanly")
    expectEqual(try manager.destinationOfSymbolicLink(atPath: kiln + "/.agents/skills/write-spec"), store.appendingPathComponent("write-spec").path, "the link points at the store")
    expectEqual(read(kiln + "/.claude/skills/write-spec/SKILL.md"), spec.skillText, "Claude Code's link reaches the skill")
    expectEqual(read(kiln + "/AGENTS.md"), WorkflowServing.noticeText + "\n", "the new AGENTS.md holds the notice")
    check(WorkflowServing.noticeText.contains("`graphitree workflow`") && WorkflowServing.noticeText.contains("`get_workflow`"), "the notice points at the live workflow")
    expectEqual(served.record.links, plan.exclude, "the record lists the links")
    check(served.record.madeNoticeFile && served.record.notice == "AGENTS.md", "the record says Graphitree made AGENTS.md")
    let exclude = read(try WorkflowServing.excludeURL(repo: kiln).path) ?? ""
    check(exclude.contains(WorkflowServing.excludeHeader + "\n/.agents/skills/write-spec\n") && !exclude.contains("/AGENTS.md"), ".git/info/exclude lists them")
    let status = try ProcessRunner.run("/usr/bin/git", ["-C", kiln, "status", "--porcelain", "--untracked-files=all"], timeout: 30).output
    check(!status.contains("write-spec") && !status.contains("plan-slices"), "git doesn't see the links")
    check(status.contains("?? AGENTS.md"), "and shows the new AGENTS.md as a change, so it isn't a hidden step")
    check(status.contains("kiln-review"), "but still sees the repo's own files")
    expectEqual(WorkflowServing.ownSkills(in: kiln, store: store).map(\.name), ["kiln-review"], "served links don't count as the repo's own skills")

    var serving = WorkflowServing.Book()
    serving.repos[WorkflowServing.standard(kiln)] = served.record
    try WorkflowServing.save(serving, to: out)
    expectEqual(WorkflowServing.load(from: out), serving, "the record of served repos reads back")
    expectEqual(WorkflowServing.load(from: out).repo(containing: kiln + "/src/app")?.path, WorkflowServing.standard(kiln), "a folder inside a served repo finds it")
    check(WorkflowServing.load(from: out).repo(containing: kiln + "-glaze") == nil, "a folder that only starts with its name doesn't")
    try Data("not json".utf8).write(to: out.appendingPathComponent(WorkflowServing.recordName))
    expectEqual(WorkflowServing.load(from: out).repos.count, 0, "an unreadable record reads as no repos")
    // A save won't replace one: SafetyChecks has that.
    try FileManager.default.removeItem(at: out.appendingPathComponent(WorkflowServing.recordName))
    try WorkflowServing.save(serving, to: out)

    let again = WorkflowServing.plan(workflow: workflow, playbook: book, repo: kiln, project: "personal/kiln", purpose: .personal, own: own, covers: served.record.covers, store: store)
    expectEqual(again.notice, .present("AGENTS.md"), "the notice is written once")
    expectEqual(WorkflowServing.waiting(served.record, plan: again), [], "a freshly served repo has nothing waiting")
    expectEqual(WorkflowServing.broken(served.record, plan: again, repo: kiln), [], "and no broken links")

    // Live: a change in the Playbook reaches the repo.
    var changed = book
    changed.skills[0].body = "Say the problem first, then the data model."
    try WorkflowServing.writeStore(workflow: workflow, playbook: changed, outDirectory: out)
    check(read(kiln + "/.agents/skills/write-spec/SKILL.md")?.contains("then the data model") == true, "a Playbook change reaches the served repo with no copying")

    // Update: a skill taken off its station.
    let trimmed = WorkflowServing.plan(workflow: fewer, playbook: book, repo: kiln, project: "personal/kiln", purpose: .personal, own: own, covers: served.record.covers, store: store)
    expectEqual(WorkflowServing.waiting(served.record, plan: trimmed), ["Take away plan-slices"], "what Update would do is said in words")
    let updated = try WorkflowServing.apply(trimmed, repo: kiln, covers: served.record.covers, previous: served.record)
    check(!WorkflowServing.exists(kiln + "/.agents/skills/plan-slices") && !WorkflowServing.exists(kiln + "/.claude/skills/plan-slices"), "Update takes the links away")
    let excludeAfter = read(try WorkflowServing.excludeURL(repo: kiln).path) ?? ""
    check(!excludeAfter.contains("plan-slices") && excludeAfter.contains("/.agents/skills/write-spec"), "and their exclude lines, keeping the rest")
    check(updated.record.notice == "AGENTS.md" && updated.record.madeNoticeFile, "an update keeps what it knew about the notice")
    try manager.removeItem(atPath: kiln + "/.agents/skills/write-spec")
    expectEqual(WorkflowServing.broken(updated.record, plan: trimmed, repo: kiln), [".agents/skills/write-spec", ".claude/skills/write-spec"], "a link that's gone counts as broken, and so does one that goes through it")

    // Stopping.
    let notes = WorkflowServing.stop(updated.record, repo: kiln)
    expectEqual(notes, [], "stopping goes cleanly")
    check(!WorkflowServing.exists(kiln + "/.claude/skills/write-spec") && !WorkflowServing.exists(kiln + "/AGENTS.md"), "stopping takes the links and its own AGENTS.md away")
    check(manager.fileExists(atPath: kiln + "/.claude/skills/kiln-review/SKILL.md"), "the repo's own skill stays")
    let excludeStopped = read(try WorkflowServing.excludeURL(repo: kiln).path) ?? ""
    check(!excludeStopped.contains("Graphitree"), "and .git/info/exclude is as it was")

    // A repo with its own AGENTS.md and a skill of the same name as one of Graphitree's.
    let glaze = try makeRepo("glaze")
    let rules = "# Glaze\n\nRun the tests before you push.\n"
    try write(rules, glaze + "/AGENTS.md")
    try write("---\nname: write-spec\ndescription: This repo's own spec skill.\n---\n\nIts way.\n", glaze + "/.agents/skills/write-spec/SKILL.md")
    let glazeOwn = WorkflowServing.ownSkills(in: glaze, store: store)
    let glazePlan = WorkflowServing.plan(workflow: workflow, playbook: book, repo: glaze, project: "personal/glaze", purpose: .personal, own: glazeOwn, covers: [:], store: store)
    check(glazePlan.skipped.first { $0.skill == "write-spec" }?.reason.contains("its own skill with that name") == true, "a skill of the same name is never linked over")
    expectEqual(glazePlan.notice, .append("AGENTS.md"), "an AGENTS.md there gets the notice at its end")
    check(!glazePlan.exclude.contains("AGENTS.md"), "an AGENTS.md that was there isn't hidden from git")
    let glazeServed = try WorkflowServing.apply(glazePlan, repo: glaze, covers: [:], previous: nil)
    expectEqual(read(glaze + "/AGENTS.md"), rules + "\n" + WorkflowServing.noticeText + "\n", "the notice follows the repo's own text after a blank line")
    expectEqual(read(glaze + "/.agents/skills/write-spec/SKILL.md")?.contains("Its way."), true, "the repo's own skill is untouched")
    _ = WorkflowServing.stop(glazeServed.record, repo: glaze)
    expectEqual(read(glaze + "/AGENTS.md"), rules, "stopping takes the notice back out")
    let reserved = try WorkflowServing.apply(glazePlan, repo: glaze, covers: [:], previous: nil)
    try (read(glaze + "/AGENTS.md") ?? "").replacingOccurrences(of: "once before you start", with: "before each task").write(toFile: glaze + "/AGENTS.md", atomically: true, encoding: .utf8)
    check(WorkflowServing.stop(reserved.record, repo: glaze).first?.contains("was changed, so it stays") == true, "a notice the person changed stays, and says so")

    // A repo served by an earlier version has the notice as it was then.
    check(WorkflowServing.noticeText.contains("For anything bigger, and for any plan or review, run `graphitree workflow`"), "a review asks for the workflow too: half of them didn't until the notice said so")
    check(WorkflowServing.earlierNotices.contains { $0.contains("For anything bigger, run `graphitree workflow`") }, "and the notice repos were served with up to 0.13.1 is still known")
    let described = MCPServer.toolList.first { $0["name"] as? String == "get_workflow" }?["description"] as? String ?? ""
    check(described.contains("and before any plan or review"), "the tool says it too, as a repo served earlier keeps the notice it has")
    check(!WorkflowServing.earlierNotices.isEmpty && !WorkflowServing.earlierNotices.contains(WorkflowServing.noticeText), "the earlier notices are kept to know them by")
    for earlier in WorkflowServing.earlierNotices {
        check(WorkflowServing.isNotice(earlier), "an earlier notice is still a notice")
        expectEqual(WorkflowServing.withoutNotice(rules + "\n" + earlier + "\n"), rules, "it's told apart from the repo's own text")
        try (rules + "\n" + earlier + "\n").write(toFile: glaze + "/AGENTS.md", atomically: true, encoding: .utf8)
        expectEqual(WorkflowServing.plan(workflow: workflow, playbook: book, repo: glaze, project: "personal/glaze", purpose: .personal, own: [], covers: [:], store: store).notice,
                    .present("AGENTS.md"), "and isn't added a second time")
        expectEqual(WorkflowServing.stop(reserved.record, repo: glaze), [], "stopping knows it")
        expectEqual(read(glaze + "/AGENTS.md"), rules, "and takes it out")
    }
    // Wherever it stands, taking it out leaves no gap.
    let more = "## Kilns\n\n\nTwo of them.\n"
    for (with, without, place) in [
        (WorkflowServing.noticeText + "\n\n" + rules, rules, "at the top"),
        (rules + "\n" + WorkflowServing.noticeText + "\n\n" + more, rules + "\n" + more, "in the middle"),
        (rules + "\n" + WorkflowServing.noticeText + "\n", rules, "at the end"),
    ] {
        try with.write(toFile: glaze + "/AGENTS.md", atomically: true, encoding: .utf8)
        _ = WorkflowServing.stop(reserved.record, repo: glaze)
        expectEqual(read(glaze + "/AGENTS.md"), without, "a notice \(place) is taken out without leaving blank lines, and the repo's own stay")
    }

    // Updating an earlier notice, where it stands.
    for (number, earlier) in WorkflowServing.earlierNotices.enumerated() {
        for (before, after) in [("", "\n\n\n" + more), (rules + "\n\n\n", "\n\n" + more), (rules + "\n", "\n"), ("\u{FEFF}caf\u{65}\u{301}\r\n", "\n\tand no last line")] {
            try Data((before + earlier + after).utf8).write(to: URL(fileURLWithPath: glaze + "/AGENTS.md"))
            check(WorkflowServing.hasEarlierNotice(in: glaze), "earlier notice \(number) is known")
            expectEqual(try WorkflowServing.updateNotice(in: glaze), "AGENTS.md", "updating it says which file changed")
            expectEqual(manager.contents(atPath: glaze + "/AGENTS.md"), Data((before + WorkflowServing.noticeText + after).utf8), "it's swapped where it stands, and every other byte stays")
            check(!WorkflowServing.hasEarlierNotice(in: glaze), "after which it isn't an earlier one")
        }
    }
    let first = WorkflowServing.earlierNotices[0]
    for (text, why) in [
        (rules + "\n" + WorkflowServing.noticeText + "\n", "today's notice"),
        (rules + "\n" + first.replacingOccurrences(of: "once before you start", with: "before each task") + "\n", "a notice the person changed"),
        (rules + "\n" + first + " Ask Clay first.\n", "one with words added to its last line"),
        (rules + "\n> " + first + "\n", "one that's quoted"),
        (rules + "\n" + first + "\n\n" + WorkflowServing.noticeText + "\n", "an earlier one beside today's"),
        (rules, "a notice that was taken out"),
    ] {
        try text.write(toFile: glaze + "/AGENTS.md", atomically: true, encoding: .utf8)
        check(!WorkflowServing.hasEarlierNotice(in: glaze), "\(why) isn't offered an update")
        expectEqual(try WorkflowServing.updateNotice(in: glaze), nil, "\(why) isn't updated")
        expectEqual(read(glaze + "/AGENTS.md"), text, "\(why) stays as it is")
    }
    try (first + "\n").write(toFile: glaze + "/AGENTS.md", atomically: true, encoding: .utf8)
    try manager.setAttributes([.posixPermissions: 0o640], ofItemAtPath: glaze + "/AGENTS.md")
    _ = try WorkflowServing.updateNotice(in: glaze)
    expectEqual(try manager.attributesOfItem(atPath: glaze + "/AGENTS.md")[.posixPermissions] as? Int, 0o640, "who may read the file stays as it was")
    // An agent file that's a link: the file itself changes, and never one outside the repo.
    let slip = try makeRepo("slip")
    try write(first + "\n", slip + "/CLAUDE.md")
    try manager.createSymbolicLink(atPath: slip + "/AGENTS.md", withDestinationPath: "CLAUDE.md")
    expectEqual(try WorkflowServing.updateNotice(in: slip), "CLAUDE.md", "a linked agent file is updated in the file it leads to")
    expectEqual(read(slip + "/CLAUDE.md"), WorkflowServing.noticeText + "\n", "which has today's notice")
    expectEqual(try manager.destinationOfSymbolicLink(atPath: slip + "/AGENTS.md"), "CLAUDE.md", "and the link is still a link")
    let elsewhere = glaze + "/shared-rules.md"
    try write(first + "\n", elsewhere)
    let bisque = try makeRepo("bisque")
    try manager.createSymbolicLink(atPath: bisque + "/AGENTS.md", withDestinationPath: elsewhere)
    check(!WorkflowServing.hasEarlierNotice(in: bisque), "a link to a file outside the repo isn't offered an update")
    expectEqual(try WorkflowServing.updateNotice(in: bisque), nil, "and isn't updated")
    expectEqual(read(elsewhere), first + "\n", "so the file outside stays as it is")

    // What the Repos tab says.
    expectEqual(WorkflowServing.earlierNoticeNote(["personal/kiln"]), "personal/kiln has an older notice. It still works, but the new one also asks for the workflow before any plan or review.", "one repo is named")
    expectEqual(WorkflowServing.earlierNoticeNote(["personal/kiln", "personal/glaze"]), "2 of your repos have an older notice: personal/kiln and personal/glaze. It still works, but the new one also asks for the workflow before any plan or review.", "several are counted and named")
    check(WorkflowServing.earlierNoticeNote(["a", "b", "c", "d", "e"]).hasPrefix("5 of your repos have an older notice: a, b, c and 2 more. "), "with a limit to how many")
    expectEqual(WorkflowServing.updatedNoticeMessage(["personal/kiln"], problems: []), "Updated the notice in personal/kiln. Commit and push it so new sessions see it.", "what was done, and what's next")
    expectEqual(WorkflowServing.updatedNoticeMessage(["personal/kiln", "personal/glaze"], problems: ["personal/slip: It's locked."]), "Updated the notice in 2 repos. Commit and push it so new sessions see it. personal/slip: It's locked.", "with what couldn't be")
    expectEqual(WorkflowServing.updatedNoticeMessage([], problems: []), "Nothing left to update.", "and nothing done says so")
    expectEqual(WorkflowServing.updatedNoticeMessage(["work/till"], problems: [], isOwn: false), "Updated the notice in work/till.", "in a shared repo, whether others get it is left to the person")

    let quartz = try makeRepo("quartz")
    try write("# Quartz\n", quartz + "/CLAUDE.md")
    expectEqual(WorkflowServing.plan(workflow: workflow, playbook: book, repo: quartz, project: "personal/quartz", purpose: .personal, own: [], covers: [:], store: store).notice,
                .append("CLAUDE.md"), "with only CLAUDE.md, the notice goes there")
    try write("x", quartz + "/.agents/skills/plan-slices")
    let taken = WorkflowServing.plan(workflow: workflow, playbook: book, repo: quartz, project: "personal/quartz", purpose: .personal, own: [], covers: [:], store: store)
    check(taken.skipped.first { $0.skill == "plan-slices" }?.reason.contains("Something is already at .agents/skills/plan-slices") == true, "a file in the way is left alone")

    // What AI tools read.
    let text = WorkflowServing.text(workflow, playbook: book)
    check(text.hasPrefix("# How work moves\n") && text.contains("## 2. Shape\nDecide what to build before building it.\nLeaves when "), "the workflow reads as stations in order, each with its job and gate")
    check(text.contains("Skills: `write-spec` (Write the design before building.)"), "a station names its skills, with what each is for")
    check(!text.contains("glaze-notes") && !text.contains("missing-skill"), "drafts and missing skills aren't named")
    check(text.contains("## Routes by size\n- Quick (Clear, small and reversible): Orient, Build, Prove."), "routes list their stations")
    let inRepo = WorkflowServing.text(workflow, playbook: book, covers: ["kiln-review": "build"], linked: ["write-spec"])
    check(inRepo.contains("Skills: this repo's own `kiln-review`."), "inside a served repo, its own skill comes first")
    check(!inRepo.contains("plan-slices"), "and only Graphitree's skills that are linked in are named")

    try PlaybookFile.save(book, to: out)
    try WorkflowServing.save(serving, to: out)
    let tools = GraphitreeTools(source: GraphSource(outDirectory: out), cwd: kiln + "/src")
    check(tools.workflow().contains("Skills: this repo's own `kiln-review`."), "graphitree workflow knows which served repo it runs in")
    let server = MCPServer(tools: tools)
    check(server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#)?.contains(#""name":"get_workflow""#) == true, "get_workflow is listed")
    let reply = server.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "get_workflow", "arguments": [:]]])
    let content = ((reply?["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
    check(content?.hasPrefix("# How work moves") == true, "get_workflow answers through MCP")
    var plain = book
    plain.workflow = nil
    try PlaybookFile.save(plain, to: out)
    check(GraphitreeTools(source: GraphSource(outDirectory: out), cwd: "/").workflow().contains("## 9. After it ships"), "with no workflow saved, tools read the default")

    // Suggesting which station a repo's skills cover.
    let found = WorkflowChat.coverage(from: ["covers": [
        ["skill": "kiln-review", "station": "review"],
        ["skill": "kiln-lint", "station": ""],
        ["skill": "made-up", "station": "build"],
        ["skill": "kiln-lint", "station": "nowhere"],
    ]], skills: [
        WorkflowServing.OwnSkill(name: "kiln-review", description: "", path: ".claude/skills/kiln-review"),
        WorkflowServing.OwnSkill(name: "kiln-lint", description: "", path: ".agents/skills/kiln-lint"),
    ], workflow: workflow)
    expectEqual(found, ["kiln-review": "review"], "only real skills and stations come back from a suggestion")
    expectEqual(WorkflowChat.looseObject("```json\n{\"covers\": []}\n```", keys: ["covers"])["covers"] as? [String], [], "a fenced answer is read")
    let coverageSchema = String(decoding: try JSONSerialization.data(withJSONObject: WorkflowChat.coverageSchemaObject), as: UTF8.self)
    let coverageArguments = WorkflowChat.cliArguments(request: "Which?", system: "s", schema: coverageSchema)
    if let tools = coverageArguments.firstIndex(of: "--tools") {
        expectEqual(coverageArguments[tools + 1], "", "the suggestion runs Claude Code with no tools")
    } else {
        check(false, "the suggestion runs Claude Code with no tools")
    }
    check(WorkflowChat.coverageInstructions(workflow, skills: [WorkflowServing.OwnSkill(name: "kiln-review", description: "Review changes.", path: "")], asksForJSON: true)
        .contains("- kiln-review: Review changes."), "the model is told each skill's description")
}

/// Serving to several repos in one go: each gets its links, notice and record, one that can't be
/// served is left as it was, and the rest go on.
func workflowServeManyChecks() throws {
    let manager = FileManager.default
    let base = manager.temporaryDirectory.appendingPathComponent("graphitree-serve-many-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: base) }
    let out = base.appendingPathComponent("graphify-out")
    try manager.createDirectory(at: out, withIntermediateDirectories: true)
    func at(_ path: String) -> String { base.appendingPathComponent(path).path }
    func read(_ path: String) -> String? { try? String(contentsOfFile: at(path), encoding: .utf8) }
    func record(_ path: String) -> WorkflowServing.Repo? { WorkflowServing.load(from: out).repos[WorkflowServing.standard(at(path))] }
    for path in ["personal/kiln", "personal/glaze", "personal/wheel", "work/orders"] {
        try manager.createDirectory(atPath: at(path), withIntermediateDirectories: true)
        let made = try ProcessRunner.run("/usr/bin/git", ["init", "-q", at(path)], timeout: 30)
        check(made.status == 0, "made-up repo \(path) is a git repo")
    }
    // A file where the second set of links goes, so this one fails after the first are made.
    try "not a folder".write(toFile: at("personal/glaze/.claude"), atomically: true, encoding: .utf8)
    try "# Wheel\n".write(toFile: at("personal/wheel/CLAUDE.md"), atomically: true, encoding: .utf8)

    var spec = PlaybookSkill(name: "write-spec")
    spec.description = "Write the design before building."
    spec.body = "Say the problem first."
    var habits = PlaybookSkill(name: "kiln-habits")
    habits.description = "How the owner works on personal repos."
    habits.body = "Body."
    habits.reach = .personal
    var workflow = Workflow.standard
    for (id, name) in [("shape", "write-spec"), ("build", "kiln-habits")] {
        if let index = workflow.index(of: id) { workflow.stations[index].skills = [name] }
    }
    var book = Playbook()
    book.skills = [spec, habits]
    book.workflow = workflow

    let requests = [
        WorkflowServing.Request(path: at("personal/kiln"), project: "personal/kiln", purpose: .personal, team: true),
        WorkflowServing.Request(path: at("personal/glaze"), project: "personal/glaze", purpose: .personal, team: true),
        WorkflowServing.Request(path: at("personal/gone"), project: "personal/gone", purpose: .personal, team: true),
        WorkflowServing.Request(path: at("personal/wheel"), project: "personal/wheel", purpose: .personal),
        WorkflowServing.Request(path: at("work/orders"), project: "work/orders", purpose: .work, isShared: true),
    ]
    let result = try WorkflowServing.serve(requests, workflow: workflow, playbook: book, outDirectory: out)
    expectEqual(result.served, [at("personal/kiln"), at("personal/wheel"), at("work/orders")], "repos that can be served are, whatever happens to the others")
    expectEqual(Set(result.problems.keys), [at("personal/glaze"), at("personal/gone")], "and the ones that can't say so")
    check(result.problems.values.allSatisfy { $0.hasPrefix("Not served: ") }, "with why")

    expectEqual(record("personal/kiln")?.team, true, "a repo set apart in the batch is recorded so")
    check(record("personal/wheel") != nil && record("personal/wheel")?.team == nil, "and one that isn't follows the workflow")
    expectEqual(record("personal/wheel")?.project, "personal/wheel", "each record has its place under the root")
    expectEqual(record("personal/kiln")?.links.count, 4, "an own repo gets the personal skill too")
    expectEqual(record("work/orders")?.links.count, 2, "a work repo doesn't")
    check(read("personal/kiln/AGENTS.md")?.contains("graphitree workflow") == true, "a repo with no agent file gets one with the notice")
    check(read("personal/wheel/CLAUDE.md")?.hasPrefix("# Wheel\n") == true && read("personal/wheel/CLAUDE.md")?.contains("graphitree workflow") == true, "one with CLAUDE.md gets the notice under what's there")
    check(read("personal/kiln/.git/info/exclude")?.contains("/AGENTS.md") == false, "an own repo's new AGENTS.md shows as a change")
    check(read("work/orders/.git/info/exclude")?.contains("/AGENTS.md") == true, "a shared repo's stays out of git's sight")

    check(record("personal/glaze") == nil && record("personal/gone") == nil, "a repo that failed isn't recorded")
    check((try? manager.destinationOfSymbolicLink(atPath: at("personal/glaze/.agents/skills/write-spec"))) == nil, "links made before it failed are taken away again")
    expectEqual(read("personal/glaze/.claude"), "not a folder", "and what was in the way is as it was")
    check(!manager.fileExists(atPath: at("personal/glaze/AGENTS.md")), "with no notice written")
    check(!manager.fileExists(atPath: at("personal/gone")), "a repo that isn't there isn't made")

    // Again: nothing is doubled, and how each runs is what this batch says.
    let again = try WorkflowServing.serve([requests[0], requests[3]].map { var next = $0; next.team = false; return next }, workflow: workflow, playbook: book, outDirectory: out)
    check(again.served.count == 2 && again.problems.isEmpty, "serving again goes through")
    expectEqual(read("personal/kiln/AGENTS.md")?.components(separatedBy: "graphitree workflow").count, WorkflowServing.noticeText.components(separatedBy: "graphitree workflow").count, "with the notice in there once")
    expectEqual(record("personal/kiln")?.team, false, "and runs as it was last told to")
}

/// Starters for repos that are only the person's follow the workflow from the start: the skills its
/// stations name are linked, not copied, and AGENTS.md carries the notice.
func workflowStarterChecks() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("graphitree-starter-serving-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: root) }
    let out = root.appendingPathComponent("graphify-out")
    try manager.createDirectory(at: out, withIntermediateDirectories: true)
    let store = WorkflowServing.storeURL(out)
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    var spec = PlaybookSkill(name: "write-spec")
    spec.description = "Write the design before building."
    spec.body = "Say the problem first."
    var slices = PlaybookSkill(name: "plan-slices")
    slices.description = "Cut approved work into slices."
    slices.body = "One check per slice."
    var book = Playbook()
    book.skills = [spec, slices]
    var workflow = Workflow.standard
    if let index = workflow.index(of: "shape") { workflow.stations[index].skills = ["write-spec"] }
    book.workflow = workflow

    let project = "personal/kiln"
    let repo = root.appendingPathComponent(project).path
    try manager.createDirectory(atPath: repo, withIntermediateDirectories: true)
    _ = try ProcessRunner.run("/usr/bin/git", ["init", "-q", repo], timeout: 30)
    let tools = [Seeds.claudeCode]
    let date = Date(timeIntervalSince1970: 1_800_000_000)

    let copied = Seeds.starter(for: project, root: root.path, purpose: .personal, playbook: book, tools: tools, date: date)
    check(copied.contains { $0.path == ".agents/skills/write-spec/SKILL.md" } && !copied.contains(where: \.isServed), "without serving, a starter copies every skill as before")
    check(!(copied.first { $0.path == "AGENTS.md" }.map { "\($0.kind)" } ?? "").contains("graphitree workflow"), "and its AGENTS.md has no workflow notice")

    let items = Seeds.starter(for: project, root: root.path, purpose: .personal, playbook: book, tools: tools, date: date, served: store)
    expectEqual(items.first { $0.path == ".agents/skills/write-spec" }, Seeds.Item(path: ".agents/skills/write-spec", kind: .link(store.appendingPathComponent("write-spec").path), isServed: true),
                "a skill a station uses is linked to the served copy")
    expectEqual(items.first { $0.path == ".claude/skills/write-spec" }, Seeds.Item(path: ".claude/skills/write-spec", kind: .link("../../.agents/skills/write-spec"), isServed: true),
                "and Claude Code's link to it is served too")
    check(!items.contains { $0.path.hasPrefix(".agents/skills/write-spec/") }, "a served skill isn't copied")
    check(items.contains { $0.path == ".agents/skills/plan-slices/SKILL.md" && !$0.isServed }, "a skill no station uses is copied as before")
    check(items.contains { $0.path == ".claude/skills/plan-slices" && !$0.isServed }, "with Claude Code's link, as before")
    guard case .file(let agents)? = items.first(where: { $0.path == "AGENTS.md" })?.kind else { check(false, "the starter has an AGENTS.md"); return }
    check(agents.contains("\n" + WorkflowServing.noticeText + "\n\n## This repo\n"), "its AGENTS.md carries the workflow notice before the repo's own section")
    check(PlaybookFile.markdown(book).contains("Skills the owner's workflow uses are linked instead of copied"), "PLAYBOOK.md says the workflow's skills are linked")
    var noStations = book
    noStations.workflow = nil
    check(!PlaybookFile.markdown(noStations).contains("linked instead of copied"), "and doesn't when no station uses one")

    try WorkflowServing.writeStore(workflow: workflow, playbook: book, outDirectory: out)
    let written = try Seeds.write(items, project: project, folder: "personal", tools: tools, root: root.path, outDirectory: out, now: date)
    let problems = WorkflowServing.recordStarter(items, written: written, repo: repo, outDirectory: out, now: date)
    expectEqual(problems, [], "recording a served starter goes cleanly")
    expectEqual(read(repo + "/.claude/skills/write-spec/SKILL.md"), spec.skillText, "the starter's served link reaches the skill")
    let record = WorkflowServing.load(from: out).repos[WorkflowServing.standard(repo)]
    expectEqual(record?.links, [".agents/skills/write-spec", ".claude/skills/write-spec"], "the starter's repo is recorded as served, with its links")
    check(record?.notice == "AGENTS.md" && record?.madeNoticeFile == false, "its AGENTS.md is the repo's, so Stop Serving won't remove it")
    let status = try ProcessRunner.run("/usr/bin/git", ["-C", repo, "status", "--porcelain", "--untracked-files=all"], timeout: 30).output
    check(!status.contains("write-spec") && status.contains("AGENTS.md") && status.contains("plan-slices"), "git sees the starter's files, but not the served links")
    if let seeded = Seeds.load(from: out).repos[project] {
        let states = Seeds.status(of: project, key: project, record: seeded, root: root.path, outDirectory: out).filter(\.isLink)
        check(!states.isEmpty && states.allSatisfy { $0.state == .unchanged }, "Starters count served links as unchanged")
    } else {
        check(false, "the starter is recorded")
    }
    let again = WorkflowServing.plan(workflow: workflow, playbook: book, repo: repo, project: project, purpose: .personal,
                                     own: WorkflowServing.ownSkills(in: repo, store: store), covers: [:], store: store)
    expectEqual(again.notice, .present("AGENTS.md"), "the starter's notice counts as written")
    expectEqual(WorkflowServing.waiting(record ?? WorkflowServing.Repo(servedAt: date), plan: again), [], "and Workflow has nothing waiting for it")
    check(WorkflowServing.ownSkills(in: repo, store: store).map(\.name) == ["plan-slices"], "the copied skill is the repo's own; the served one isn't")

    if let record {
        expectEqual(WorkflowServing.stop(record, repo: repo), [], "stopping serving a starter's repo goes cleanly")
        let left = read(repo + "/AGENTS.md") ?? ""
        check(!left.contains("graphitree workflow") && left.contains("## This repo"), "it takes only the notice out of AGENTS.md")
        check(!WorkflowServing.exists(repo + "/.agents/skills/write-spec") && WorkflowServing.exists(repo + "/.agents/skills/plan-slices/SKILL.md"), "and the served links, leaving the copies")
    }

    // A repo with its own skill of the same name keeps it, and gets no link over it.
    let glaze = "personal/glaze"
    let glazeRepo = root.appendingPathComponent(glaze).path
    try manager.createDirectory(atPath: glazeRepo + "/.agents/skills/write-spec", withIntermediateDirectories: true)
    let glazeItems = Seeds.starter(for: glaze, root: root.path, purpose: .personal, playbook: book, tools: tools, served: store)
    check(glazeItems.filter(\.isServed).allSatisfy(\.isTaken), "a served skill whose folder is there is left alone, Claude Code's link too")
}

/// Served repos follow each saved change to which skills the stations use.
func workflowKeepCurrentChecks() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("graphitree-keep-current-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: root) }
    let out = root.appendingPathComponent("graphify-out")
    try manager.createDirectory(at: out, withIntermediateDirectories: true)
    let store = WorkflowServing.storeURL(out)
    let repo = root.appendingPathComponent("personal/kiln").path
    try manager.createDirectory(atPath: repo, withIntermediateDirectories: true)
    _ = try ProcessRunner.run("/usr/bin/git", ["init", "-q", repo], timeout: 30)

    func skill(_ name: String, reach: PlaybookSkill.Reach = .everywhere) -> PlaybookSkill {
        var skill = PlaybookSkill(name: name)
        skill.description = "What \(name) is for."
        skill.body = "Steps."
        skill.reach = reach
        return skill
    }
    var book = Playbook()
    book.skills = [skill("write-spec"), skill("plan-slices"), skill("kiln-habits", reach: .personal)]
    var workflow = Workflow.standard
    func use(_ station: String, _ names: [String]) {
        if let index = workflow.index(of: station) { workflow.stations[index].skills = names }
        book.workflow = workflow
    }
    use("shape", ["write-spec"])
    try PlaybookFile.save(book, to: out)

    try WorkflowServing.writeStore(workflow: workflow, playbook: book, outDirectory: out)
    let plan = WorkflowServing.plan(workflow: workflow, playbook: book, repo: repo, project: "personal/kiln", purpose: .personal, own: [], covers: [:], store: store)
    var record = try WorkflowServing.apply(plan, repo: repo, covers: [:], previous: nil, now: Date(timeIntervalSince1970: 1_800_000_000)).record
    record.project = "personal/kiln"
    record.skillPurpose = FolderPurpose.personal.id
    var serving = WorkflowServing.Book()
    serving.repos[WorkflowServing.standard(repo)] = record
    try WorkflowServing.save(serving, to: out)
    expectEqual(WorkflowServing.load(from: out).repos.values.first?.purpose?.id, "personal", "a served repo remembers the purpose its skills go by")

    // What saving would do, told before it's done, and by the same rules.
    let key = WorkflowServing.standard(repo)
    let before = try manager.subpathsOfDirectory(atPath: root.path).filter { !$0.contains(".git/") }.sorted()
    expectEqual(WorkflowServing.effects(of: workflow, playbook: book, outDirectory: out),
                [WorkflowServing.Effect(path: key, project: "personal/kiln", lines: [])], "a repo with every link it needs has none to change")
    use("shape", [])
    use("plan", ["plan-slices", "not-in-the-playbook"])
    use("build", ["kiln-habits"])
    expectEqual(WorkflowServing.effects(of: workflow, playbook: book, outDirectory: out).first?.lines,
                ["Link plan-slices, kiln-habits", "Take away write-spec"], "the review says which links a repo gains and loses")
    expectEqual(try manager.subpathsOfDirectory(atPath: root.path).filter { !$0.contains(".git/") }.sorted(), before, "and saying so writes nothing")
    let served = WorkflowServing.load(from: out)
    var withGone = served
    withGone.repos["/made/up/gone"] = WorkflowServing.Repo(servedAt: record.servedAt)
    try WorkflowServing.save(withGone, to: out)
    expectEqual(WorkflowServing.effects(of: workflow, playbook: book, outDirectory: out).map(\.isGone), [true, false], "a repo that isn't there is said to be gone")
    try WorkflowServing.save(served, to: out)
    use("shape", ["write-spec"])

    use("plan", ["plan-slices"])
    use("build", ["kiln-habits"])
    try PlaybookFile.save(book, to: out)
    WorkflowServing.refreshStore(outDirectory: out)
    expectEqual(WorkflowServing.effects(of: workflow, playbook: book, outDirectory: out).first?.lines, [], "once it's saved nothing is left to do")
    func effect(_ name: String, _ lines: [String] = [], isGone: Bool = false) -> WorkflowServing.Effect { WorkflowServing.Effect(path: "/" + name, project: name, lines: lines, isGone: isGone) }
    expectEqual(WorkflowServing.savedSummary([]), "Saved.", "after a save with no repos, only that is said")
    expectEqual(WorkflowServing.savedSummary([effect("kiln"), effect("gone", isGone: true)]), "Saved. kiln is up to date.", "a repo that isn't there isn't called up to date")
    expectEqual(WorkflowServing.savedSummary([effect("kiln"), effect("glaze", ["Link write-spec"])]),
                "Saved, but not every repo is up to date. Still to do: glaze (Link write-spec).", "and one that couldn't be updated is named")
    expectEqual(WorkflowServing.savedSummary((1...5).map { effect("r\($0)", ["Link a"]) }),
                "Saved, but not every repo is up to date. Still to do: r1 (Link a), r2 (Link a), r3 (Link a) and 2 more.", "a long list is cut short")
    check(WorkflowServing.exists(repo + "/.agents/skills/plan-slices") && WorkflowServing.exists(repo + "/.claude/skills/plan-slices"), "a skill added to a station reaches the served repo when it's saved")
    check(WorkflowServing.exists(repo + "/.agents/skills/kiln-habits"), "a skill for personal repos reaches a personal one")
    // A link that can't be taken away stays on record, so it's still hidden from git and said to be left.
    let locked = repo + "/.agents/skills"
    try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked)
    use("build", [])
    try PlaybookFile.save(book, to: out)
    WorkflowServing.refreshStore(outDirectory: out)
    try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked)
    expectEqual(WorkflowServing.effects(of: workflow, playbook: book, outDirectory: out).first?.lines, ["Take away kiln-habits"], "a link that couldn't be taken away is still left to do")
    check(WorkflowServing.load(from: out).repos[WorkflowServing.standard(repo)]?.excluded.contains(".agents/skills/kiln-habits") == true, "and git still doesn't see it")
    WorkflowServing.refreshStore(outDirectory: out)
    check(!WorkflowServing.exists(locked + "/kiln-habits") && WorkflowServing.effects(of: workflow, playbook: book, outDirectory: out).first?.lines == [], "the next save takes it away")
    use("build", ["kiln-habits"])
    try PlaybookFile.save(book, to: out)
    WorkflowServing.refreshStore(outDirectory: out)
    // "Up to date" is read from the repo, not only from what Graphitree wrote down.
    func left() -> [String]? { WorkflowServing.leftToDo(workflow, playbook: book, outDirectory: out).first?.lines }
    expectEqual(left(), [], "a repo with every link is up to date")
    let link = locked + "/plan-slices", target = try manager.destinationOfSymbolicLink(atPath: link)
    try manager.removeItem(atPath: link)
    expectEqual(left(), ["Broken: .agents/skills/plan-slices, .claude/skills/plan-slices"], "one whose link was deleted by hand isn't")
    try manager.createSymbolicLink(atPath: link, withDestinationPath: target)
    var records = WorkflowServing.load(from: out)
    let whole = records
    records.repos[WorkflowServing.standard(repo)]?.excluded = []
    try WorkflowServing.save(records, to: out)
    expectEqual(left(), ["Its links couldn't be hidden from git, so keep them out of commits"], "nor is one whose links git can see")
    try WorkflowServing.save(whole, to: out)
    let current = WorkflowServing.load(from: out).repos[WorkflowServing.standard(repo)]
    check(current?.links.contains(".agents/skills/plan-slices") == true && current?.project == "personal/kiln" && current?.servedAt == record.servedAt, "the record follows, keeping what it knew")
    let exclude = (try? String(contentsOf: try WorkflowServing.excludeURL(repo: repo), encoding: .utf8)) ?? ""
    check(exclude.contains("/.agents/skills/plan-slices\n"), "and the new links are kept out of git")

    try manager.removeItem(atPath: repo + "/AGENTS.md")
    use("shape", [])
    try PlaybookFile.save(book, to: out)
    WorkflowServing.refreshStore(outDirectory: out)
    check(!WorkflowServing.exists(repo + "/.agents/skills/write-spec") && !WorkflowServing.exists(repo + "/.claude/skills/write-spec"), "a skill taken off its station leaves the served repo")
    check(!WorkflowServing.exists(repo + "/AGENTS.md"), "keeping links current never writes the notice back")

    serving = WorkflowServing.load(from: out)
    serving.repos["/made/up/gone"] = WorkflowServing.Repo(servedAt: record.servedAt)
    try WorkflowServing.save(serving, to: out)
    let problems = WorkflowServing.keepCurrent(workflow: workflow, playbook: book, outDirectory: out)
    expectEqual(problems["/made/up/gone"], ["It isn't there any more."], "a served repo that's gone is reported, not fixed")
    expectEqual(problems[WorkflowServing.standard(repo)], nil, "and a repo that's current is left alone")

    let older = #"{"servedAt":"2027-01-15T08:00:00Z","covers":{},"links":[],"madeNoticeFile":false,"excluded":[]}"#
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let read = try decoder.decode(WorkflowServing.Repo.self, from: Data(older.utf8))
    check(read.project == nil && read.purpose == nil, "a record saved before purposes were kept still reads")
}

/// Finished skills come into the Playbook from a folder, each on the station that uses it.
func workflowSkillImportChecks() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("graphitree-skill-import-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: root) }
    func write(_ text: String, _ path: String) throws {
        let url = root.appendingPathComponent(path)
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    try write("---\nname: write-spec\ndescription: Write the design before building.\n---\n\nSay the problem first.\n", "made/write-spec/SKILL.md")
    try write("Fill in each heading.\n", "made/write-spec/templates/spec.md")
    try Data([0x89, 0x50, 0x00, 0x01]).write(to: root.appendingPathComponent("made/write-spec/diagram.png"))
    try write("---\nname: plan-slices\ndescription: Cut approved work into slices.\n---\n\nOne check per slice.\n", "made/plan-slices/SKILL.md")
    try write("Notes, not a skill.\n", "made/notes/readme.md")

    let found = WorkflowSkillImport.find(in: root.appendingPathComponent("made").path, source: "made")
    expectEqual(found.map(\.skill.name), ["plan-slices", "write-spec"], "a folder of skills gives each one, and skips folders without a SKILL.md")
    let spec = found.first { $0.skill.name == "write-spec" }
    expectEqual(spec?.skill.description, "Write the design before building.", "a found skill keeps its description")
    expectEqual(spec?.skill.body, "Say the problem first.", "and its text")
    expectEqual(spec?.skill.files, [SkillFile(path: "templates/spec.md", text: "Fill in each heading.\n")], "and its other text files")
    expectEqual(spec?.leftOut, ["diagram.png"], "a file that isn't text is left behind, and said so")
    check(spec?.skill.drafted == false && spec?.skill.source == "made", "an added skill is ready, with where it came from")
    expectEqual(WorkflowSkillImport.find(in: root.appendingPathComponent("made/write-spec").path, source: "made").map(\.skill.name), ["write-spec"],
                "a skill's own folder gives that skill")

    // A repo: its skills folders are read, a skill linked into two counts once, and served links aren't its own.
    let out = root.appendingPathComponent("graphify-out")
    let store = WorkflowServing.storeURL(out)
    try write("---\nname: kiln-review\ndescription: Review a change.\n---\n\nCheck it.\n", "repo/.agents/skills/kiln-review/SKILL.md")
    try manager.createDirectory(at: root.appendingPathComponent("repo/.claude/skills"), withIntermediateDirectories: true)
    try manager.createSymbolicLink(atPath: root.appendingPathComponent("repo/.claude/skills/kiln-review").path, withDestinationPath: "../../.agents/skills/kiln-review")
    try write("---\nname: served-one\ndescription: Graphitree's.\n---\n\nServed.\n", "graphify-out/served/skills/served-one/SKILL.md")
    try manager.createSymbolicLink(atPath: root.appendingPathComponent("repo/.agents/skills/served-one").path, withDestinationPath: store.appendingPathComponent("served-one").path)
    let inRepo = WorkflowSkillImport.find(in: root.appendingPathComponent("repo").path, source: "personal/kiln", store: store)
    expectEqual(inRepo.map(\.skill.name), ["kiln-review"], "a repo gives its own skills once, and not the ones Graphitree serves it")
    expectEqual(inRepo.first?.path, ".agents/skills/kiln-review", "with where each one is")

    try write("---\nname: Release Notes\ndescription: Write release notes.\n---\n\nList the changes.\n", "odd/release/SKILL.md")
    expectEqual(WorkflowSkillImport.find(in: root.appendingPathComponent("odd").path, source: "odd").first?.skill.name, "release",
                "a name the standard doesn't allow falls back to the folder's name")

    // Adding: new skills go in and on their stations; a name that's taken is kept unless replaced.
    var book = Playbook()
    var older = PlaybookSkill(name: "plan-slices")
    older.description = "An older version."
    older.reach = .personal
    book.skills = [older]
    var workflow = Workflow.standard
    if let index = workflow.index(of: "shape") { workflow.stations[index].skills = ["write-spec"] }
    let kept = WorkflowSkillImport.add(found, stations: ["write-spec": "shape", "plan-slices": "plan"], replacing: [], to: book, workflow: workflow)
    expectEqual(kept.added, ["write-spec"], "a new skill is added")
    expectEqual(kept.kept, ["plan-slices"], "a skill the Playbook has is kept unless replaced")
    expectEqual(kept.playbook.skills.first { $0.name == "plan-slices" }?.description, "An older version.", "so its text stays as it was")
    expectEqual(kept.workflow.station("shape")?.skills, ["write-spec"], "a station that names the skill already doesn't name it twice")
    expectEqual(kept.workflow.station("plan")?.skills, ["plan-slices"], "the kept skill still goes on the station picked")
    let replaced = WorkflowSkillImport.add(found, stations: [:], replacing: ["plan-slices"], to: book, workflow: workflow)
    let swapped = replaced.playbook.skills.first { $0.name == "plan-slices" }
    check(swapped?.description == "Cut approved work into slices." && swapped?.id == older.id && swapped?.reach == .personal,
          "replacing takes the new text and keeps the Playbook's id and reach")
    expectEqual(replaced.workflow, workflow, "with no station picked, the line doesn't change")
    expectEqual(WorkflowSkillImport.summary(kept, stations: ["write-spec": "shape", "plan-slices": "plan"]),
                "Added write-spec to the Playbook, kept the Playbook's plan-slices. On stations now: write-spec at Shape and plan-slices at Plan.",
                "what was added, kept and placed, in words")
    expectEqual(WorkflowSkillImport.summary(replaced, stations: [:]),
                "Added write-spec to the Playbook, replaced plan-slices. None is on a station, so they go only into new repos' starters.",
                "and when none is on a station")

    // From the folder to a served repo: once added and saved, the repo gets the skill on its station.
    try manager.createDirectory(at: out, withIntermediateDirectories: true)
    let served = root.appendingPathComponent("personal/glaze").path
    try manager.createDirectory(atPath: served, withIntermediateDirectories: true)
    _ = try ProcessRunner.run("/usr/bin/git", ["init", "-q", served], timeout: 30)
    var serving = WorkflowServing.Book()
    serving.repos[WorkflowServing.standard(served)] = WorkflowServing.Repo(servedAt: Date(timeIntervalSince1970: 1_800_000_000), project: "personal/glaze", skillPurpose: "personal")
    try WorkflowServing.save(serving, to: out)
    var saved = kept.playbook
    saved.workflow = kept.workflow
    try PlaybookFile.save(saved, to: out)
    WorkflowServing.refreshStore(outDirectory: out)
    let linked = try? String(contentsOfFile: served + "/.agents/skills/write-spec/templates/spec.md", encoding: .utf8)
    expectEqual(linked, "Fill in each heading.\n", "an added skill on a station reaches a served repo, files and all")

    for kind in WorkflowPrompts.Kind.allCases {
        check(WorkflowPrompts.prompt(kind, for: .standard).contains("\"\(WorkflowPrompts.addSkillsName)\""), "\(kind.title): says how finished skills come into the Playbook")
    }
    check(WorkflowChat.coverageInstructions(.standard, skills: [], asksForJSON: false, forPlaybook: true).contains("adding to their Playbook"),
          "Suggest Stations asks which station uses a skill being added")
}

/// Served repos follow Graphitree's folder moves, a gone repo gets nothing written, skill renames
/// keep their stations, and plugin layouts are read.
func workflowFollowChecks() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("graphitree-follow-\(UUID().uuidString)").path
    defer { try? manager.removeItem(atPath: root) }
    let out = URL(fileURLWithPath: root).appendingPathComponent("graphify-out")
    try manager.createDirectory(at: out, withIntermediateDirectories: true)
    let store = WorkflowServing.storeURL(out)
    func at(_ path: String) -> String { (root as NSString).appendingPathComponent(path) }
    func put(_ text: String, _ path: String) throws {
        try manager.createDirectory(atPath: (at(path) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: at(path), atomically: true, encoding: .utf8)
    }

    var spec = PlaybookSkill(name: "write-spec")
    spec.description = "Write the design before building."
    spec.body = "Say the problem first."
    var book = Playbook()
    book.skills = [spec]
    var workflow = Workflow.standard
    if let index = workflow.index(of: "shape") { workflow.stations[index].skills = ["write-spec"] }
    book.workflow = workflow
    try PlaybookFile.save(book, to: out)
    try WorkflowServing.writeStore(workflow: workflow, playbook: book, outDirectory: out)
    try manager.createDirectory(atPath: at("work"), withIntermediateDirectories: true)

    func serve(_ project: String) throws {
        try manager.createDirectory(atPath: at(project), withIntermediateDirectories: true)
        _ = try ProcessRunner.run("/usr/bin/git", ["init", "-q", at(project)], timeout: 30)
        let plan = WorkflowServing.plan(workflow: workflow, playbook: book, repo: at(project), project: project, purpose: .personal, own: [], covers: [:], store: store)
        var record = try WorkflowServing.apply(plan, repo: at(project), covers: [:], previous: nil).record
        record.project = project
        record.skillPurpose = FolderPurpose.personal.id
        var serving = WorkflowServing.load(from: out)
        serving.repos[WorkflowServing.standard(at(project))] = record
        try WorkflowServing.save(serving, to: out)
    }
    try serve("personal/kiln")
    try serve("personal/glaze")

    // A rename through Graphitree takes the record along.
    let rename = MoveRequest.rename("personal/kiln", to: "kilns")
    let rules = GitRules(global: GitIdentity(name: "Me", email: "me@home.example"), rules: [])
    let sheet = FolderMoves.check(rename, root: root, outDirectory: out, arrangement: nil, rules: rules, accounts: nil, busy: nil)
    check(sheet.updates.contains("Its place in Workflow › Repos, so its links keep up."), "the move sheet says a served repo's place follows it")
    let moved = try FolderMoves.perform(rename, root: root, outDirectory: out, arrangement: nil)
    expectEqual(moved.fixups?.servedRepos, 1, "the move records that a served repo followed")
    check(moved.fixups?.summary.contains("its place in Workflow › Repos") == true, "and says so after")
    var serving = WorkflowServing.load(from: out)
    let followed = serving.repos[WorkflowServing.standard(at("personal/kilns"))]
    check(serving.repos[WorkflowServing.standard(at("personal/kiln"))] == nil && followed?.project == "personal/kilns", "the record is under the new path, with the new project")
    expectEqual(followed?.skillPurpose, "personal", "a move inside the same main folder keeps the purpose its skills go by")
    expectEqual(followed?.links, [".agents/skills/write-spec", ".claude/skills/write-spec"], "and its links, which moved with the folder")
    check((try? String(contentsOfFile: at("personal/kilns/.agents/skills/write-spec/SKILL.md"), encoding: .utf8)) != nil, "the links still read after the move")

    // Into another main folder: the purpose is forgotten until the person updates it.
    let toWork = try FolderMoves.perform(MoveRequest(item: "personal/kilns", newParent: "work"), root: root, outDirectory: out, arrangement: nil)
    serving = WorkflowServing.load(from: out)
    let inWork = serving.repos[WorkflowServing.standard(at("work/kilns"))]
    check(inWork?.project == "work/kilns" && inWork?.skillPurpose == nil, "a move into another main folder forgets the purpose")
    expectEqual(toWork.fixups?.servedRepos, 1, "and still takes the record along")
    try FolderMoves.undoLast(root: root, log: out)
    check(WorkflowServing.load(from: out).repos[WorkflowServing.standard(at("personal/kilns"))] != nil, "undoing the move takes the record back")

    // Moved outside Graphitree: nothing is written where it was.
    try manager.moveItem(atPath: at("personal/glaze"), toPath: at("personal/glazes"))
    let gone = WorkflowServing.standard(at("personal/glaze"))
    if let record = WorkflowServing.load(from: out).repos[gone] {
        let plan = WorkflowServing.plan(workflow: workflow, playbook: book, repo: gone, project: "personal/glaze", purpose: .personal, own: [], covers: [:], store: store)
        var refused = false
        do { _ = try WorkflowServing.apply(plan, repo: gone, covers: [:], previous: record) } catch { refused = error.localizedDescription.contains("isn't there any more") }
        check(refused, "Update on a repo that moved away is refused")
        check(!manager.fileExists(atPath: gone), "and its old folder isn't made again")
    } else {
        check(false, "glaze is recorded as served")
    }
    WorkflowServing.refreshStore(outDirectory: out)
    check(!manager.fileExists(atPath: gone), "keeping links current doesn't make it either")
    check(!WorkflowServing.isThere(gone) && WorkflowServing.isThere(at("personal/kilns")), "Workflow can tell which served repos are gone")

    let older = #"{"worktrees":[],"rootFile":false,"ignoreLines":0,"arrangement":false,"folderStack":false,"problems":[]}"#
    check((try? JSONDecoder().decode(MoveFixups.self, from: Data(older.utf8)))?.servedRepos == nil, "moves recorded before still read")

    // Renaming a skill in the Playbook keeps its stations.
    var renamed = book
    let id = spec.id
    func renameSkill(_ name: String, known: String) -> Bool {
        if let index = renamed.skills.firstIndex(where: { $0.id == id }) { renamed.skills[index].name = name }
        return renamed.carrySkillRename(of: id, from: known)
    }
    check(renameSkill("write-specs", known: "write-spec") && renamed.workflow?.station("shape")?.skills == ["write-specs"], "a renamed skill keeps its station")
    check(!renameSkill("", known: "write-specs") && renamed.workflow?.station("shape")?.skills == ["write-specs"], "a blank name on the way doesn't reach the station")
    check(renameSkill("spec", known: "write-specs") && renamed.workflow?.station("shape")?.skills == ["spec"], "and the next name carries on from the one the station knew")
    var other = PlaybookSkill(name: "plan-slices")
    other.description = "Cut work into slices."
    renamed.skills.append(other)
    if let index = renamed.workflow?.index(of: "plan") { renamed.workflow?.stations[index].skills = ["plan-slices"] }
    check(!renameSkill("plan-slices", known: "spec") && renamed.workflow?.station("shape")?.skills == ["spec"]
          && renamed.workflow?.station("plan")?.skills == ["plan-slices"], "a name another skill has doesn't take over its station")
    var noLine = book
    noLine.workflow = nil
    check(noLine.carrySkillRename(of: id, from: "write-spec") && noLine.workflow == nil, "with no workflow saved, a rename changes nothing else")

    // Plugin layouts.
    try put("---\nname: tidy-imports\ndescription: Tidy imports.\n---\n\nSteps.\n", "bundle/plugins/core/skills/tidy-imports/SKILL.md")
    try put("---\nname: ship-notes\ndescription: Write release notes.\n---\n\nSteps.\n", "bundle/plugins/release/skills/ship-notes/SKILL.md")
    try put("---\nname: tidy-imports\ndescription: The same name again.\n---\n\nSteps.\n", "bundle/plugins/web/skills/tidy-imports/SKILL.md")
    try put("---\nname: one-off\ndescription: A plugin's own skill.\n---\n\nSteps.\n", "plugin/skills/one-off/SKILL.md")
    let bundle = WorkflowSkillImport.find(in: at("bundle"), source: "bundle")
    expectEqual(bundle.map(\.skill.name), ["tidy-imports", "ship-notes"], "a bundle of plugins gives every plugin's skills, each name once")
    expectEqual(bundle.first?.path, "plugins/core/skills/tidy-imports", "with where each one is")
    expectEqual(WorkflowSkillImport.find(in: at("bundle/plugins"), source: "").map(\.skill.name), ["tidy-imports", "ship-notes"], "so does the plugins folder itself")
    expectEqual(WorkflowSkillImport.find(in: at("plugin"), source: "").map(\.skill.name), ["one-off"], "and one plugin's skills folder")
}
