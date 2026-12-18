import Foundation

// What follows a project when its folder moves, and what goes when one is left out. Both run on a
// made-up root, with the stand-in for codegraph. Moving the folder itself is in MoveChecks.

private func decisions(in folder: URL) throws -> RuleSet {
    RuleSet(entries: try CurationLog(url: folder.appendingPathComponent("curation.jsonl")).entries)
}

func movedProjectChecks() throws {
    let base = try checkFolder("moved-project")
    defer { try? FileManager.default.removeItem(at: base) }
    let bench = try AnswerBench(base), made = bench.made
    let root = made.root.path, out = made.out
    bench.standIn.code[made.at("work/shop")]?.items.append(("function", "legacyTotal", "src/cart/cart.ts", 30))
    let round = RefreshRound(source: made.source, program: bench.standIn.program, cacheDirectory: bench.cache, locks: bench.locks)
    func arrangement() -> Arrangement { BackupJob.arrangement(outDirectory: out) }
    func projects() -> [String] { (try? bench.combined().projectStatuses().map(\.project)) ?? [] }
    func leftOut() -> LeftOut { (try? LeftOut.now(for: made.source)) ?? LeftOut(lines: []) }

    // MARK: What was decided

    _ = try LeftOut.change(in: made.source, adding: [.init(project: "work/shop", pattern: "/vendor/"), .init(project: "*", pattern: "*.snap")])
    try round.run()
    var log = try CurationLog(url: out.appendingPathComponent("curation.jsonl"))
    let hidden = "work/shop|src/cart/cart.ts|function|legacyTotal", add = "work/shop|src/cart/cart.ts|method|add", submit = "work/shop|src/pay/checkout.ts|function|submitOrder"
    let decided = Date(timeIntervalSince1970: 1_700_000_000)
    try log.append(log.entries(for: [
        .hideNode(id: hidden, label: "legacyTotal"),
        .hidePath(glob: "work/shop/src/pay/**", note: "pay"),
        .rejectLink(source: submit, target: add, relation: "calls", note: "submitOrder to add"),
        .keep(findingID: "generated:work/shop/src/", note: "Generated"),
        .hidePath(glob: "work/shopping/**", note: "another project"),
        .hidePath(glob: "**/dist/**", note: "everywhere"),
        .hideNode(id: "work/till|src/drawer.ts|function|sumCart", label: "sumCart"),
    ], at: decided))
    try log.append(log.entries(for: [.hidePath(glob: "work/shop/old/**", note: "taken back")], at: decided))
    try log.append(log.revocations(of: ["r8"], at: decided))

    // MARK: What the sheet says

    let request = MoveRequest(item: "work/shop", newParent: "home")
    let sheet = FolderMoves.check(request, root: root, outDirectory: out, arrangement: arrangement(), rules: GitRules(global: nil, rules: []), accounts: nil, busy: nil)
    check(sheet.updates.contains("4 cleanup decisions about it."), "the sheet counts the decisions that follow, and not ones that were taken back or are about something else")
    check(sheet.updates.contains("1 path you left out of it."), "and what's left out of it")
    check(!(sheet.updates + sheet.yours).contains { $0.lowercased().contains("graphify") || $0.contains("rebuild") }, "nothing is said about graphify or a rebuild")

    // MARK: Moving it

    bench.standIn.code[made.at("home/shop")] = bench.standIn.code[made.at("work/shop")]
    // Two decisions from before 0.12 wait for a project, one of them for this one.
    func report(_ name: String, _ path: String) -> DataMove.Report {
        var report = DataMove.Report()
        report.waiting = [.init(entry: "r90", project: name, decision: "Hide \"a\" in \(name)/src/a.ts"), .init(entry: "r91", project: "work/shopping", decision: "Hide \"b\" in work/shopping/b.ts")]
        report.waitingItems = ["a": OldItem(path: "\(path)/src/a.ts", label: "a()"), "b": OldItem(path: "work/shopping/b.ts", label: "b()"), "top": OldItem(path: "\(root)/\(path)/c.ts", label: "c()")]
        return report
    }
    try JSONEncoder().encode(report("work/shop", "work/shop")).write(to: out.appendingPathComponent(DataMove.reportName))
    let move = try FolderMoves.perform(request, root: root, outDirectory: out, arrangement: arrangement())
    expectEqual(DataMove.savedReport(in: out), report("home/shop", "home/shop"), "a decision that waits for a project follows it too")
    let after = try decisions(in: out)
    func has(_ test: (CurationEntry) -> Bool) -> Bool { after.active.contains(where: test) }
    check(has { $0.node == "home/shop|src/cart/cart.ts|function|legacyTotal" && $0.note == "legacyTotal" }, "decisions follow a project that moves")
    check(has { $0.glob == "home/shop/src/pay/**" }, "a hidden path too")
    check(has { $0.source == "home/shop|src/pay/checkout.ts|function|submitOrder" && $0.target == "home/shop|src/cart/cart.ts|method|add" && $0.relation == "calls" }, "both ends of a rejected link")
    check(has { $0.finding == "generated:home/shop/src/" }, "and what you kept")
    check(has { $0.glob == "work/shopping/**" } && has { $0.glob == "**/dist/**" } && has { $0.node == "work/till|src/drawer.ts|function|sumCart" }, "other projects' decisions stay as they are")
    expectEqual(after.active.count, 7, "nothing is there twice, and what was taken back stays so")
    expectEqual(Set(after.active.map(\.at)).count, 1, "each keeps its date")
    expectEqual(leftOut().patterns(for: "home/shop"), ["/vendor/", "*.snap"], "so does what was left out of it")
    check(!leftOut().lines.contains { $0.project == "work/shop" }, "and nothing is left out under its old name")
    check(move.fixups?.summary.contains("4 cleanup decisions") == true && move.fixups?.summary.contains("1 left-out path") == true, "the result says what followed")

    try round.run()
    check(!projects().contains("work/shop"), "its old place leaves the combined index")
    check(projects().contains("home/shop"), "and its new one is there")
    try expectEqual(bench.combined().searchItems("legacyTotal", in: ["home/shop"]).count, 0, "what you hid is still hidden there")
    expectEqual(ProjectPlaces(source: made.source, leftOut: leftOut()).graph(of: "home/shop"), "Work", "it stays in the separate graph it was in, with no file to cut again")

    try FolderMoves.undoLast(root: root, log: out, arrangement: arrangement())
    let undone = try decisions(in: out)
    check(undone.active.contains { $0.node == hidden } && undone.active.contains { $0.glob == "work/shop/src/pay/**" }, "undo brings the decisions back with the folder")
    expectEqual(undone.active.count, 7, "once each")
    expectEqual(leftOut().patterns(for: "work/shop"), ["/vendor/", "*.snap"], "and what's left out of it")
    check(!leftOut().lines.contains { $0.project == "home/shop" }, "with nothing under the name it had")

    // Review focus: a file that can't be read is never written over, and the folder stays.
    let list = out.appendingPathComponent(LeftOut.fileName), good = try Data(contentsOf: list)
    try Data("{".utf8).write(to: list)
    check(problem { try FolderMoves.perform(request, root: root, outDirectory: out, arrangement: arrangement()) }?.contains(LeftOut.fileName) == true, "with a left-out list that can't be read, nothing moves")
    check(FileManager.default.fileExists(atPath: made.at("work/shop")) && !FileManager.default.fileExists(atPath: made.at("home/shop")), "and the folder is where it was")
    try good.write(to: list)

    // MARK: Left out, or not, by where it is

    func put(_ item: String, into folder: String) throws { try FolderMoves.perform(MoveRequest(item: item, newParent: folder), root: root, outDirectory: out, arrangement: arrangement()) }
    func undo() throws { try FolderMoves.undoLast(root: root, log: out, arrangement: arrangement()) }
    try made.repo("attic/lamp")
    var map = FolderFile.load(from: out) ?? FolderMap()
    map.folders.append(FolderLabel(path: "attic", purpose: .archive, holdsProjects: true, isIncluded: false))
    try FolderFile.save(map, to: out)
    _ = try LeftOut.change(in: made.source, adding: [LeftOut.whole("attic")])
    let before = leftOut()
    try put("attic/lamp", into: "home")
    check(ProjectPlaces(source: made.source, leftOut: leftOut()).projects().contains("home/lamp"), "a project that was only out because its whole folder is comes in when it leaves")
    try undo()
    check(!ProjectPlaces(source: made.source, leftOut: leftOut()).projects().contains("attic/lamp"), "and goes out again when it's back")
    expectEqual(leftOut(), before, "and undo leaves the list as it was")

    _ = try LeftOut.change(in: made.source, adding: [LeftOut.whole("home/shop")])
    try put("work/shop", into: "home")
    check(!leftOut().isLeftOut("home/shop"), "a project that's in isn't left out by a line about one that was there before")
    try undo()

    try made.repo("gadget")
    let graphs = GraphPlans.load(from: out)
    try FolderMoves.perform(.rename("gadget", to: "gizmo"), root: root, outDirectory: out, arrangement: arrangement())
    expectEqual(GraphPlans.load(from: out), graphs, "renaming a new folder doesn't put it in a graph you didn't choose")

    // MARK: The names

    expectEqual(FolderMoves.renamed("Solo|main.swift|function|run", from: "Solo", to: "home/Solo"), "home/Solo|main.swift|function|run", "a project at the top level can move into a folder of projects")
    expectEqual(FolderMoves.renamed("work/shopping|a.ts|function|run", from: "work/shop", to: "home/shop"), nil, "a name that only starts the same is another project's")
}

