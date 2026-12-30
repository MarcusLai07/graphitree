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

    // The Playbook screen saves its whole copy, which may be older than what Workflow saved.
    var held = Playbook()
    held.skills = [PlaybookSkill(name: "write-spec"), PlaybookSkill(name: "plan-slices")]
    held.workflow = saved
    try PlaybookFile.save(held, to: out)
    var newer = held
    newer.workflow = edited
    newer.skills[0].name = "write-design"
    newer.skills.removeLast()
    try PlaybookFile.save(newer, to: out)
    held.habits["never"] = "Don't guess."
    let kept = PlaybookFile.keepingWorkflowAndSkills(held, in: out)
    check(kept.workflow == newer.workflow && kept.skills == newer.skills && kept.habits == held.habits, "a reviewed workflow and its skills aren't put back by an older copy of the Playbook, whose own edits stay")
    try manager.removeItem(at: playbook)
    let alone = PlaybookFile.keepingWorkflowAndSkills(held, in: out)
    check(alone.workflow == held.workflow && alone.skills == held.skills, "when the file is gone, its own go in")

    // The saved workflow changed after the draft was started.
    check(removal?.isBehind(saved) == false, "a draft of what's saved isn't behind")
    copy = saved
    copy.stations[0].gate = "someone says so."
    check(removal?.isBehind(copy) == true, "it is once something else was saved")
    check(removal?.isBehind(nil) == true && WorkflowDraft(from: nil, to: saved)?.isBehind(nil) == false, "also when that's the default")
    check(removal?.changes(from: copy).contains { $0.hasPrefix("Orient leaves when") } == true, "and the review says what saving would put back")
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

