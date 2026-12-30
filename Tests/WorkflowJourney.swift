import Foundation

// Hands-on runs of the workflow, for a person to read. Not part of the checks.
// `--workflow-journey` walks the whole story on made-up repos in a temporary folder, saying what was
// expected and what happened. `--workflow-import-dry <folder>` lists what Add Skills from a Folder…
// would find there, without adding anything. `--workflow-suggest <folder>` asks Claude Code which
// station each skill found there is for. Nothing outside the temporary folder is written.

func workflowJourney() throws -> Int {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("graphitree-journey-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: root) }
    let out = root.appendingPathComponent("graphify-out")
    try manager.createDirectory(at: out, withIntermediateDirectories: true)
    let store = WorkflowServing.storeURL(out)
    var failures = 0
    func step(_ ok: Bool, _ what: String) {
        print((ok ? "PASS  " : "FAIL  ") + what)
        if !ok { failures += 1 }
    }
    func head(_ title: String) { print("\n== " + title) }
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    func isLink(_ path: String) -> Bool { (try? manager.destinationOfSymbolicLink(atPath: path)) != nil }
    func status(_ repo: String) -> String { (try? ProcessRunner.run("/usr/bin/git", ["-C", repo, "status", "--porcelain", "--untracked-files=all"], timeout: 30).output) ?? "" }
    func exclude(_ repo: String) -> String { (try? String(contentsOf: try WorkflowServing.excludeURL(repo: repo), encoding: .utf8)) ?? "" }
    func makeRepo(_ project: String) throws -> String {
        let path = root.appendingPathComponent(project).path
        try manager.createDirectory(atPath: path, withIntermediateDirectories: true)
        _ = try ProcessRunner.run("/usr/bin/git", ["init", "-q", path], timeout: 30)
        return path
    }
    func put(_ text: String, _ path: String) throws {
        try manager.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
    func skill(_ name: String, _ about: String) -> PlaybookSkill {
        var skill = PlaybookSkill(name: name)
        skill.description = about
        skill.body = "Steps for \(name)."
        return skill
    }
    /// What the app does on every playbook save.
    func save(_ book: Playbook) throws {
        try PlaybookFile.save(book, to: out)
        WorkflowServing.refreshStore(outDirectory: out)
    }

    head("1. A Playbook with skills, and a workflow whose stations use them")
    var book = Playbook()
    book.skills = [skill("write-spec", "Write the design before building."), skill("review-pass", "Review a change before it merges."),
                   skill("kiln-habits", "House habits for every repo.")]
    var workflow = Workflow.standard
    func use(_ station: String, _ names: [String]) {
        if let index = workflow.index(of: station) { workflow.stations[index].skills = names }
        book.workflow = workflow
    }
    use("shape", ["write-spec"])
    use("review", ["review-pass"])
    try save(book)
    step(WorkflowServing.servable(workflow, playbook: book).map(\.name) == ["write-spec", "review-pass"], "the skills on stations are the ones served; kiln-habits is on none")

    head("2. Starter for a new personal repo (personal/kiln)")
    let kiln = try makeRepo("personal/kiln")
    let tools = [Seeds.claudeCode]
    let items = Seeds.starter(for: "personal/kiln", root: root.path, purpose: .personal, playbook: book, tools: tools, served: store)
    try WorkflowServing.writeStore(workflow: workflow, playbook: book, outDirectory: out)
    let written = try Seeds.write(items, project: "personal/kiln", folder: "personal", tools: tools, root: root.path, outDirectory: out)
    let problems = WorkflowServing.recordStarter(items, written: written, repo: kiln, project: "personal/kiln", purpose: .personal, outDirectory: out)
    step(problems.isEmpty, "writing the starter reports no problems")
    step(isLink(kiln + "/.agents/skills/write-spec") && read(kiln + "/.agents/skills/write-spec/SKILL.md")?.contains("Steps for write-spec.") == true,
         "write-spec (on Shape) is a link to Graphitree's served copy, and reads")
    step(isLink(kiln + "/.claude/skills/review-pass") && read(kiln + "/.claude/skills/review-pass/SKILL.md") != nil, "Claude Code's link to review-pass reads too")
    step(!isLink(kiln + "/.agents/skills/kiln-habits") && read(kiln + "/.agents/skills/kiln-habits/SKILL.md") != nil, "kiln-habits (on no station) is copied, and the repo owns it")
    step(read(kiln + "/AGENTS.md")?.contains("graphitree workflow") == true, "AGENTS.md carries the workflow notice")
    let kilnStatus = status(kiln)
    step(!kilnStatus.contains("write-spec") && !kilnStatus.contains("review-pass") && kilnStatus.contains("AGENTS.md"), "git sees AGENTS.md and the copies, not the served links")
    step(WorkflowServing.load(from: out).repos[WorkflowServing.standard(kiln)] != nil, "the repo shows in Workflow › Repos")
    if let seeded = Seeds.load(from: out).repos["personal/kiln"] {
        let links = Seeds.status(of: "personal/kiln", key: "personal/kiln", record: seeded, root: root.path, outDirectory: out).filter(\.isLink)
        step(links.allSatisfy { $0.state == .unchanged }, "Starters counts its served links as unchanged")
    }

    head("3. What the repo's AI tools read (graphitree workflow, MCP get_workflow)")
    var inKiln = GraphitreeTools(source: GraphSource(outDirectory: out), cwd: kiln + "/src")
    inKiln.usageLog = nil
    let text = inKiln.workflow()
    print(text.split(separator: "\n").prefix(12).map { "      | " + $0 }.joined(separator: "\n"))
    step(text.hasPrefix("# How work moves") && text.contains("`write-spec`") && text.contains("`review-pass`"), "graphitree workflow names the served skills at their stations")
    let server = MCPServer(tools: inKiln)
    let reply = server.handle(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "get_workflow", "arguments": [:]]])
    let content = ((reply?["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
    step(content == text, "MCP get_workflow gives the same text")

    head("4. Serve Repos… for an existing repo with a skill of its own (personal/glaze)")
    let glaze = try makeRepo("personal/glaze")
    try put("---\nname: glaze-design\ndescription: Design a glaze change before mixing.\n---\n\nSteps.\n", glaze + "/.claude/skills/glaze-design/SKILL.md")
    let own = WorkflowServing.ownSkills(in: glaze, store: store)
    let covers = ["glaze-design": "shape"]
    let plan = WorkflowServing.plan(workflow: workflow, playbook: book, repo: glaze, project: "personal/glaze", purpose: .personal, own: own, covers: covers, store: store)
    step(plan.serve.map(\.skill) == ["review-pass"] && plan.skipped.contains { $0.skill == "write-spec" }, "its own skill covers Shape, so it gets review-pass and not write-spec")
    var outcome = try WorkflowServing.apply(plan, repo: glaze, covers: covers, previous: nil)
    outcome.record.project = "personal/glaze"
    outcome.record.skillPurpose = "personal"
    var serving = WorkflowServing.load(from: out)
    serving.repos[WorkflowServing.standard(glaze)] = outcome.record
    try WorkflowServing.save(serving, to: out)
    step(outcome.problems.isEmpty && read(glaze + "/.agents/skills/review-pass/SKILL.md") != nil, "review-pass is linked in")
    step(read(glaze + "/AGENTS.md")?.contains("graphitree workflow") == true, "the notice is written once, into a new AGENTS.md")
    step(exclude(glaze).contains("/.agents/skills/review-pass") && !status(glaze).contains("review-pass"), "the links are listed in .git/info/exclude, so git doesn't see them")

    head("5. Add Skills from a Folder… brings a finished skill in, on Plan")
    let made = root.appendingPathComponent("made").path
    try put("---\nname: plan-slices\ndescription: Cut approved work into slices, each with its check.\n---\n\nOne check per slice.\n", made + "/plan-slices/SKILL.md")
    try put("Slice | Check\n", made + "/plan-slices/templates/slices.md")
    let found = WorkflowSkillImport.find(in: made, source: "made", store: store)
    step(found.map(\.skill.name) == ["plan-slices"] && found.first?.skill.files.count == 1, "the folder gives plan-slices, with its template")
    let added = WorkflowSkillImport.add(found, stations: ["plan-slices": "plan"], replacing: [], to: book, workflow: workflow)
    book.skills = added.playbook.skills
    workflow = added.workflow
    book.workflow = workflow
    try save(book)
    print("      | " + WorkflowSkillImport.summary(added, stations: ["plan-slices": "plan"]))
    step(read(kiln + "/.agents/skills/plan-slices/templates/slices.md") == "Slice | Check\n", "kiln gets plan-slices on save, template and all")
    step(read(glaze + "/.agents/skills/plan-slices/SKILL.md") != nil, "so does glaze")
    step(exclude(kiln).contains("/.agents/skills/plan-slices") && !status(kiln).contains("plan-slices"), "and git still doesn't see the new links")

    head("6. Editing a skill in the Playbook reaches every served repo")
    if let index = book.skills.firstIndex(where: { $0.name == "review-pass" }) { book.skills[index].body = "Check each point against the code." }
    try save(book)
    step(read(kiln + "/.agents/skills/review-pass/SKILL.md")?.contains("Check each point against the code.") == true
         && read(glaze + "/.agents/skills/review-pass/SKILL.md")?.contains("Check each point against the code.") == true, "both repos read the new text, with nothing copied")

    head("7. Taking a skill off its station takes it out of served repos")
    use("plan", [])
    try save(book)
    step(!WorkflowServing.exists(kiln + "/.agents/skills/plan-slices") && !WorkflowServing.exists(glaze + "/.claude/skills/plan-slices"), "plan-slices is unlinked in both repos")
    step(!exclude(glaze).contains("plan-slices"), "and its exclude lines go")
    step(read(kiln + "/AGENTS.md")?.contains("graphitree workflow") == true, "the notice stays")

    head("8. Stop Serving… glaze")
    if let record = WorkflowServing.load(from: out).repos[WorkflowServing.standard(glaze)] {
        let left = WorkflowServing.stop(record, repo: glaze)
        step(left.isEmpty, "stopping reports nothing left behind")
        step(!WorkflowServing.exists(glaze + "/.agents/skills/review-pass") && !manager.fileExists(atPath: glaze + "/AGENTS.md"), "its links and the AGENTS.md Graphitree made are gone")
        step(manager.fileExists(atPath: glaze + "/.claude/skills/glaze-design/SKILL.md") && !exclude(glaze).contains("review-pass"), "its own skill stays, and exclude is tidied")
        var book2 = WorkflowServing.load(from: out)
        book2.repos[WorkflowServing.standard(glaze)] = nil
        try WorkflowServing.save(book2, to: out)
    } else {
        step(false, "glaze is recorded as served")
    }

    head("9. What used to go wrong (fixed)")
    // Renaming a skill in Workflow › Skills: it waits with its stations, and the save after the review brings both.
    var edited = book
    let specID = book.skills.first { $0.name == "write-spec" }?.id ?? UUID()
    if let index = edited.skills.firstIndex(where: { $0.id == specID }) { edited.skills[index].name = "write-specs" }
    edited.carrySkillRename(of: specID, from: "write-spec")
    let waiting = WorkflowDraft(from: book.workflow, to: edited.workflow, skills: .init(from: book.skills, to: edited.skills, startedFrom: book.skills))
    step(waiting?.changes(from: book.workflow, skills: book.skills) == ["Renamed skill write-spec to write-specs"], "the review says once that write-spec is renamed")
    book = waiting?.applied(to: book) ?? book
    workflow = book.workflow ?? workflow
    try save(book)
    step(workflow.station("shape")?.skills == ["write-specs"] && WorkflowServing.exists(kiln + "/.agents/skills/write-specs")
         && !WorkflowServing.exists(kiln + "/.agents/skills/write-spec"), "renaming write-spec keeps it on Shape, and kiln gets it under the new name")
    // A move through Graphitree, then one outside it.
    let rename = try FolderMoves.perform(.rename("personal/kiln", to: "kilns"), root: root.path, outDirectory: out, arrangement: nil)
    let kilns = root.appendingPathComponent("personal/kilns").path
    step(rename.fixups?.servedRepos == 1 && WorkflowServing.load(from: out).repos[WorkflowServing.standard(kilns)] != nil, "renaming kiln to kilns in Graphitree takes its place in Workflow › Repos along")
    use("plan", ["plan-slices"])
    try save(book)
    step(read(kilns + "/.agents/skills/plan-slices/SKILL.md") != nil && !manager.fileExists(atPath: kiln), "the next save links kilns where it is now, and nothing appears where it was")
    try manager.moveItem(atPath: kilns, toPath: root.appendingPathComponent("personal/pots").path)
    var refused = false
    if let record = WorkflowServing.load(from: out).repos[WorkflowServing.standard(kilns)] {
        let again = WorkflowServing.plan(workflow: workflow, playbook: book, repo: kilns, project: "personal/kilns", purpose: .personal, own: [], covers: record.covers, store: store)
        do { _ = try WorkflowServing.apply(again, repo: kilns, covers: record.covers, previous: record) } catch { refused = true }
    }
    step(refused && !manager.fileExists(atPath: kilns), "after a move in Finder, Update is refused and the old folder isn't made again")
    // A Claude Code plugin's layout.
    try put("---\nname: tidy-imports\ndescription: Tidy imports.\n---\n\nSteps.\n", root.appendingPathComponent("bundle/plugins/core/skills/tidy-imports/SKILL.md").path)
    step(WorkflowSkillImport.find(in: root.appendingPathComponent("bundle").path, source: "bundle").map(\.skill.name) == ["tidy-imports"], "a plugin bundle's root finds its skills")

    print("\n\(failures == 0 ? "Every step went as expected." : "\(failures) step(s) didn't go as expected.")")
    return failures
}

/// What Add Skills from a Folder… would find in `folder`, without adding anything.
func workflowImportDry(_ folder: String) {
    let found = WorkflowSkillImport.find(in: folder, source: folder)
    print("\(found.count) skill(s) found in \(AgentGuide.abbreviate(folder))")
    for item in found {
        let problems = item.skill.problems
        print("- \(item.skill.name): \(item.skill.files.count) more file(s)"
              + (item.leftOut.isEmpty ? "" : ", left behind: \(item.leftOut.joined(separator: ", "))")
              + (problems.isEmpty ? ", ready" : ", not ready: \(problems.joined(separator: " "))"))
    }
}

/// `--workflow-text <folder> <skill=station+station,…>` prints what a session reads when the skills
/// in a folder are on the default workflow's stations, `team=` how a team is led, `roles=suggested` who runs on what and `place=` where workers open. It reads only that folder and saves nothing.
func workflowTextDry(_ folder: String, placing: String) {
    var playbook = Playbook()
    playbook.skills = WorkflowSkillImport.find(in: folder, source: folder).map(\.skill)
    var workflow = Workflow.standard
    for pair in placing.split(separator: ",") {
        let parts = pair.split(separator: "=")
        guard parts.count == 2 else { continue }
        // `team=short` runs it as a team with Graphitree's instructions, `team=<skill>` with that skill.
        if parts[0] == "team" {
            workflow.team.isOn = true
            workflow.team.leadSkill = parts[1] == "short" ? nil : String(parts[1])
            continue
        }
        // `roles=suggested` sets who runs on what.
        if parts[0] == "roles" {
            workflow.team.useSuggested()
            continue
        }
        // `place=herdr` sets where workers open, and `builder=codex/gpt-6.3-astra` what Builders run on.
        if parts[0] == "place", let host = WorkflowTeam.Host(rawValue: String(parts[1])) {
            workflow.team.host = host
            continue
        }
        if parts[0] == "builder", let model = WorkflowModel(String(parts[1])) {
            workflow.team.set(.builder, to: WorkflowRunsOn(model: model, effort: .high))
            continue
        }
        for station in parts[1].split(separator: "+") {
            guard let index = workflow.index(of: String(station)) else { continue }
            workflow.stations[index].skills.append(String(parts[0]))
        }
    }
    print(WorkflowServing.text(workflow, playbook: playbook), terminator: "")
}

/// `--workflow-session <graphify-out> <folder> serve|read|setup|sheet` is for trying a made-up repo with a
/// real session: it serves the repo, or prints what the `graphitree` command would there. Nothing is
/// logged. Point it only at a made-up graph.
func workflowSessionDry(_ outDirectory: String, folder: String, _ job: String) throws {
    let out = URL(fileURLWithPath: outDirectory)
    let tools = GraphitreeTools(source: GraphSource(outDirectory: out), cwd: folder, isAttended: true)
    switch job {
    case "serve":
        let playbook = PlaybookFile.load(from: out)
        let request = WorkflowServing.Request(path: folder, project: "personal/" + (folder as NSString).lastPathComponent, purpose: .personal)
        let result = try WorkflowServing.serve([request], workflow: playbook.workflow ?? .standard, playbook: playbook, outDirectory: out)
        print("served \(result.served.count)", result.problems)
    case "setup": print(tools.workflowSetup(), terminator: "")
    case "sheet":
        // What Set Up… in the app hands over, which also names the session.
        guard let served = WorkflowServing.load(from: out).repo(containing: folder) else { return }
        let facts = WorkflowSetup.facts(of: served.path, store: WorkflowServing.storeURL(out))
        var brief = WorkflowSetup.brief(for: served.path, record: served.repo, workflow: PlaybookFile.load(from: out).workflow ?? .standard, isShared: false, facts: facts, outDirectory: out)
        brief.sessionName = WorkflowSetup.sessionName(for: served.path)
        print(WorkflowSetup.prompt(brief))
    default: print(tools.workflow(), terminator: "")
    }
}

/// Imports a real folder, a workflow.json with its skills, into a made-up Playbook the way Import…
/// does, serves it to a made-up repo, exports it again and undoes it. `folder` is only read.
func workflowImportJourney(_ folder: String) throws -> Int {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("graphitree-import-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: root) }
    let out = root.appendingPathComponent("graphify-out")
    let repo = root.appendingPathComponent("personal/kiln").path
    try manager.createDirectory(at: out, withIntermediateDirectories: true)
    _ = try ProcessRunner.run("/usr/bin/git", ["init", "-q", repo], timeout: 30)
    let store = WorkflowServing.storeURL(out)
    var failures = 0
    func step(_ ok: Bool, _ what: String) {
        print((ok ? "PASS  " : "FAIL  ") + what)
        if !ok { failures += 1 }
    }

    guard let incoming = try WorkflowFile.read(in: folder) else {
        step(false, "\(WorkflowFile.fileName) is at the folder's top")
        return failures
    }
    let found = WorkflowSkillImport.find(in: folder, source: "import")
    step(!found.isEmpty, "\(incoming.stations.count) stations and \(found.count) skills found")
    print("      hooks left out: " + WorkflowFile.hooks(in: folder).joined(separator: ", "))

    // A Playbook with one of its own, and one with an incoming skill's name and other text.
    var mine = PlaybookSkill(name: "kiln-habits", description: "How the kiln works.", body: "Steps.")
    mine.reach = .personal
    var book = Playbook()
    book.skills = [mine] + found.prefix(1).map { PlaybookSkill(name: $0.skill.name, description: "Mine.", body: "My own text.") }
    try PlaybookFile.save(book, to: out)
    let before = PlaybookFile.load(from: out)
    let arrival = WorkflowSkillImport.arrival(of: incoming, skills: found, playbook: before.skills)
    step(arrival.changed == found.prefix(1).map(\.skill.name) && arrival.unchanged.isEmpty, "the one the Playbook has in other words shows as changed: \(arrival.changed.joined(separator: ", "))")
    print("      named but not here: " + (arrival.missing.isEmpty ? "none" : arrival.missing.joined(separator: ", ")))
    for item in found where !item.skill.problems.isEmpty { print("      not served until fixed: \(item.skill.name): \(item.skill.problems.joined(separator: " "))") }
    for item in found where !item.leftOut.isEmpty { print("      files left behind: \(item.skill.name): \(item.leftOut.joined(separator: ", "))") }
    let unused = found.map(\.skill.name).filter { WorkflowSkillImport.uses(of: $0, in: incoming) == nil }
    print("      on no station: " + (unused.isEmpty ? "none" : unused.joined(separator: ", ")))
    print("      changes shown: \(WorkflowDiff.changes(from: .standard, to: incoming).count)")

    let outcome = WorkflowSkillImport.add(found, stations: [:], replacing: Set(arrival.changed), to: before, workflow: incoming)
    var after = before
    after.skills = outcome.playbook.skills
    after.workflow = outcome.workflow
    try PlaybookFile.save(after, to: out)
    let saved = PlaybookFile.load(from: out)
    print("      " + WorkflowSkillImport.importSummary(outcome))
    step(saved.workflow == incoming && saved.skills.count == found.count + 1, "the workflow and all its skills are in the Playbook")

    let plan = WorkflowServing.plan(workflow: incoming, playbook: saved, repo: repo, project: "personal/kiln", purpose: .personal, own: [], covers: [:], store: store)
    try WorkflowServing.writeStore(workflow: incoming, playbook: saved, outDirectory: out)
    let served = try WorkflowServing.apply(plan, repo: repo, covers: [:], previous: nil)
    let expected = Set(WorkflowServing.servable(incoming, playbook: saved).map(\.name))
    let linked = Set((try? manager.contentsOfDirectory(atPath: repo + "/.agents/skills")) ?? [])
    step(served.problems.isEmpty && linked == expected && linked.allSatisfy { manager.fileExists(atPath: "\(repo)/.agents/skills/\($0)/SKILL.md") }, "a repo it's served to gets \(linked.count) skills")
    for item in plan.skipped { print("      not served: \(item.skill): \(item.reason)") }
    var team = incoming
    team.team.isOn = true
    let words = WorkflowServing.text(team, playbook: saved)
    print(words.split(separator: "\n").prefix(16).map { "      | " + $0.prefix(170) }.joined(separator: "\n"))
    // With its lead skill missing, sessions get Graphitree's short instructions.
    let lead = incoming.team.leadSkill.flatMap { expected.contains($0) ? $0 : nil }
    step(words.contains(lead.map { "load the `\($0)` skill" } ?? "Workers are subagents"), "as a team, sessions are told to lead " + (lead.map { "with \($0)" } ?? "by the short instructions"))

    let again = WorkflowSkillImport.arrival(of: incoming, skills: found, playbook: saved.skills)
    step(again.changed.isEmpty && again.unchanged.count == found.count && WorkflowDiff.changes(from: incoming, to: incoming).isEmpty, "importing it again finds nothing to change")
    let export = WorkflowFile.export(incoming, playbook: saved)
    let folderOut = try WorkflowFile.write(export, into: root)
    let back = WorkflowSkillImport.find(in: folderOut.path, source: "back")
    let readBack = try WorkflowFile.read(in: folderOut.path)
    step(readBack == export.workflow && WorkflowSkillImport.arrival(of: export.workflow, skills: back, playbook: saved.skills).changed.isEmpty, "exported and read back, it's the same: \(back.count) skills")
    for line in export.leftOut { print("      export left out \(line)") }
    step(WorkflowSkillImport.undo(outcome, before: before.skills, in: saved.skills) == before.skills, "undo leaves the Playbook as it was")
    return failures
}