/// Leaving projects out, from Arrange, Tidy Up and Build, and putting them back.
func leavingProjectsOutChecks() throws {
    let base = try checkFolder("leaving-out")
    defer { try? FileManager.default.removeItem(at: base) }
    let bench = try AnswerBench(base), made = bench.made
    let round = RefreshRound(source: made.source, program: bench.standIn.program, cacheDirectory: bench.cache, locks: bench.locks)
    func arrangement() -> Arrangement { BackupJob.arrangement(outDirectory: made.out) }
    func projects() -> [String] { (try? bench.combined().projectStatuses().map(\.project)) ?? [] }
    func hasIndex(_ project: String) -> Bool { FileManager.default.fileExists(atPath: made.at(project) + "/.graphitree") }
    /// Changes something in Arrange, from how it opened, and saves it.
    func arrange(_ change: (inout Arrangement) -> Void = { _ in }) throws {
        let opened = arrangement()
        var draft = opened
        change(&draft)
        try draft.save(from: opened, in: made.source)
    }
    func leftOut() -> LeftOut { (try? LeftOut.now(for: made.source)) ?? LeftOut(lines: []) }
    func lines() -> Set<String> { Set(leftOut().lines.filter(\.pattern.isEmpty).map(\.project)) }
    let till = LeftOut.Line(project: "work/till", pattern: "")

    try round.run()
    check(hasIndex("work/till"), "a project that's indexed has an index in its folder")

    // MARK: By a line of the list

    _ = try LeftOut.change(in: made.source, adding: [till])
    expectEqual(arrangement().placement(of: "work/till"), .leftOut(reason: "Left out", from: "work"), "what's left out on the map, in Build or in Tidy Up is in Arrange's tray")
    try round.run()
    check(!hasIndex("work/till"), "leaving a project out removes its index")
    check(FileManager.default.fileExists(atPath: made.at("work/till/src")), "and nothing else of it")
    check(!projects().contains("work/till"), "from the combined one too")
    check(hasIndex("work/shop"), "the others keep theirs")
    _ = try LeftOut.change(in: made.source, removing: [till])
    expectEqual(arrangement().placement(of: "work/till"), .area("work"), "putting it back brings it to its area")

    // MARK: In Arrange

    try arrange { _ = $0.put(["work/till"], in: .leftOut) }
    check(lines().contains("work/till"), "leaving a project out in Arrange puts it on the list")
    _ = try LeftOut.change(in: made.source, removing: [till])
    expectEqual(arrangement().placement(of: "work/till"), .area("work"), "Put Back in Build undoes it, though Arrange had saved it as well")
    check(ProjectPlaces(source: made.source, leftOut: leftOut()).projects().contains("work/till"), "so it's indexed again")

    // One that had a place of its own.
    try arrange { _ = $0.put(["work/till"], in: .area("home")) }
    _ = try LeftOut.change(in: made.source, adding: [till])
    check(arrangement().placement(of: "work/till").isLeftOut, "a project you had put in another area shows as left out too")
    try arrange()
    check(lines().contains("work/till"), "and saving something else in Arrange doesn't bring it back")
    _ = try LeftOut.change(in: made.source, removing: [till])

    // MARK: A main folder

    try made.repo("solo")
    try arrange()
    _ = try LeftOut.change(in: made.source, adding: [.init(project: "solo", pattern: "")])
    check(arrangement().placement(of: "solo").isLeftOut, "a project at the top level shows as left out")
    try arrange()
    check(lines().contains("solo"), "and stays on the list when Arrange is saved")
    try arrange { check($0.put(["solo"], in: .area("home")) == nil, "it can be dragged back") }
    check(!lines().contains("solo"), "which takes it off the list")
    expectEqual(arrangement().placement(of: "solo"), .area("home"), "and it stays where it was dropped")

    // All of one, which its label keeps too.
    try arrange { $0.labels[$0.labels.firstIndex { $0.path == "work" }!].isIncluded = false }
    check(lines().contains("work") && arrangement().placement(of: "work/shop").isLeftOut, "leaving out a folder of projects leaves them all out")
    expectEqual(ProjectPlaces.projects(root: made.root.path, map: FolderFile.load(from: made.out), leftOut: LeftOut(lines: [])), ["home/notes", "home/old", "solo"], "its label alone is enough for the starters")
    _ = try LeftOut.change(in: made.source, removing: [LeftOut.whole("work")])
    expectEqual(arrangement().placement(of: "work/shop"), .area("work"), "and Put Back in Build brings them all back")

    // What was left out somewhere else after Arrange opened.
    let opened = arrangement()
    _ = try LeftOut.change(in: made.source, adding: [till])
    var renamed = opened
    renamed.renameArea("home", to: "Mine")
    try renamed.save(from: opened, in: made.source)
    check(lines().contains("work/till"), "saving a new name doesn't bring back what was left out while Arrange was open")
    _ = try LeftOut.change(in: made.source, removing: [till])

    let list = made.out.appendingPathComponent(LeftOut.fileName), good = try Data(contentsOf: list), folders = try Data(contentsOf: made.out.appendingPathComponent(FolderFile.fileName))
    try Data("{".utf8).write(to: list)
    renamed.renameArea("home", to: "Another name")
    check(problem { try renamed.save(from: opened, in: made.source) }?.contains(LeftOut.fileName) == true, "with a list that can't be read, Arrange saves nothing")
    expectEqual(try Data(contentsOf: made.out.appendingPathComponent(FolderFile.fileName)), folders, "not even the part it could")
    try good.write(to: list)

    // Areas are called after their first folder, so a new one can change an area's name.
    try made.repo("apps/desk")
    var map = FolderFile.load(from: made.out) ?? FolderMap()
    map.folders.append(FolderLabel(path: "apps", purpose: .work, holdsProjects: true))
    try FolderFile.save(map, to: made.out)
    try saveOldGraphs(GraphPlans.load(from: made.out) ?? [], to: made.out)
    try arrange { $0.renameArea("home", to: "My own") }
    expectEqual(GraphPlans.load(from: made.out)?.map(\.areaIDs), [["apps", "work"], ["home"]], "a graph keeps an area whose name changed, with every folder in it")
    expectEqual(arrangement().graph(ofProject: "work/shop")?.name, "Work", "and what's in it")

    // MARK: Worktrees

    try made.worktree("work/shop-fix", of: "work/shop")
    let withWorktree = arrangement()
    check(withWorktree.placement(of: "work/shop-fix").isLeftOut, "a worktree is left out by itself")
    let bothLeftOut = ProjectPlaces(source: made.source, leftOut: LeftOut(lines: [LeftOut.whole("work/till"), LeftOut.whole("work/shop-fix")])).leftOutProjects()
    check(bothLeftOut.contains("work/till") && !bothLeftOut.contains("work/shop-fix"), "and keeps its index, which answers inside it, while its repo's own project isn't left out")
    check(!withWorktree.leftOutChanges.add.contains { $0.project == "work/shop-fix" }, "so it isn't on the list, where Put Back would do nothing")

    // MARK: The starters and skills that go by the labels

    expectEqual(ProjectPlaces.projects(root: made.root.path, map: FolderFile.load(from: made.out), leftOut: LeftOut(lines: [till])), ["apps/desk", "home/notes", "home/old", "work/shop", "work/shop-fix", "solo"].sorted(), "what's left out of the index isn't offered a starter either")
}