/// Changed skills wait with the workflow's changes, in the same file, and reach no repo before they're saved.
func workflowDraftSkillsChecks() throws {
    let manager = FileManager.default
    let root = URL(fileURLWithPath: manager.temporaryDirectory.resolvingSymlinksInPath().path).appendingPathComponent("graphitree-draft-skills-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: root) }
    let out = root.appendingPathComponent("graphitree-data")
    try manager.createDirectory(at: out, withIntermediateDirectories: true)

    let spec = PlaybookSkill(name: "write-spec", description: "Before a plan.", body: "Ask first.")
    let slices = PlaybookSkill(name: "plan-slices", description: "Small steps.", body: "Slice it.")
    let saved = [spec, slices]
    func draft(_ change: (inout [PlaybookSkill]) -> Void, from workflow: Workflow? = nil, to now: Workflow? = nil) -> WorkflowDraft? {
        var skills = saved
        change(&skills)
        return WorkflowDraft(from: workflow, to: now, startedFrom: workflow, skills: .init(from: saved, to: skills, startedFrom: saved))
    }

    // What the review says, one line for each change.
    func says(_ what: String, _ expected: [String], _ change: (inout [PlaybookSkill]) -> Void) {
        expectEqual(draft(change)?.changes(from: nil, skills: saved), expected, what)
    }
    check(draft { _ in } == nil, "nothing waits when the skills are as saved")
    says("new instructions", ["write-spec: new text"]) { $0[0].body = "Ask first, then write." }
    says("a new description", ["write-spec: new description"]) { $0[0].description = "Before any plan." }
    says("a new skill", ["Added skill tidy-notes, a draft"]) { $0.append(PlaybookSkill(name: "tidy-notes", drafted: true)) }
    says("one that's checked", ["Added skill tidy-notes"]) { $0.append(PlaybookSkill(name: "tidy-notes")) }
    says("one without a name yet", ["Added skill (no name)"]) { $0.append(PlaybookSkill(name: "")) }
    says("a removed one", ["Removed skill plan-slices"]) { $0.remove(at: 1) }
    says("a draft again", ["write-spec: a draft again, so no repo gets it"]) { $0[0].drafted = true }
    says("who it goes to", ["write-spec: goes to personal repos only"]) { $0[0].reach = .personal }
    says("which repos", ["write-spec: goes to personal/kiln, personal/ledger only"]) { $0[0].reach = .repos; $0[0].repos = ["personal/kiln", "personal/ledger"] }
    says("for one tool", ["write-spec: for Claude Code only"]) { $0[0].claudeOnly = true }
    says("its files", ["write-spec: changed files scripts/check.sh"]) { $0[0].files = [SkillFile(path: "scripts/check.sh", text: "true")] }
    says("several at once", ["write-spec: new text, for Claude Code only", "Removed skill plan-slices"]) {
        $0[0].body = "Ask."
        $0[0].claudeOnly = true
        $0.remove(at: 1)
    }
    says("what has no words of its own", ["write-spec: changed"]) { $0[0].source = "personal/kiln" }
    var waiting = spec
    waiting.drafted = true
    expectEqual(SkillDiff.changes(from: [waiting], to: [spec]).map(\.line), ["write-spec: marked as checked"], "a draft that's checked")

    // A new name takes its stations along, and is one change.
    var placed = Workflow.standard
    placed.stations[1].skills = ["write-spec"]
    placed.always = ["write-spec"]
    var renamed = placed
    renamed.stations[1].skills = ["write-design"]
    renamed.always = ["write-design"]
    let rename = draft({ $0[0].name = "write-design" }, from: placed, to: renamed)
    expectEqual(rename?.changes(from: placed, skills: saved), ["Renamed skill write-spec to write-design"], "a rename is one line, without its stations")
    renamed.stations[2].skills = ["write-design"]
    expectEqual(draft({ $0[0].name = "write-design" }, from: placed, to: renamed)?.changes(from: placed, skills: saved), ["\(placed.stations[2].name) uses write-design", "Renamed skill write-spec to write-design"], "and what else changed is still said")

    // Two renames where one takes the other's old name.
    var two = placed, swapped = placed
    two.stations[1].skills = ["write-spec", "plan-slices"]
    swapped.stations[1].skills = ["plan-slices", "small-steps"]
    swapped.always = ["plan-slices"]
    expectEqual(draft({ $0[1].name = "small-steps"; $0[0].name = "plan-slices" }, from: two, to: swapped)?.changes(from: two, skills: saved),
                ["Renamed skill write-spec to plan-slices", "Renamed skill plan-slices to small-steps"], "two renames are two lines when one takes the other's old name")

    // The old and the new text, for the review.
    let text = SkillDiff.changes(from: saved, to: draft { $0[0].body = "Ask first, then write." }!.skills!.skills)
    check(text.count == 1 && text[0].before?.contains("Ask first.") == true && text[0].after?.contains("Ask first, then write.") == true, "a changed skill has its old and its new text")
    let marked = SkillDiff.changes(from: [waiting], to: [spec])
    check(marked[0].before == nil && marked[0].after == nil, "one whose text is the same has none to compare")

    func compared(_ old: String, _ new: String) -> [String] {
        SkillDiff.lines(from: old, to: new).map { ($0.kind == .same ? "  " : $0.kind == .added ? "+ " : "- ") + $0.text }
    }
    expectEqual(compared("a\nb", "a\nc"), ["  a", "- b", "+ c"], "a changed line is taken away and added")
    expectEqual(compared("a\nb\nc", "a\nb\nc"), ["  a", "  b", "  c"], "text that's the same has no marks")
    expectEqual(compared("", "a\nb"), ["+ a", "+ b"], "a new skill is all added")
    expectEqual(compared("a\nb", ""), ["- a", "- b"], "a removed one is all taken away")
    expectEqual(compared("a\nb\nc", "b\nc\nd"), ["- a", "  b", "  c", "+ d"], "lines that only moved up stay the same")
    let long = (1...20).map(String.init)
    let shown = SkillDiff.parts(from: long.joined(separator: "\n"), to: (long.prefix(9) + ["ten"] + long.suffix(10)).joined(separator: "\n"))
    expectEqual(shown.map { $0.lines.map(\.text).joined(separator: " ") + ($0.isHidden ? " hidden" : "") }, ["1 2 3 4 5 6 hidden", "7 8 9 10 ten 11 12 13", "14 15 16 17 18 19 20 hidden"], "what's the same far from a change is folded away")
    expectEqual(SkillDiff.parts(from: "a\nb\nc\nd\ne", to: "a\nb\nc\nd\nx").map(\.isHidden), [false], "but not a line or two")

    // On disk, with the workflow's own changes and without.
    let skillsOnly = draft { $0[0].body = "Ask first, then write." }!
    try WorkflowDraft.keep(skillsOnly, in: out)
    expectEqual(WorkflowDraft.load(from: out), skillsOnly, "changed skills are still there when Workflow is opened again")
    check(!skillsOnly.changesWorkflow && WorkflowDraft.load(from: out)?.changesWorkflow == false, "and aren't taken for a reset of the workflow")
    let both = draft({ $0.remove(at: 1) }, from: placed, to: nil)!
    try WorkflowDraft.keep(both, in: out)
    expectEqual(WorkflowDraft.load(from: out), both, "beside a reset they read back too")

    // The file as 0.16.0 wrote it.
    struct Old: Encodable { let version = 1; let base: Workflow?; let workflow: Workflow?; let goesBackToDefault: Bool }
    try JSONEncoder().encode(Old(base: placed, workflow: renamed, goesBackToDefault: false)).write(to: out.appendingPathComponent(WorkflowDraft.fileName))
    var old = WorkflowDraft.load(from: out)
    check(old?.workflow == renamed && old?.base == placed && old?.skills == nil && old?.changesWorkflow == true, "an earlier version's waiting changes still read")
    try JSONEncoder().encode(Old(base: placed, workflow: nil, goesBackToDefault: true)).write(to: out.appendingPathComponent(WorkflowDraft.fileName))
    old = WorkflowDraft.load(from: out)
    check(old?.workflow == nil && old?.changesWorkflow == true, "and so does its reset")

    // What saving makes of the Playbook, which may have changed since.
    var book = Playbook()
    book.skills = saved
    expectEqual(skillsOnly.applied(to: book).workflow, nil, "saving a skill doesn't write the default workflow down")
    expectEqual(skillsOnly.applied(to: book).skills.map(\.body), ["Ask first, then write.", "Slice it."], "it changes the skill")
    book.workflow = placed
    expectEqual(skillsOnly.applied(to: book).workflow, placed, "and leaves a workflow that was saved meanwhile")
    check(both.applied(to: book).workflow == nil && both.applied(to: book).skills == [spec], "both parts go in together")
    expectEqual(WorkflowDraft(from: placed, to: renamed)?.applied(to: book).skills, saved, "and the workflow's alone leaves the skills")

    // Saved again since the changes were started.
    check(!skillsOnly.isBehind(placed, skills: saved), "a workflow saved since doesn't put a skill's change behind")
    check(skillsOnly.isBehind(nil, skills: [spec]), "other skills do")
    check(WorkflowDraft(from: placed, to: renamed)?.isBehind(placed, skills: [spec]) == false, "but not the workflow's own changes")

    // A served repo gets what's saved, and nothing before.
    let kiln = root.appendingPathComponent("personal/kiln")
    try manager.createDirectory(at: kiln, withIntermediateDirectories: true)
    _ = try ProcessRunner.run("/usr/bin/git", ["-C", kiln.path, "init", "-q", "-b", "main"], timeout: 30)
    try PlaybookFile.save(book, to: out)
    expectEqual(try WorkflowServing.serve([.init(path: kiln.path, project: "personal/kiln", purpose: .personal)], workflow: placed, playbook: book, outDirectory: out).problems, [:], "a repo is served the skill")
    func served() -> String { (try? String(contentsOf: kiln.appendingPathComponent(".agents/skills/write-spec/SKILL.md"), encoding: .utf8)) ?? "none" }
    try WorkflowDraft.keep(skillsOnly, in: out)
    WorkflowServing.refreshStore(outDirectory: out)
    check(served().hasSuffix("Ask first.\n"), "a change that waits doesn't reach it")
    let next = skillsOnly.applied(to: book)
    expectEqual(WorkflowServing.effects(of: placed, playbook: next, saved: book, outDirectory: out).map(\.lines), [["New text: write-spec"]], "the review says which of a repo's skills get new text")
    expectEqual(WorkflowServing.effects(of: placed, playbook: book, saved: book, outDirectory: out).map(\.lines), [[]], "and nothing when none do")
    try PlaybookFile.save(skillsOnly.applied(to: PlaybookFile.load(from: out)), to: out)
    WorkflowServing.refreshStore(outDirectory: out)
    check(served().hasSuffix("Ask first, then write.\n"), "and does once it's saved")
}

/// What's on screen when something else is saved or kept meanwhile: by a restore, another window or the
/// Playbook's chat.
func workflowDraftWindowsChecks() throws {
    let spec = PlaybookSkill(name: "write-spec", body: "Ask first."), slices = PlaybookSkill(name: "plan-slices", body: "Slice it.")
    var specHere = spec, specThere = spec
    specHere.body = "Ask here."
    specThere.body = "Ask there."
    func line(_ job: String) -> Workflow { var line = Workflow.standard; line.stations[0].job = job; return line }
    func book(_ workflow: Workflow?, _ skills: [PlaybookSkill]) -> Playbook { var book = Playbook(); (book.workflow, book.skills) = (workflow, skills); return book }
    let start = book(line("Start."), [spec, slices])
    func draft(_ workflow: Workflow? = nil, _ skills: [PlaybookSkill]? = nil) -> WorkflowDraft? {
        WorkflowDraft(from: start.workflow, to: workflow ?? start.workflow, startedFrom: start.workflow, skills: skills.flatMap { .init(from: start.skills, to: $0, startedFrom: start.skills) })
    }
    /// What saving the screen as it is would leave.
    func saving(_ shown: WorkflowDraft.Shown, over book: Playbook) -> Playbook {
        WorkflowDraft(from: book.workflow, to: shown.isCustom ? shown.workflow : nil, startedFrom: shown.startedFrom,
                      skills: .init(from: book.skills, to: shown.skills, startedFrom: shown.skillsStartedFrom))?.applied(to: book) ?? book
    }

    // Saved again elsewhere: what wasn't changed here follows it.
    let later = book(line("Later."), [spec, slices, PlaybookSkill(name: "tidy-notes")])
    let skillOnly = WorkflowDraft.shown(draft(nil, [specHere, slices]), over: book(line("Later."), start.skills))
    check(skillOnly.workflow == line("Later.") && skillOnly.skills == [specHere, slices], "windows: a skill's change is shown over the workflow that was saved since")
    expectEqual(saving(skillOnly, over: book(line("Later."), start.skills)).workflow, line("Later."), "windows: and saving it doesn't put the older workflow back")
    let lineOnly = WorkflowDraft.shown(draft(line("Mine.")), over: later)
    check(lineOnly.workflow == line("Mine.") && lineOnly.skills == later.skills, "windows: the workflow's change is shown over the skills that were saved since")
    expectEqual(saving(lineOnly, over: later).skills, later.skills, "windows: and saving it doesn't put the older skills back")
    check(lineOnly.startedFrom == start.workflow && lineOnly.skillsStartedFrom == later.skills, "windows: what was changed remembers what it started from")
    let none = WorkflowDraft.shown(nil, over: Playbook())
    check(!none.isCustom && none.workflow == .standard && none.skills.isEmpty, "windows: with nothing saved it's Graphitree's default")
    let reset = WorkflowDraft.shown(WorkflowDraft(from: start.workflow, to: nil), over: start)
    check(!reset.isCustom && reset.workflow == .standard && reset.startedFrom == start.workflow, "windows: a reset that waits stays one")

    // Kept elsewhere: what waits there comes in, except over what was changed here since.
    func joined(_ mine: WorkflowDraft?, kept: WorkflowDraft?, there: WorkflowDraft?) -> WorkflowDraft? { WorkflowDraft.joining(mine, kept: kept, there: there) }
    let theirs = draft(line("There."), [specThere, slices])
    expectEqual(joined(nil, kept: nil, there: theirs), theirs, "windows: a window without changes takes the ones another one kept")
    expectEqual(joined(theirs, kept: theirs, there: nil), nil, "windows: and lets them go when they're saved or discarded there")
    expectEqual(joined(draft(line("Here.")), kept: nil, there: draft(nil, [specThere, slices])), draft(line("Here."), [specThere, slices]), "windows: a station changed here and a skill changed there both wait")
    expectEqual(joined(draft(nil, [specHere, slices]), kept: nil, there: draft(line("There."))), draft(line("There."), [specHere, slices]), "windows: and the other way round")
    expectEqual(joined(draft(nil, [specHere, slices]), kept: nil, there: theirs), draft(line("There."), [specHere, slices]), "windows: a skill typed here stays when one was changed there too")
    expectEqual(joined(draft(line("Here.")), kept: nil, there: nil), draft(line("Here.")), "windows: what was changed here isn't let go")

    // A file that can't be read isn't one without changes.
    let broken = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-draft-broken-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: broken) }
    try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
    check(!WorkflowDraft.isUnreadable(in: broken), "windows: without a file nothing is unreadable")
    try WorkflowDraft.keep(theirs, in: broken)
    check(!WorkflowDraft.isUnreadable(in: broken), "windows: nor with one that reads")
    try Data("{".utf8).write(to: broken.appendingPathComponent(WorkflowDraft.fileName))
    check(WorkflowDraft.isUnreadable(in: broken), "windows: a broken one is")

    // A skill written into the file by hand has no id. It's the same one on every read.
    let out = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-draft-windows-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: out) }
    try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
    try Data(#"{"skills":[{"name":"by-hand","body":"One."},{"name":"by-hand","body":"Two."},{"id":"nonsense","name":"other"}]}"#.utf8).write(to: out.appendingPathComponent(PlaybookFile.jsonName))
    let first = PlaybookFile.load(from: out).skills, second = PlaybookFile.load(from: out).skills
    check(first.count == 3 && first == second, "windows: a skill without an id isn't a new one each time it's read")
    expectEqual(Set(first.map(\.id)).count, 3, "windows: and two with one name stay two")
}

