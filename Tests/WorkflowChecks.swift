import Foundation

// Checks for the workflow: the default line, editing it, reading it forgivingly from
// playbook.json, reading a model's reply, and the two skills prompts. Called from main.swift.

func workflowChecks() throws {
    let standard = Workflow.standard

    // The default line.
    expectEqual(standard.stations.map(\.name), ["Orient", "Shape", "Plan", "Build", "Prove", "Review", "Integrate", "Ship", "After it ships"], "the default line has nine stations in order")
    expectEqual(standard.station("shape")?.steps.count, 4, "Shape has four steps")
    expectEqual(standard.station("plan")?.steps.count, 6, "Plan has six steps")
    check(standard.stations.allSatisfy { !$0.job.isEmpty && !$0.gate.isEmpty }, "every default station has a job and a gate")
    expectEqual(Set(standard.stations.map(\.id)).count, standard.stations.count, "default station ids are unique")
    expectEqual(standard.cleaned().removed, [], "the default line names no missing station")
    expectEqual(standard.cleaned().workflow, standard, "cleaning the default changes nothing")
    expectEqual(standard.withUniqueIDs(), standard, "the default's ids are already unique")
    expectEqual(standard.entries.filter { $0.station == nil }.map(\.name), ["A choice with consequences"], "one way in is for any station")
    expectEqual(standard.returns.count, 4, "the default has four paths back")
    expectEqual(standard.routes.map(\.name), ["Quick", "A change", "A change in pieces", "A project"], "the default has four routes by size")
    let planned = standard.routes.filter { $0.stations.contains("plan") }.map(\.name)
    expectEqual(planned, ["A change in pieces", "A project"], "work in three or more pieces is planned, since the plan is where Build's split is worked out")
    expectEqual(standard.routes.last?.stations, standard.stations.map(\.id), "a project goes through every station")
    let defaultText = try String(decoding: JSONEncoder().encode(standard), as: UTF8.self).lowercased().replacingOccurrences(of: #""skills":[]"#, with: "")
    check(standard.stations.allSatisfy { $0.skills.isEmpty } && !defaultText.contains("skill"), "the default line names no skills")

    // Reading and writing.
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let decoded = try JSONDecoder().decode(Workflow.self, from: encoder.encode(standard))
    expectEqual(decoded, standard, "the default reads back as itself")

    let base = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-workflow-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let older = #"{"version": 1, "libraries": [{"name": "Sonner", "task": "Toasts"}], "rules": [{"text": "One primitive system per app"}]}"#
    try older.write(to: base.appendingPathComponent(PlaybookFile.jsonName), atomically: true, encoding: .utf8)
    let olderBook = PlaybookFile.load(from: base)
    check(olderBook.workflow == nil, "a playbook.json from before the workflow loads with no workflow of its own")
    expectEqual(olderBook.libraries.map(\.name), ["Sonner"], "and keeps its libraries")

    let broken = #"{"version": 1, "libraries": [{"name": "Sonner"}], "workflow": "not a workflow"}"#
    try broken.write(to: base.appendingPathComponent(PlaybookFile.jsonName), atomically: true, encoding: .utf8)
    let brokenBook = PlaybookFile.load(from: base)
    check(brokenBook.workflow == nil && brokenBook.libraries.count == 1, "a workflow that can't be read is dropped, and the rest of the playbook loads")

    let partly = #"{"workflow": {"stations": [{"id": "kiln", "name": "Kiln"}, 42, {"id": "kiln", "name": "Kiln again"}, {"name": "Glaze"}], "entries": [{"name": "Cracked pot", "station": ""}], "routes": [{"name": "Quick", "stations": ["glaze", "kiln", "kiln", "nowhere"]}]}}"#
    try partly.write(to: base.appendingPathComponent(PlaybookFile.jsonName), atomically: true, encoding: .utf8)
    let partlyBook = PlaybookFile.load(from: base)
    expectEqual(partlyBook.workflow?.stations.map(\.name), ["Kiln", "Kiln again", "Glaze"], "a station that can't be read is skipped")
    expectEqual(partlyBook.workflow?.stations.map(\.id), ["kiln", "kiln-again", "glaze"], "a repeated or missing station id gets one from the name")
    check(partlyBook.workflow?.entries.first?.station == nil, "an empty station on a way in means any station")
    expectEqual(partlyBook.workflow?.cleaned().workflow.routes.first?.stations, ["kiln", "glaze"], "a route keeps known stations once each, in the line's order")

    var book = Playbook()
    check(book.isEmpty, "a new playbook is empty")
    book.workflow = standard
    check(!book.isEmpty, "a playbook with its own workflow isn't empty, so it can be backed up")
    try PlaybookFile.save(book, to: base)
    expectEqual(PlaybookFile.load(from: base).workflow, standard, "the workflow is saved in playbook.json and read back")
    check(!PlaybookFile.markdown(book).contains("Orient"), "PLAYBOOK.md doesn't carry the workflow yet")
    check(PlaybookBackup.summary(of: book).contains("a workflow of 9 stations"), "the backup summary mentions the workflow")

    // Editing by hand.
    var edited = standard
    let attached = edited.attached(to: "build")
    expectEqual(attached.entries.map(\.name), ["Quick fix", "Bug report", "Problem in production"], "Build has three ways in")
    expectEqual(attached.returns.count, 3, "three paths back end at Build")
    edited.removeStation("build")
    check(edited.station("build") == nil, "the station is gone")
    check(!edited.entries.contains { $0.station == "build" }, "its ways in go with it")
    check(!edited.returns.contains { $0.from == "build" || $0.to == "build" }, "and its paths back")
    expectEqual(edited.returns.map(\.label), ["lessons feed the next task"], "other paths back stay")
    check(edited.routes.allSatisfy { !$0.stations.contains("build") }, "every route leaves it out")
    expectEqual(edited.entries.count, standard.entries.count - 3, "other ways in stay")

    var moved = standard
    moved.moveStation("prove", by: -1)
    expectEqual(Array(moved.stations.map(\.id)[3...4]), ["prove", "build"], "a station moves one place left")
    expectEqual(moved.routes.first?.stations, ["orient", "prove", "build"], "routes follow the new order")
    moved.moveStation("orient", by: -1)
    expectEqual(moved.stations.first?.id, "orient", "the first station can't move further left")

    var grown = standard
    let design = grown.insertStation(named: "Design", at: 2)
    expectEqual(design, "design", "a new station's id comes from its name")
    expectEqual(grown.stations[2].name, "Design", "it goes where it was asked")
    expectEqual(grown.insertStation(named: "Design", at: 3), "design-2", "a second one with the same name gets its own id")
    expectEqual(grown.insertStation(named: "Shape", at: 0), "shape-2", "a new station never takes an existing id")
    expectEqual(grown.insertStation(named: "  ", at: 99), "station", "a station with no name gets a plain id, at the end")

    // A model's reply.
    var reply = WorkflowChat.modelJSONObject(standard)
    var stations = reply["stations"] as! [[String: Any]]
    stations.insert(["id": "design", "name": "Design", "job": "Mockups before the plan.", "gate": "you approve the mockups.", "steps": []], at: 2)
    stations[4]["name"] = "Make"
    reply["stations"] = stations
    var returns = reply["returns"] as! [[String: Any]]
    returns.append(["from": "review", "to": "nowhere", "label": "lost"])
    reply["returns"] = returns
    let proposal = WorkflowChat.proposal(from: ["reply": "Added Design and renamed Build.", "workflow": reply], base: standard)
    expectEqual(proposal.reply, "Added Design and renamed Build.", "the reply is kept")
    check(proposal.changes.contains("Added station Design, after Shape"), "the preview names the new station and where it goes")
    check(proposal.changes.contains("Renamed Build to Make"), "and the rename")
    expectEqual(proposal.removed.count, 1, "a path back to a station that isn't there is taken out")
    expectEqual(proposal.workflow?.entries.filter { $0.station == "build" }.count, 3, "a renamed station keeps its ways in")
    expectEqual(proposal.workflow?.station("shape")?.steps.map(\.id), standard.station("shape")?.steps.map(\.id), "unchanged steps keep their ids")
    expectEqual(proposal.workflow?.entries.map(\.id), standard.entries.map(\.id), "ways in keep their ids")

    let same = WorkflowChat.proposal(from: ["reply": "Which station do you mean?", "workflow": WorkflowChat.modelJSONObject(standard)], base: standard)
    check(same.workflow == nil && same.changes.isEmpty, "a reply that changes nothing offers nothing to apply")
    expectEqual(same.reply, "Which station do you mean?", "and shows the model's question")

    let empty = WorkflowChat.proposal(from: ["reply": "", "workflow": ["stations": [], "entries": [], "returns": [], "routes": []]], base: standard)
    check(empty.workflow == nil, "a reply with no stations changes nothing")

    let fenced = "Here you go:\n```json\n{\"reply\": \"Renamed.\", \"workflow\": \(WorkflowChat.modelJSON(standard).replacingOccurrences(of: "\"Ship\"", with: "\"Release\"", options: [], range: nil))}\n```"
    let loose = WorkflowChat.parseLoose(fenced, base: standard)
    check(loose.changes.contains("Renamed Ship to Release"), "JSON wrapped in a code fence is read")
    expectEqual(WorkflowChat.parseLoose("Sorry, I can't help.", base: standard).reply, "Sorry, I can't help.", "plain text shows as the reply")

    let failure = #"{"type": "result", "is_error": true, "result": "Not signed in"}"#
    do {
        _ = try WorkflowChat.parseCLI(failure, base: standard)
        check(false, "Claude Code's error is reported")
    } catch {
        expectEqual((error as? PlaybookError)?.message, "Not signed in", "Claude Code's error is reported")
    }
    let structured = try JSONSerialization.data(withJSONObject: ["is_error": false, "structured_output": ["reply": "Done.", "workflow": WorkflowChat.modelJSONObject(edited)]])
    let fromCLI = try WorkflowChat.parseCLI(String(decoding: structured, as: UTF8.self), base: standard)
    expectEqual(fromCLI.workflow?.stations.count, edited.stations.count, "Claude Code's structured output is read")
    check(fromCLI.changes.contains("Removed station Build"), "and compared with the line as it is")

    let arguments = WorkflowChat.cliArguments(request: "Add a Design station", workflow: standard)
    if let index = arguments.firstIndex(of: "--tools") {
        expectEqual(arguments[index + 1], "", "Claude Code gets no tools for this")
    } else {
        check(false, "Claude Code gets no tools for this")
    }
    let schema = WorkflowChat.schemaObject
    expectEqual(schema["required"] as? [String], ["reply", "workflow"], "the schema asks for a reply and the workflow")

    // The skills prompts.
    for kind in WorkflowPrompts.Kind.allCases {
        let text = WorkflowPrompts.prompt(kind, for: moved)
        check(moved.stations.allSatisfy { text.contains($0.name) }, "\(kind.title): names every station")
        check(text.contains("\"\(WorkflowPrompts.changeBoxName)\""), "\(kind.title): sends line changes back through the change box")
        check(text.contains("Don't commit or push"), "\(kind.title): commits and pushes nothing")
    }
    let asIs = WorkflowPrompts.prompt(.useAsTheyAre, for: standard)
    check(asIs.contains("Leaves when the slice's test and the whole suite pass."), "a station's gate reads after \"Leaves when\"")
    check(asIs.contains("A choice with consequences (any station)"), "a way in for any station says so")
    check(asIs.contains("leave each skill's text as it is"), "use as they are: skills aren't edited")
    let own = WorkflowPrompts.prompt(.makeYourOwn, for: standard)
    for phrase in ["Save the original", "Test before changing anything", "record every cut", "Test after", "as a floor"] {
        check(own.contains(phrase), "make your own: \(phrase)")
    }
    let command = WorkflowPrompts.terminalCommand(claude: "/opt/bin/claude", folder: "/Users/someone/code/it's mine", promptFile: "/tmp/prompt.txt", sessionName: "Setup · it's mine")
    expectEqual(command, #"cd '/Users/someone/code/it'\''s mine' && '/opt/bin/claude' --name 'Setup · it'\''s mine' "$(cat '/tmp/prompt.txt')"; rm -f '/tmp/prompt.txt'"#, "the Terminal command quotes its paths, and names the session")

    // What changed.
    expectEqual(WorkflowDiff.changes(from: standard, to: standard), [], "no changes, nothing listed")
    var reordered = standard
    reordered.stations[1].steps.reverse()
    expectEqual(WorkflowDiff.changes(from: standard, to: reordered), ["Shape: steps reordered"], "reordered steps are noticed")
}

/// Workflow › Skills lists every skill once, at the first place that uses it.
func workflowSkillGroupsChecks() {
    var workflow = Workflow.standard
    func use(_ station: String, _ names: [String]) { if let at = workflow.index(of: station) { workflow.stations[at].skills = names } }
    use("plan", ["plan-slices", "look-first"])
    use("build", ["test-first", "plan-slices", "gone-skill"])
    workflow.always = ["house-rules", "look-first"]
    workflow.team.leadSkill = "lead-team"
    let skills = ["house-rules", "test-first", "plan-slices", "look-first", "lead-team", "spare"].map { PlaybookSkill(name: $0) }
    let groups = SkillGroups.of(workflow, skills: skills)
    expectEqual(groups.map(\.title), workflow.stations.map(\.name) + ["For all work", "On no station"], "skills: by station in the workflow's order, then for all work, then the rest")
    func group(_ title: String) -> SkillGroups.Group? { groups.first { $0.title == title } }
    let plan = group(workflow.name(of: "plan")), build = group(workflow.name(of: "build"))
    expectEqual(plan?.skills.map(\.skill.name), ["plan-slices", "look-first"], "skills: a station's own are in its order")
    expectEqual(plan?.skills.map(\.also), [[workflow.name(of: "build")], ["all work"]], "skills: and say where else they're used")
    expectEqual(build?.skills.map(\.skill.name), ["test-first"], "skills: one listed at an earlier station isn't listed again")
    expectEqual(build?.again, ["plan-slices"], "skills: only named")
    expectEqual(build?.missing, ["gone-skill"], "skills: a name nobody has is said to be missing")
    check(group("For all work")?.skills.map(\.skill.name) == ["house-rules"] && group("For all work")?.again == ["look-first"], "skills: the ones for all work")
    check(group("On no station")?.skills.map(\.skill.name) == ["lead-team", "spare"] && group("On no station")?.skills.map(\.also) == [["the lead"], []], "skills: the lead's is on no station, and says so")
    expectEqual(groups.flatMap(\.skills).count, skills.count, "skills: every one is there once")
    expectEqual(SkillGroups.of(.standard, skills: []).map(\.title), Workflow.standard.stations.map(\.name) + ["For all work"], "skills: without any, there are places to add one to")

    // One that's removed isn't named anywhere either, or tools would be told to use it.
    var book = Playbook()
    (book.workflow, book.skills) = (workflow, skills)
    book.removeSkill(skills[2].id)
    book.removeSkill(skills[3].id)
    book.removeSkill(skills[4].id)
    let left = SkillGroups.of(book.workflow!, skills: book.skills)
    check(left.flatMap(\.missing) == ["gone-skill"] && left.flatMap(\.again).isEmpty && book.workflow?.team.leadSkill == nil && book.skills.count == 3, "skills: a removed one leaves its stations, all work and the lead")

    // A name reaches the skill and its stations once it can have it. Until then both keep the one it had.
    var typing = Playbook()
    (typing.workflow, typing.skills) = (workflow, skills)
    func type(_ text: String) -> [String] {
        typing.renameSkill(skills[2].id, typed: text, before: "plan-slices")
        return [typing.skills[2].name] + (typing.workflow?.station("plan")?.skills ?? [])
    }
    expectEqual(type("small-step"), ["small-step", "small-step", "look-first"], "skills: a typed name is its stations' too")
    expectEqual(type("small-step "), ["small-step", "small-step", "look-first"], "skills: a space at its end changes nothing")
    expectEqual(type("Small Steps"), ["small-steps", "small-steps", "look-first"], "skills: words are made into a name")
    expectEqual(type("test-first"), ["plan-slices", "plan-slices", "look-first"], "skills: one another skill has puts back the name it had")
    check(typing.workflow?.station("build") == workflow.station("build") && typing.skills == skills, "skills: and leaves the other skill's stations alone")
    expectEqual(type("  "), ["plan-slices", "plan-slices", "look-first"], "skills: a blank one too")
    let added = PlaybookSkill(name: "")
    typing.skills.append(added)
    typing.renameSkill(added.id, typed: "test-first", before: "")
    check(typing.skills.last?.name == "" && typing.workflow == workflow, "skills: a new one stays without a name until it has one of its own")
}