/// Saving Arrange changes what was arranged, and nothing else.
func savingGraphsChecks() {
    func graph(_ id: String, _ areas: [String], home: Bool = false) -> GraphPlan { GraphPlan(id: id, name: id, areaIDs: areas, isHome: home) }
    let saved = [graph("w", ["work"], home: true), graph("h", ["home"]), graph("away", ["disk"])]
    // `club` is new, so it's shown in the first graph. `disk` isn't on this Mac now.
    let shown = [graph("w", ["work", "club"], home: true), graph("h", ["home"])]
    func saving(_ draft: [GraphPlan], joined: Bool = false) -> [String: [String]] { Dictionary(uniqueKeysWithValues: GraphPlans.saving(draft, shown: shown, saved: saved, joined: joined).map { ($0.id, $0.areaIDs) }) }

    expectEqual(saving(shown), ["w": ["work"], "h": ["home"], "away": ["disk"]], "saving with nothing changed leaves the graphs as they were")
    expectEqual(saving([graph("w", ["work"], home: true), graph("h", ["home", "club"])]), ["w": ["work"], "h": ["home", "club"], "away": ["disk"]], "a new folder that's dragged to a graph is in it")
    expectEqual(saving([graph("w", ["work", "club", "area-1"], home: true), graph("h", ["home"])])["w"], ["work", "area-1"], "an area made in Arrange is where it was made")
    expectEqual(saving([graph("w", ["work", "club", "home"], home: true)], joined: true), ["w": ["work", "club", "home", "disk"]], "putting it all in one graph puts everything there")
    expectEqual(GraphPlans.saving(shown, shown: shown, saved: nil), shown, "the first save is what's shown")
    let homeAway = [graph("w", ["work"]), graph("h", ["home"]), graph("away", ["disk"], home: true)]
    expectEqual(GraphPlans.saving(shown, shown: shown, saved: homeAway).filter(\.isHome).map(\.id), ["away"], "the home graph stays that while its folder is away")
    expectEqual(GraphPlans.saving([graph("w", ["work"]), graph("h", ["home"], home: true)], shown: shown, saved: homeAway).filter(\.isHome).map(\.id), ["h"], "until you make another one that")
    let one = [graph("all", ["work", "home"], home: true)]
    expectEqual(GraphPlans.saving(shown, shown: one, saved: one), shown, "splitting one graph puts every folder in one of them")
    expectEqual(saving([graph("w", ["club"], home: true), graph("h", ["home", "work"])])["w"], ["club"], "a new folder that's alone in its graph is that graph")
    let misplaced = GraphPlans.saving([graph("w", ["home"], home: true), graph("h", ["work"])], shown: [graph("w", ["work", "home"], home: true), graph("h", [])], saved: saved)
    expectEqual(misplaced.first { $0.id == "h" }?.areaIDs, ["work", "home"], "but one that's saved in another is still that one's")
}