/// A skill the Playbook's chat writes waits for the same review.
func workflowDraftChatChecks() throws {
    let manager = FileManager.default
    let out = manager.temporaryDirectory.appendingPathComponent("graphitree-draft-chat-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: out) }
    try manager.createDirectory(at: out, withIntermediateDirectories: true)
    var book = Playbook()
    book.skills = [PlaybookSkill(name: "write-spec", description: "Before a plan.", body: "Ask first.")]
    try PlaybookFile.save(book, to: out)
    func waiting() -> [PlaybookSkill]? { WorkflowDraft.load(from: out)?.skills?.skills }

    try WorkflowDraft.keepSkill(SkillDraft(name: "write-spec", body: "Ask twice."), in: out)
    check(waiting()?.first?.body == "Ask twice." && waiting()?.first?.drafted == false && waiting()?.first?.description == "Before a plan.", "chat: a checked skill it rewrites waits, and stays checked")
    expectEqual(PlaybookFile.load(from: out).skills, book.skills, "chat: nothing is saved")
    try WorkflowDraft.keepSkill(SkillDraft(name: "tidy-notes", description: "Weekly.", body: "Look."), in: out)
    expectEqual(waiting()?.map { "\($0.name) \($0.drafted)" }, ["write-spec false", "tidy-notes true"], "chat: a new one is a draft, beside the first change")

    // On top of what waits already, by hand or in the workflow.
    var mine = book.skills
    mine[0].description = "Before any plan."
    var line = Workflow.standard
    line.stations[0].gate = "someone says so."
    try WorkflowDraft.keep(WorkflowDraft(from: nil, to: line, startedFrom: nil, skills: .init(from: book.skills, to: mine, startedFrom: book.skills)), in: out)
    try WorkflowDraft.keepSkill(SkillDraft(name: "write-spec", body: "Ask twice."), in: out)
    check(waiting()?.first?.description == "Before any plan." && waiting()?.first?.body == "Ask twice.", "chat: it builds on your own waiting change")
    check(WorkflowDraft.load(from: out)?.workflow == line && WorkflowDraft.load(from: out)?.isBehind(nil, skills: book.skills) == false, "chat: and the workflow's changes wait on")

    // It's told the text it would replace, which may be one that waits.
    func told(_ said: String...) -> String {
        var now = book
        now.skills = [PlaybookSkill(name: "write-spec", body: "Ask three times."), PlaybookSkill(name: "write", body: "Only write."), PlaybookSkill(name: "tidy-notes", body: "Look twice.")]
        return PlaybookChat.instructions(playbook: now, scan: nil, searchesWeb: false, asksForJSON: false, turns: said.map { ChatTurn(role: .user, text: $0) })
    }
    check(told("Make write-spec shorter").contains("Ask three times."), "chat: a skill you name comes with its text")
    check(told("Make the Write Spec skill shorter").contains("Ask three times."), "chat: also when it's said in words")
    check(told("Look at write-spec", "Shorter, please").contains("Ask three times."), "chat: and later in the conversation")
    check(!told("Make write-spec shorter").contains("Look twice.") && !told("Make write-spec shorter").contains("Only write."), "chat: the others don't")
    check(!told("Tidy up").contains("<skill-text>"), "chat: part of a name isn't naming it")
    try WorkflowDraft.keep(nil, in: out)
    try WorkflowDraft.keepSkill(SkillDraft(name: "write-spec", body: "Ask first."), in: out)
    check(WorkflowDraft.load(from: out) == nil, "chat: the same text again leaves nothing waiting")

    // Files that can't be read are left alone.
    let playbook = out.appendingPathComponent(PlaybookFile.jsonName)
    try Data("not json".utf8).write(to: playbook)
    var refused = false
    do { try WorkflowDraft.keepSkill(SkillDraft(name: "write-spec", body: "Ask."), in: out) } catch { refused = true }
    check(refused && WorkflowDraft.load(from: out) == nil, "chat: a Playbook that can't be read isn't taken for one without skills")
}
