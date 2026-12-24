import Foundation

// Checks for changes to the workflow that wait to be reviewed: the draft on disk, what it says
// changed, and what saving it would do in each served repo. Called from main.swift.

func workflowDraftChecks() throws {
    let manager = FileManager.default
    let root = manager.temporaryDirectory.appendingPathComponent("graphitree-draft-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: root) }
    let out = root.appendingPathComponent("graphitree-data")
    try manager.createDirectory(at: out, withIntermediateDirectories: true)

    var saved = Workflow.standard
    func use(_ names: [String], at station: String, in workflow: inout Workflow) {
        if let index = workflow.index(of: station) { workflow.stations[index].skills = names }
    }
    use(["write-spec", "plan-slices"], at: "prove", in: &saved)
    saved.always = ["kiln-habits", "kiln-words"]

    // What counts as a change.
    check(WorkflowDraft(from: saved, to: saved) == nil, "nothing waits when the screen shows what's saved")
    check(WorkflowDraft(from: nil, to: nil) == nil, "nor when both are the default")
    check(WorkflowDraft(from: nil, to: .standard) == nil, "nor when the default was edited and put back by hand")
    var edited = saved
    use(["plan-slices"], at: "prove", in: &edited)
    let removal = WorkflowDraft(from: saved, to: edited)
    expectEqual(removal?.changes(from: saved), ["Prove no longer uses write-spec"], "a skill taken off waits, and is named")
    use(["write-spec", "plan-slices"], at: "prove", in: &edited)
    check(WorkflowDraft(from: saved, to: edited) == nil, "putting it back leaves nothing waiting")
    use(["plan-slices", "write-spec"], at: "prove", in: &edited)
    expectEqual(WorkflowDraft(from: saved, to: edited)?.changes(from: saved), ["Prove's skills in a new order: plan-slices, write-spec"], "a new order is said too")
    var retyped = saved
    retyped.stations[1].steps[0].id = "another"
    retyped.entries[0].id = "another"
    retyped.returns[0].id = "another"
    retyped.routes[0].id = "another"
    check(WorkflowDraft(from: saved, to: retyped) == nil, "a step removed and written again the same isn't a change")

    let reset = WorkflowDraft(from: saved, to: nil)
    expectEqual(reset?.changes(from: saved).first, "Goes back to Graphitree's default workflow", "a reset waits, and says what it is")
    check(reset?.changes(from: saved).contains("Prove no longer uses write-spec, plan-slices") == true, "with what that takes away")
    var copy = Workflow.standard
    expectEqual(WorkflowDraft(from: copy, to: nil)?.changes(from: copy), ["Goes back to Graphitree's default workflow"], "also when yours reads the same as the default today")

    // On disk.
    let playbook = out.appendingPathComponent(PlaybookFile.jsonName)
    check(WorkflowDraft.load(from: out) == nil, "no file, no draft")
    try WorkflowDraft.keep(removal, in: out)
    expectEqual(WorkflowDraft.load(from: out), removal, "a draft is still there when Workflow is opened again")
    check(!manager.fileExists(atPath: playbook.path), "and keeping one doesn't touch playbook.json")
    try WorkflowDraft.keep(reset, in: out)
    check(WorkflowDraft.load(from: out)?.workflow == nil && WorkflowDraft.load(from: out)?.base == saved, "a waiting reset reads back as one")
    try WorkflowDraft.keep(nil, in: out)
    check(((try? manager.contentsOfDirectory(atPath: out.path)) ?? ["?"]).isEmpty, "without one the file goes")
    try WorkflowDraft.keep(nil, in: out)
    try Data("not json".utf8).write(to: out.appendingPathComponent(WorkflowDraft.fileName))
    check(WorkflowDraft.load(from: out) == nil, "one that can't be read is none, not a reset")
    try Data("{}".utf8).write(to: out.appendingPathComponent(WorkflowDraft.fileName))
    check(WorkflowDraft.load(from: out) == nil, "and neither is an empty one")
    // It isn't written over: SafetyChecks has that.
    try manager.removeItem(at: out.appendingPathComponent(WorkflowDraft.fileName))

    // Two windows share the file: one with nothing waiting leaves the other's changes there.
    try WorkflowDraft.keep(removal, in: out)
    try WorkflowDraft.clear(nil, in: out)
    try WorkflowDraft.clear(reset, in: out)
    expectEqual(WorkflowDraft.load(from: out), removal, "clearing leaves changes another window put there")
    try WorkflowDraft.clear(removal, in: out)
    check(WorkflowDraft.load(from: out) == nil, "and takes away its own")

    // The Playbook screen saves its whole copy, which may be older than the workflow.
    var held = Playbook()
    held.skills = [PlaybookSkill(name: "write-spec"), PlaybookSkill(name: "plan-slices")]
    held.workflow = saved
    try PlaybookFile.save(held, to: out)
    var newer = held
    newer.workflow = edited
    newer.workflow?.stations[0].gate = "someone says so."
    try PlaybookFile.save(newer, to: out)
    held.skills[1].description = "Edited since."
    let known = saved
    var kept = PlaybookFile.keepingWorkflow(held, known: known, in: out)
    check(kept.workflow == newer.workflow && kept.skills == held.skills, "a reviewed workflow isn't put back by an older copy of the Playbook, whose own edits stay")
    held.skills[0].name = "write-design"
    held.carrySkillRename(of: held.skills[0].id, from: "write-spec")
    kept = PlaybookFile.keepingWorkflow(held, known: known, in: out)
    expectEqual(kept.workflow?.station("prove")?.skills, ["plan-slices", "write-design"], "and a skill renamed there keeps its place in the newer one")
    expectEqual(PlaybookFile.keepingWorkflow(held, known: newer.workflow, in: out).workflow, held.workflow, "with nothing saved since, its own goes in")
    try manager.removeItem(at: playbook)
    expectEqual(PlaybookFile.keepingWorkflow(held, known: known, in: out).workflow, held.workflow, "as it does when the file is gone")

    // The saved workflow changed after the draft was started.
    check(removal?.isBehind(saved) == false, "a draft of what's saved isn't behind")
    copy = saved
    copy.stations[0].gate = "someone says so."
    check(removal?.isBehind(copy) == true, "it is once something else was saved")
    check(removal?.isBehind(nil) == true && WorkflowDraft(from: nil, to: saved)?.isBehind(nil) == false, "also when that's the default")
    check(removal?.changes(from: copy).contains { $0.hasPrefix("Orient leaves when") } == true, "and the review says what saving would put back")
}

/// A skill renamed in the Playbook keeps its stations in changes that wait, too.
func workflowDraftRenameChecks() throws {
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-draft-rename-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: out) }
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    var book = Playbook()
    book.skills = [PlaybookSkill(name: "write-spec"), PlaybookSkill(name: "plan-slices")]
    var saved = Workflow.standard
    saved.stations[1].skills = ["write-spec"]
    book.workflow = saved
    var waiting = saved
    waiting.stations[2].skills = ["write-spec", "plan-slices"]
    try WorkflowDraft.keep(WorkflowDraft(from: saved, to: waiting), in: out)

    let id = book.skills[0].id
    book.skills[0].name = "write-design"
    book.carrySkillRename(of: id, from: "write-spec")
    WorkflowDraft.carrySkillRename(of: id, from: "write-spec", in: book, directory: out)
    let draft = WorkflowDraft.load(from: out)
    expectEqual(draft?.changes(from: book.workflow), ["Plan uses write-design, plan-slices"], "a rename isn't a change to review, and the new name waits in its place")
    check(draft?.isBehind(book.workflow) == false, "nor does it leave the changes behind")

    book.skills[0].name = "plan-slices"
    WorkflowDraft.carrySkillRename(of: id, from: "write-design", in: book, directory: out)
    expectEqual(WorkflowDraft.load(from: out), draft, "a name another skill has changes nothing")
    try WorkflowDraft.keep(nil, in: out)
    WorkflowDraft.carrySkillRename(of: id, from: "write-design", in: book, directory: out)
    check(WorkflowDraft.load(from: out) == nil, "and with nothing waiting, nothing is made")
}

