import Foundation

/// Import and Export: a workflow and its skills as a folder, out and back in.
func workflowFileChecks() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("graphitree-workflow-file-\(UUID().uuidString)", isDirectory: true)
    try manager.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: root) }

    func skill(_ name: String, _ body: String = "Steps.", files: [SkillFile] = []) -> PlaybookSkill {
        var skill = PlaybookSkill(name: name, description: "What \(name) is for, \"quoted\".", body: body)
        skill.files = files
        return skill
    }

    // A workflow that uses skills in every way it can.
    var workflow = Workflow.standard
    workflow.always = ["house-habits"]
    workflow.team.isOn = true
    workflow.team.workers = 2
    workflow.team.leadSkill = "run-team"
    for (id, names) in [("shape", ["write-spec", "home-only"]), ("plan", ["half-done"]), ("build", ["not-there", "write-spec"])] {
        if let index = workflow.index(of: id) { workflow.stations[index].skills = names }
    }
    var homeOnly = skill("home-only")
    homeOnly.reach = .personal
    var halfDone = skill("half-done")
    halfDone.drafted = true
    var book = Playbook()
    book.skills = [
        skill("house-habits"), skill("write-spec", "Write it.\n\nThen read it.", files: [SkillFile(path: "templates/spec.md", text: "Headings.\n")]),
        skill("run-team"), skill("unused"), homeOnly, halfDone,
    ]
    book.skills[1].source = "personal/kiln"

    // Export.
    let export = WorkflowFile.export(workflow, playbook: book)
    check(Set(export.skills.map(\.name)) == ["house-habits", "write-spec", "run-team"], "export takes the ready skills the workflow uses, once each: \(export.skills.map(\.name))")
    check(export.leftOut.count == 3 && export.leftOut.contains { $0.hasPrefix("home-only") } && export.leftOut.contains { $0.hasPrefix("half-done") } && export.leftOut.contains { $0.hasPrefix("not-there") }, "export says what it left out, and why: \(export.leftOut)")
    check(export.workflow.station("shape")?.skills == ["write-spec"] && export.workflow.station("plan")?.skills == [] && export.workflow.station("build")?.skills == ["write-spec"], "the exported workflow names only the skills that go with it")
    check(export.workflow.team.leadSkill == "run-team" && export.workflow.team.workers == 2 && export.workflow.always == ["house-habits"], "and keeps its team and the skills for all work")
    let folder = try WorkflowFile.write(export, into: root)
    check(folder.lastPathComponent == "Workflow" && manager.fileExists(atPath: folder.appendingPathComponent("workflow.json").path), "export makes a Workflow folder")
    let second = try WorkflowFile.write(export, into: root)
    check(second.lastPathComponent == "Workflow 2", "a second export doesn't write over the first")
    var text = try String(contentsOf: folder.appendingPathComponent("workflow.json"), encoding: .utf8)
    for path in try manager.subpathsOfDirectory(atPath: folder.path) where path.hasSuffix(".md") { text += try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8) }
    check(!text.contains("personal/kiln") && !text.contains("home-only") && !text.contains(NSHomeDirectory()), "nothing exported names a repo, a skill left out, or this Mac")
    check(WorkflowFile.summary(export, folder: folder).contains("3 skills") && WorkflowFile.summary(export, folder: folder).contains("Left out: "), "export says what it wrote")

    // The same folder, read back.
    let read = try WorkflowFile.read(in: folder.path)
    check(read == export.workflow.cleaned().workflow, "the workflow reads back as it was written")
    let found = WorkflowSkillImport.find(in: folder.path, source: "Workflow")
    check(Set(found.map(\.skill.name)) == Set(export.skills.map(\.name)), "import finds the exported skills")
    guard let incoming = read else { return check(false, "no workflow read back") }
    var arrival = WorkflowSkillImport.arrival(of: incoming, skills: found, playbook: book.skills)
    check(Set(arrival.unchanged) == Set(export.skills.map(\.name)) && arrival.changed.isEmpty && arrival.missing.isEmpty, "importing your own export finds every skill unchanged: \(arrival)")

    // Into a Playbook with one of the skills changed, one missing, and one of its own.
    var theirs = Playbook()
    theirs.skills = [skill("write-spec", "My way."), skill("mine")]
    theirs.skills[0].reach = .personal
    theirs.rules = book.rules
    var named = incoming
    if let index = named.index(of: "ship") { named.stations[index].skills = ["ship-it"] }
    arrival = WorkflowSkillImport.arrival(of: named, skills: found, playbook: theirs.skills)
    check(arrival.changed == ["write-spec"] && arrival.unchanged.isEmpty && arrival.missing == ["ship-it"], "import tells changed, new and missing skills apart: \(arrival)")
    check(WorkflowSkillImport.uses(of: "write-spec", in: named) == "at Shape and Build" && WorkflowSkillImport.uses(of: "house-habits", in: named) == "for all work"
          && WorkflowSkillImport.uses(of: "run-team", in: named) == "for the lead" && WorkflowSkillImport.uses(of: "mine", in: named) == nil, "and says where the workflow uses each")

    // Keeping the Playbook's write-spec, then replacing it.
    let news = found.filter { $0.skill.name != "write-spec" }
    let kept = WorkflowSkillImport.add(news, stations: [:], replacing: [], to: theirs, workflow: named)
    check(kept.workflow == named && kept.playbook.skills.first { $0.name == "write-spec" }?.body == "My way." && kept.added.count == 2, "a skill not ticked stays the Playbook's")
    check(WorkflowServing.uses(kept.workflow).contains { $0.skill == "ship-it" } && kept.playbook.skills.allSatisfy { $0.name != "ship-it" }, "a skill that isn't there keeps its name on the station")
    let replaced = WorkflowSkillImport.add(found, stations: [:], replacing: ["write-spec"], to: theirs, workflow: named)
    let spec = replaced.playbook.skills.first { $0.name == "write-spec" }
    check(spec?.body.hasPrefix("Write it.") == true && spec?.reach == .personal && spec?.id == theirs.skills[0].id, "a replaced skill gets the new text, and keeps who it's for")
    check(WorkflowSkillImport.importSummary(replaced) == "Imported the workflow, added 2 skills to the Playbook and replaced 1 skill.", "import says what it did: \(WorkflowSkillImport.importSummary(replaced))")

    // Undo.
    check(WorkflowSkillImport.undo(replaced, before: theirs.skills, in: replaced.playbook.skills) == theirs.skills, "undo puts every skill back")
    var later = replaced.playbook.skills
    later.append(skill("since"))
    if let index = later.firstIndex(where: { $0.name == "house-habits" }) { later[index].body = "Edited since." }
    let undone = WorkflowSkillImport.undo(replaced, before: theirs.skills, in: later)
    check(Set(undone.map(\.name)) == ["write-spec", "mine", "since", "house-habits"] && undone.first { $0.name == "write-spec" }?.body == "My way.", "undo leaves skills added or edited since the import: \(undone.map(\.name))")

    // Folders that aren't a workflow.
    func made(_ name: String, _ json: String?) throws -> String {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        if let json { try json.write(to: folder.appendingPathComponent("workflow.json"), atomically: true, encoding: .utf8) }
        return folder.path
    }
    func problem(_ path: String) -> String? {
        do { _ = try WorkflowFile.read(in: path); return nil } catch { return error.localizedDescription }
    }
    let none = try WorkflowFile.read(in: made("none", nil))
    check(none == nil, "a folder with no workflow.json has no workflow")
    let broken = try made("broken", "{ not json"), other = try made("other", "{\"name\": \"CI\", \"on\": \"push\"}"), big = try made("big", String(repeating: " ", count: WorkflowFile.maxSize + 1))
    check(problem(broken)?.contains("isn't a workflow") == true, "a broken workflow.json is refused: \(problem(broken) ?? "read")")
    check(problem(other) != nil, "so is another tool's workflow.json: \(problem(other) ?? "read")")
    check(problem(big)?.contains("too big") == true, "and one that's too big")

    // By hand, with only what matters, and names that don't fit.
    let hand = try WorkflowFile.read(in: made("hand", #"{"stations": [{"id": "draft", "name": "Draft", "skills": ["write-spec", "../../etc"]}, {"id": "ship", "name": "Ship"}], "routes": [{"name": "All", "stations": ["draft", "gone", "ship"]}], "team": {"isOn": true, "workers": 99}}"#))
    check(hand?.stations.count == 2 && hand?.team.isOn == true && WorkflowTeam.workerRange.contains(hand?.team.workers ?? 0), "a short workflow.json by hand works, with its numbers kept in range")
    check(hand?.stations.first?.skills == ["write-spec"] && hand?.routes.first?.stations == ["draft", "ship"], "and names that can't be skills or stations are dropped: \(hand?.stations.first?.skills ?? []) \(hand?.routes.first?.stations ?? [])")

    let twins = try WorkflowFile.read(in: made("twins", #"{"stations": [{"id": "a", "name": "One"}, {"id": "a", "name": "Two"}], "routes": [{"name": "All", "stations": ["a"]}]}"#))
    check(twins?.stations.count == 2 && Set(twins?.stations.map(\.id) ?? []).count == 2, "two stations with one id both come in, told apart")

    // Hooks stay behind, and are named.
    for place in ["hooks", "plugins/core/hooks", "extras/hooks"] { try manager.createDirectory(at: folder.appendingPathComponent(place), withIntermediateDirectories: true) }
    check(WorkflowFile.hooks(in: folder.path) == ["hooks", "plugins/core/hooks", "extras/hooks"], "import names the hooks it leaves out: \(WorkflowFile.hooks(in: folder.path))")
}