/// Every change a person can make is said in the review: none is silent.
func workflowDraftWordsChecks() {
    var base = Workflow.standard
    base.stations[3].skills = ["one", "two"]
    base.always = ["three", "four"]
    func says(_ what: String, _ expected: [String], _ change: (inout Workflow) -> Void) {
        var changed = base
        change(&changed)
        expectEqual(WorkflowDiff.changes(from: base, to: changed), expected, what)
    }
    let shape = base.stations[1].steps.map(\.name)
    says("a removed step is named", ["Shape: removed step \(shape[0])"]) { $0.stations[1].steps.removeFirst() }
    says("so are added and changed ones", ["Shape: added step Sleep on it, changed step \(shape[1])"]) {
        $0.stations[1].steps[1].what = "Something else."
        $0.stations[1].steps.append(WorkflowStep(name: "Sleep on it"))
    }
    says("several at once", ["Shape: removed steps \(shape[0]), \(shape[1])"]) { $0.stations[1].steps.removeFirst(2) }
    says("a step without a name yet", ["Shape: added step (no name)"]) { $0.stations[1].steps.append(WorkflowStep(name: "")) }
    says("skills for all work in a new order", ["Skills for all work in a new order: four, three"]) { $0.always.reverse() }
    says("ways in in a new order", ["Ways in are in a new order"]) { $0.entries.swapAt(0, 1) }
    says("paths back in a new order", ["Paths back are in a new order"]) { $0.returns.swapAt(0, 1) }
    says("routes in a new order", ["Routes are in a new order"]) { $0.routes.swapAt(0, 1) }

    // What's in something new is said with it, since nothing else on the review shows it.
    says("everything in a new station", ["Added station Design, after Orient", "Design's job: Mockups.", "Design leaves when you say so.", "Design: added steps Draw, Show",
                                         "Design uses one, five", "Design in a team: read-only workers"]) {
        $0.stations.insert(WorkflowStation(id: "design", name: "Design", job: "Mockups.", gate: "you say so.", steps: [WorkflowStep(name: "Draw"), WorkflowStep(name: "Show")],
                                           skills: ["one", "five"], split: .read), at: 1)
    }
    says("a new way in's note", ["Added way in \"Hunch\" at Orient: Ask twice."]) { $0.entries.append(WorkflowEntry(name: "Hunch", station: "orient", watch: "Ask twice.")) }
    says("what a new route is for", ["Added route \"Tiny\" (typos): Orient"]) { $0.routes.append(WorkflowRoute(name: "Tiny", when: "typos", stations: ["orient"])) }
    // A new order is said beside other changes to the same list.
    says("steps moved and added", ["Shape: added step Sleep on it, steps reordered"]) {
        $0.stations[1].steps.swapAt(0, 1)
        $0.stations[1].steps.append(WorkflowStep(name: "Sleep on it"))
    }
    says("skills moved and added", ["\(base.stations[3].name) uses five", "\(base.stations[3].name)'s skills in a new order: two, one, five"]) { $0.stations[3].skills = ["two", "one", "five"] }
    says("ways in moved and removed", ["Removed way in \"\(base.entries[2].name)\"", "Ways in are in a new order"]) {
        $0.entries.remove(at: 2)
        $0.entries.swapAt(0, 1)
    }

    // Any one edit, or several, leaves at least one line, and only then.
    var seed: UInt64 = 20_261_223
    func random(_ count: Int) -> Int {
        seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((seed >> 33) % UInt64(max(count, 1)))
    }
    var silent = 0, noisy = 0
    for _ in 0..<2_000 {
        var changed = base
        for _ in 0...random(3) {
            let at = random(changed.stations.count)
            switch random(16) {
            case 0: changed.stations[at].name += "!"
            case 1: changed.stations[at].job = "Job \(random(3))"
            case 2: changed.stations[at].gate = ""
            case 3: changed.stations[at].steps.append(WorkflowStep(name: ["", "New", "New"][random(3)]))
            case 4: if !changed.stations[at].steps.isEmpty { changed.stations[at].steps.removeLast() }
            case 5: changed.stations[at].steps.shuffle(with: random)
            case 6: changed.stations[at].skills = [["two", "one"], [], ["one"], ["one", "two", "five"]][random(4)]
            case 7: changed.stations[at].split = WorkflowSplit.allCases[random(3)]
            case 8: changed.always.shuffle(with: random)
            case 9: changed.entries.append(WorkflowEntry(name: ["", "Bug report"][random(2)], station: nil))
            case 10: if !changed.entries.isEmpty { changed.entries[random(changed.entries.count)].watch += "." }
            case 11: if !changed.returns.isEmpty { changed.returns.append(changed.returns[0]) }
            case 12: if !changed.routes.isEmpty { changed.routes[random(changed.routes.count)].when = "Later" }
            case 13: changed.team.workers = 1 + random(5)
            case 14: if changed.stations.count > 1 { changed.removeStation(changed.stations[at].id) }
            default: changed.moveStation(changed.stations[at].id, by: 1)
            }
        }
        let lines = WorkflowDiff.changes(from: base, to: changed)
        if changed.reads(as: base) { if !lines.isEmpty { noisy += 1 } } else if lines.isEmpty { silent += 1 }
    }
    expectEqual(silent, 0, "no change to the workflow is left out of the review")
    expectEqual(noisy, 0, "and nothing is listed when nothing changed")
}

extension Array {
    /// A shuffle from the check's own numbers, so it's the same every time.
    fileprivate mutating func shuffle(with random: (Int) -> Int) {
        for index in indices.reversed() where index > 0 { swapAt(index, random(index + 1)) }
    }
}
