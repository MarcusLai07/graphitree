import Foundation

// Checks that a project stays its graph's when it's left out, when its main folder is away, and when
// it's put back, so that what you decided about it never goes in another graph's backup. Called from
// main.swift.

extension MadeUpRoot {
    /// The arrangement with a scan that doesn't ask git about each repo, which takes most of the time.
    /// `notMine` are repos of someone else's.
    func arrangement(notMine: Set<String> = []) -> Arrangement {
        func inside(_ path: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: at(path))) ?? []).filter { !$0.hasPrefix(".") }.sorted() }
        func repo(_ path: String) -> RepoInfo {
            // A worktree has a file there that names its repo's folder.
            let own = (try? String(contentsOfFile: at(path + "/.git"), encoding: .utf8))?.components(separatedBy: "/.git/").first
            let worktreeOf = own.map { FolderMoves.relative($0.replacingOccurrences(of: "gitdir: ", with: ""), root: root.path) }
            return RepoInfo(path: path, remote: nil, lastActive: nil, hasOwnCommits: notMine.contains(path) ? false : nil, worktreeOf: worktreeOf)
        }
        let folders = inside(root.path).filter { !FolderScan.isSkipped($0, in: root.path) }.map { name in
            let isRepo = FileManager.default.fileExists(atPath: at(name + "/.git"))
            return FolderInfo(path: name, repo: isRepo ? repo(name) : nil, children: isRepo ? [] : inside(name).map { repo(name + "/" + $0) }, lastActive: nil)
        }
        return BackupJob.arrangement(outDirectory: out, scan: FolderScanResult(folders: folders.filter(\.looksLikeGroup) + folders.filter { !$0.looksLikeGroup }))
    }
}

/// Two graphs, and a client's project that's among your own but belongs to Work.
private struct PlacedBench {
    let made: MadeUpRoot
    let acme = LeftOut.whole("home/acme")

    init(_ root: URL, graphs: [GraphPlan]? = nil, placement: [String: Placement] = ["home/acme": .area("work")], areas: [ArrangedArea] = []) throws {
        made = try MadeUpRoot(root)
        try DataFolder.mark(made.out)
        for project in ["home/acme", "home/garden"] { try made.repo(project) }
        var map = FolderFile.load(from: made.out) ?? FolderMap()
        (map.placement, map.arrangedAreas) = (placement, areas)
        try FolderFile.save(map, to: made.out)
        if let graphs { try GraphPlans.save(graphs, to: made.out) }
        var log = try CurationLog(url: made.out.appendingPathComponent("curation.jsonl"))
        try log.append(log.entries(for: [
            .hideNode(id: "home/acme|src/a.ts|function|a", label: "a"), .hidePath(glob: "home/acme/src/old/**", note: ""),
            .hideNode(id: "work/shop|src/b.ts|function|b", label: "b"), .hideNode(id: "home/garden|src/c.ts|function|c", label: "c"),
        ], at: anOldDate))
    }

    var arrangement: Arrangement { made.arrangement() }
    var place: Placement? { place("home/acme") }
    func place(_ project: String) -> Placement? { FolderFile.load(from: made.out)?.placement[project] }
    var plans: [GraphPlan] { GraphPlans.load(from: made.out) ?? [] }

    /// Changes something in Arrange, from how it opened, and saves it.
    func arrange(_ change: (inout Arrangement) -> Void = { $0.setNote("Mine.", forFolder: "home") }) throws {
        let opened = arrangement
        var draft = opened
        change(&draft)
        try draft.save(from: opened, in: made.source)
    }

    func leaveOut() throws { _ = try LeftOut.change(in: made.source, adding: [acme]) }
    func putBack() throws { _ = try LeftOut.change(in: made.source, removing: [acme]) }

    func backup(_ graph: String) throws -> BackupBundle { try BackupContents.build(graphID: graph, arrangement: arrangement, outDirectory: made.out) }

    /// Whether what's decided about the client's project is in Work's backup and nothing of it is in Home's.
    func isWorks(_ why: String, work: String = "w", home: String = "h") throws {
        let homes = text(try backup(home)), works = try backup(work)
        check(!homes.contains("acme") && !homes.contains("work/"), "\(why): nothing of it is in the other account's backup")
        check(text(works).contains("home/acme|src/a.ts|function|a") && text(works).contains("home/acme/src/old/**"), "\(why): it's in its own")
        check(homes.contains("home/garden|src/c.ts|function|c") && !text(works).contains("garden"), "\(why): and the others' is in theirs")
        expectEqual(works.untold, [], "\(why): so there's nothing that's in no backup")
    }

    func label(_ path: String, _ purpose: FolderPurpose, holdsProjects: Bool = true, isIncluded: Bool = true) throws {
        var map = FolderFile.load(from: made.out) ?? FolderMap()
        map.folders.removeAll { $0.path == path }
        map.folders.append(FolderLabel(path: path, purpose: purpose, note: "About \(path).", holdsProjects: holdsProjects, isIncluded: isIncluded))
        try FolderFile.save(map, to: made.out)
    }

    /// Where each main folder and area is, by graph.
    var areas: [String: Set<String>] { Dictionary(uniqueKeysWithValues: plans.map { ($0.id, Set($0.areaIDs)) }) }

    func withoutWork(_ work: () throws -> Void) throws { try without("work", work) }

    /// Takes a folder away while something happens, as a disk that isn't attached does.
    func without(_ path: String, _ work: () throws -> Void) throws {
        let folder = URL(fileURLWithPath: made.at(path)), elsewhere = made.root.deletingLastPathComponent().appendingPathComponent(made.root.lastPathComponent + "-elsewhere")
        try FileManager.default.moveItem(at: folder, to: elsewhere)
        try work()
        try FileManager.default.moveItem(at: elsewhere, to: folder)
    }
}

/// Writes `graphs.json` as 0.11 did, with only the first folder of each area.
func saveOldGraphs(_ graphs: [GraphPlan], to folder: URL) throws {
    try GraphPlans.save(graphs, to: folder)
    let url = folder.appendingPathComponent(GraphPlans.fileName)
    try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\"version\" : 2", with: "\"version\" : 1").write(to: url, atomically: true, encoding: .utf8)
}

func keptPlacesChecks() throws {
    let base = try checkFolder("kept-places")
    defer { try? FileManager.default.removeItem(at: base) }
    var count = 0
    func bench(graphs: [GraphPlan]? = nil, placement: [String: Placement] = ["home/acme": .area("work")], areas: [ArrangedArea] = []) throws -> PlacedBench {
        count += 1
        return try PlacedBench(base.appendingPathComponent("repos-\(count)", isDirectory: true), graphs: graphs, placement: placement, areas: areas)
    }
    func two(_ work: [String], _ home: [String]) -> [GraphPlan] { [GraphPlan(id: "h", name: "Home", areaIDs: home, isHome: true), GraphPlan(id: "w", name: "Work", areaIDs: work)] }

    // MARK: Left out, and put back

    var one = try bench()
    try one.isWorks("a project you put in the other graph")
    try one.arrange { _ = $0.put(["home/acme"], in: .leftOut) }
    check(one.arrangement.placement(of: "home/acme").isLeftOut, "it's left out in Arrange")
    try one.isWorks("left out in Arrange")
    try one.arrange { _ = $0.put(["home/acme"], in: .leftOut) }
    try one.isWorks("dropped in the tray again")
    let list = text(try one.backup("w"), "left-out.json")
    check(list.contains("home/acme"), "the list of what's left out says so in that backup")
    try one.putBack()
    expectEqual(one.arrangement.graph(ofProject: "home/acme")?.id, "w", "Put Back in Build brings it back where it was")
    try one.isWorks("put back")
    let named = try one.backup("w").projects
    check(named.contains("home/acme"), "and that backup names it again")

    one = try bench()
    try one.leaveOut()
    try one.isWorks("left out in Tidy Up")
    try one.arrange()
    try one.isWorks("left out in Tidy Up, with Arrange saved after that")
    try one.arrange()
    try one.isWorks("and saved again")
    try one.putBack()
    expectEqual(one.arrangement.graph(ofProject: "home/acme")?.id, "w", "that one goes back where it was too")

    // One that's where its folder puts it has nothing to go back to but that.
    one = try bench()
    try one.arrange { _ = $0.put(["home/garden"], in: .leftOut) }
    let own = text(try one.backup("h"))
    check(own.contains("home/garden|src/c.ts|function|c"), "a project of your own that's left out stays in your own backup")
    _ = try LeftOut.change(in: one.made.source, removing: [LeftOut.whole("home/garden")])
    check(FolderFile.load(from: one.made.out)?.placement["home/garden"] == nil, "and putting it back saves nothing, as before")

    // Dragged out of the tray, it goes where it's dropped.
    try one.arrange { _ = $0.put(["home/acme"], in: .leftOut) }
    try one.arrange { _ = $0.put(["home/acme"], in: .area("home")) }
    check(one.place == nil && one.arrangement.graph(ofProject: "home/acme")?.id == "h", "dragging it into your own graph makes it that one's")

    // MARK: The only project of its graph

    let client = ArrangedArea(id: "area-1", name: "Client", purpose: .client)
    one = try bench(graphs: two(["area-1"], ["home", "work"]), placement: ["home/acme": .area("area-1")], areas: [client])
    try one.arrange { _ = $0.put(["home/acme"], in: .leftOut) }
    expectEqual(one.plans.map(\.id), ["h", "w"], "leaving out a graph's only project keeps the graph")
    func isClients(_ why: String) throws {
        let homes = text(try one.backup("h")), works = text(try one.backup("w"))
        check(!homes.contains("acme") && works.contains("home/acme|src/a.ts|function|a"), "\(why): it's in its own graph's backup and not in the other")
    }
    try isClients("the only one, left out")
    try one.putBack()
    try isClients("the only one, put back")
    expectEqual(one.arrangement.placement(of: "home/acme"), .area("area-1"), "in the area it was in")
    try one.arrange { $0.moveArea("area-1", to: .leftOut) }
    try isClients("its whole area left out")
    try one.putBack()
    expectEqual(one.arrangement.graph(ofProject: "home/acme")?.id, "w", "which can be put back too")
    try one.arrange { $0.moveArea("area-1", to: .leftOut) }
    try one.arrange { $0.removeArea("area-1") }
    expectEqual(one.plans.map(\.id), ["h", "w"], "an area isn't removed while something that's left out is from it")
    try isClients("its whole area left out, and Remove Area tried")
    try one.arrange { _ = $0.put(["home/acme"], in: .area("home")) }
    try one.arrange { $0.removeArea("area-1") }
    expectEqual(one.arrangement.arrangedAreas, [], "it is once nothing is")

    one = try bench()
    try one.arrange { $0.moveArea("work", to: .leftOut) }
    expectEqual(one.plans.map(\.id), ["w", "h"], "nor does a graph go when a whole main folder of it is left out")
    try one.isWorks("a whole area left out")

    one = try bench()
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("work")])
    try one.arrange()
    expectEqual(one.plans.map(\.id), ["w", "h"], "or when a main folder is switched off in Build and Arrange is saved after that")
    let offHome = text(try one.backup("h"))
    check(!offHome.contains("acme") && !offHome.contains("work/"), "with nothing of it in the other account's backup")

    // MARK: While a main folder is away

    one = try bench()
    let before = one.plans
    try one.withoutWork {
        try one.arrange()
        let homes = text(try one.backup("h"))
        check(!homes.contains("acme") && !homes.contains("work"), "with the main folder away, saving Arrange gives nothing of it to the other graph")
    }
    expectEqual(one.plans, before, "and changes nothing about the graphs")
    expectEqual(one.place, .area("work"), "nor where the project goes")
    try one.isWorks("with the main folder back")

    one = try bench()
    try one.leaveOut()
    try one.withoutWork { try one.arrange() }
    try one.isWorks("left out, and Arrange saved with the main folder away")
    try one.putBack()
    try one.isWorks("and put back")

    one = try bench()
    try one.withoutWork {
        let request = MoveRequest.rename("home/garden", to: "yard")
        _ = try FolderMoves.perform(request, root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
        let itself = MoveRequest.rename("home/acme", to: "acme-site")
        _ = try FolderMoves.perform(itself, root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    }
    expectEqual(FolderFile.load(from: one.made.out)?.placement, ["home/acme-site": .area("work")], "moving folders while it's away keeps the places too")
    expectEqual(one.plans.map(\.areaIDs), [["work"], ["home"]], "and the graphs")

    // Two graphs are joined only when you joined them.
    func graph(_ id: String, _ name: String, _ areas: [String], home: Bool = false) -> GraphPlan { GraphPlan(id: id, name: name, areaIDs: areas, isHome: home) }
    let saved = [graph("w", "Work", ["work"]), graph("h", "Home", ["home"], home: true)]
    let alone = [graph("h", GraphPlans.defaultName, ["home"], home: true)]
    expectEqual(GraphPlans.saving(alone, shown: alone, saved: saved), saved, "a graph that isn't shown, because its folder is away, isn't joined with the one that is")
    expectEqual(GraphPlans.saving([graph("h", GraphPlans.defaultName, ["home", "work"], home: true)], shown: saved, saved: saved).count, 1, "one you did join is")

    let withArea = [graph("w", "Work", ["work", "area-1"]), graph("h", "Home", ["home"], home: true)], withoutWork = [graph("w", "Work", ["area-1"]), graph("h", "Home", ["home"], home: true)]
    expectEqual(GraphPlans.saving(alone, shown: withoutWork, saved: withArea, gone: ["area-1"]).map(\.areaIDs), [["work"], ["home"]], "nor is one whose only area that's shown is removed")

    // MARK: Other changes in Arrange

    one = try bench()
    try one.arrange { _ = $0.put(["home/acme"], in: .leftOut) }
    let moved = try FolderMoves.perform(MoveRequest.rename("home/acme", to: "acme-site"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    expectEqual(moved.fixups?.problems, [], "a left-out project can be renamed")
    let renamed = text(try one.backup("h")), works = text(try one.backup("w"))
    check(!renamed.contains("acme") && works.contains("home/acme-site|src/a.ts|function|a"), "and is still its graph's")

    // Its old name stays in the log, in decisions that were replaced.
    one = try bench()
    _ = try FolderMoves.perform(MoveRequest.rename("home/acme", to: "acme-site"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    let homesAfter = text(try one.backup("h")), worksAfter = text(try one.backup("w"))
    check(!homesAfter.contains("acme") && worksAfter.contains("home/acme-site|src/a.ts|function|a"), "renaming a project leaves nothing of its old name in the other account's backup")

    // A main folder that's a project itself.
    one = try bench()
    try one.made.repo("tool")
    var tools = FolderFile.load(from: one.made.out) ?? FolderMap()
    tools.folders.append(FolderLabel(path: "tool", purpose: .work, holdsProjects: false))
    try FolderFile.save(tools, to: one.made.out)
    try saveOldGraphs(two(["work"], ["home"]), to: one.made.out)
    try one.arrange { _ = $0.put(["tool"], in: .leftOut) }
    _ = try FolderMoves.perform(MoveRequest.rename("tool", to: "kit"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    let homesKit = text(try one.backup("h")), worksKit = text(try one.backup("w"))
    check(!homesKit.contains("kit") && worksKit.contains(#""kit""#), "a main folder that's a project can be renamed as well, and is still its graph's")
    try one.isWorks("with that one renamed")
    _ = try FolderMoves.perform(MoveRequest(item: "kit", newParent: "home"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    _ = try LeftOut.change(in: one.made.source, removing: [LeftOut.whole("home/kit")])
    expectEqual(one.arrangement.graph(ofProject: "home/kit")?.id, "w", "also once it's in a folder of the other graph and put back")

    one = try bench()
    try one.made.repo("shelf/lamp")
    var shelf = FolderFile.load(from: one.made.out) ?? FolderMap()
    shelf.folders.append(FolderLabel(path: "shelf", purpose: .personal, holdsProjects: true, isIncluded: false))
    try FolderFile.save(shelf, to: one.made.out)
    try one.arrange { _ = $0.put(["home/acme"], in: .leftOut) }
    let onShelf = one.arrangement.carried(from: "home/acme", to: "shelf/acme", restoring: nil).arrangement.placement["shelf/acme"]
    expectEqual(onShelf, .leftOut(reason: "Left out", from: "work"), "one that's moved into a folder that's switched off still says whose it is")

    let other = ArrangedArea(id: "area-2", name: "Shops", purpose: .work)
    one = try bench(graphs: two(["area-1", "area-2"], ["home", "work"]), placement: ["home/acme": .area("area-1")], areas: [client, other])
    try one.arrange { _ = $0.put(["home/acme"], in: .leftOut) }
    try one.arrange { $0.moveArea("area-1", to: .area("area-2")) }
    try isClients("its area joined with another one")
    try one.putBack()
    expectEqual(one.arrangement.placement(of: "home/acme"), .area("area-2"), "and Put Back knows that one")
    one = try bench(graphs: two(["area-1", "area-2"], ["home", "work"]), placement: ["home/acme": .area("area-1")], areas: [client, other])
    try one.without("home") { try one.arrange { $0.moveArea("area-1", to: .area("area-2")) } }
    expectEqual(one.place, .area("area-2"), "also for a project whose folder is away")

    one = try bench(graphs: [GraphPlan(id: "h", name: GraphPlans.defaultName, areaIDs: ["home", "work"], isHome: true)], placement: [:])
    try one.arrange { _ = $0.put(["work/shop", "work/till"], in: .leftOut) }
    try one.arrange { $0.split() }
    let homes = text(try one.backup("h"))
    check(!homes.contains("work/") && homes.contains("garden"), "giving each area a graph of its own takes along what's left out of it")

    one = try bench(graphs: [GraphPlan(id: "h", name: GraphPlans.defaultName, areaIDs: ["home", "work"], backup: BackupPlan(destination: .github, login: "me", repo: "kb"), isHome: true)], placement: [:])
    try one.arrange { _ = $0.put(["home/acme"], in: .leftOut) }
    try one.arrange { $0.splitByAccount("h") { $0.hasPrefix("work/") || $0.hasSuffix("acme") ? "client-me" : "me" } }
    let mine = text(try one.backup("h"))
    check(!mine.contains("acme") && !mine.contains("work/") && mine.contains("garden"), "nor does splitting by account leave what's left out with the wrong one")

    one = try bench(graphs: [GraphPlan(id: "h", name: GraphPlans.defaultName, areaIDs: ["home", "work"], backup: BackupPlan(destination: .github, login: "me", repo: "kb"), isHome: true)], placement: [:])
    try one.arrange { _ = $0.put(["work/till"], in: .leftOut) }
    try one.arrange { $0.splitByAccount("h") { $0 == "work/shop" ? "client-me" : "me" } }
    let kept = text(try one.backup("h"), "folders.json")
    check(one.plans.count == 2 && kept.contains("work/till"), "or take along one of yours when the rest of its area goes")

    one = try bench(graphs: [GraphPlan(id: "h", name: GraphPlans.defaultName, areaIDs: ["home", "work"], backup: BackupPlan(destination: .github, login: "me", repo: "kb"), isHome: true)], placement: [:])
    try one.arrange { _ = $0.put(["home/acme"], in: .leftOut) }
    try one.arrange { $0.splitByAccount("h") { $0.hasPrefix("work/") ? "client-me" : $0.hasSuffix("acme") ? "another-me" : "me" } }
    expectEqual(one.place, .leftOut(reason: "Left out"), "and one whose account has no graph is nobody's")

    // Archived, and then moved into a folder: Home has an archive too.
    for parent in ["archive", "work", "home"] {
        one = try bench(graphs: two(["work", "old-client"], ["home", "archive"]))
        try one.made.repo("archive/site")
        try one.label("archive", .archive)
        try one.made.repo("old-client")
        try one.label("old-client", .archive, holdsProjects: false, isIncluded: false)
        var rules = try CurationLog(url: one.made.out.appendingPathComponent("curation.jsonl"))
        try rules.append(rules.entries(for: [.hidePath(glob: "old-client/out/**", note: "")], at: anOldDate))
        _ = try FolderMoves.perform(MoveRequest(item: "old-client", newParent: parent), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
        let homesOld = text(try one.backup("h")), worksOld = text(try one.backup("w"))
        check(!homesOld.contains("old-client") && worksOld.contains("\(parent)/old-client/out/**"), "a project that's archived and then moved into \(parent)/ is still its own graph's")
    }

    // A project with the label of a folder in the other graph, into a folder and back.
    for graphs in [two(["work", "attic"], ["home", "tool"]), two(["work", "attic"], ["home", "tool"]).reversed()] {
        one = try bench(graphs: graphs)
        try one.made.repo("attic/site")
        try one.label("attic", .archive)
        try one.made.repo("tool")
        try one.label("tool", .archive, holdsProjects: false)
        _ = try FolderMoves.perform(MoveRequest(item: "tool", newParent: "work"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
        expectEqual(one.arrangement.graph(ofProject: "work/tool")?.id, "h", "a project with its own label is still in its graph inside a folder")
        check(!one.plans.contains { $0.areaIDs.contains("tool") }, "and a new folder with its old name would be in none")
        try FolderMoves.undoLast(root: one.made.root.path, log: one.made.out, arrangement: one.arrangement)
        expectEqual(one.areas, ["h": ["home", "tool"], "w": ["work", "attic"]], "undoing that puts it back in its graph")
    }

    // Its area is dragged to the other graph in between, or just before without opening Arrange again.
    for isBefore in [false, true] {
        one = try bench(graphs: two(["work"], ["home", "tool"]), placement: [:])
        try one.made.repo("tool")
        try one.label("tool", .other, holdsProjects: false)
        var draft = one.arrangement
        if isBefore {
            draft.moveArea("tool", to: .graph("w"))
            try draft.save(from: one.arrangement, in: one.made.source)
        }
        let move = try FolderMoves.perform(MoveRequest(item: "tool", newParent: "work"), root: one.made.root.path, outDirectory: one.made.out, arrangement: draft)
        if !isBefore { try one.arrange { $0.moveArea(move.fixups?.madeArea ?? "?", to: .graph("w")) } }
        try FolderMoves.undoLast(root: one.made.root.path, log: one.made.out, arrangement: one.arrangement)
        expectEqual(one.areas, ["h": ["home"], "w": ["work", "tool"]], "undoing a move leaves it in the graph you put it in \(isBefore ? "before" : "after") the move")
    }
    one = try bench(graphs: two(["work", "side"], ["home"]), placement: [:])
    try one.made.repo("side/kite")
    try one.label("side", .other)
    try one.label("work", .work, isIncluded: false)
    var stale = one.arrangement
    stale.moveArea("side", to: .graph("h"))
    try stale.save(from: one.arrangement, in: one.made.source)
    _ = try FolderMoves.perform(MoveRequest(item: "work/shop", newParent: "side"), root: one.made.root.path, outDirectory: one.made.out, arrangement: stale)
    expectEqual(FolderFile.load(from: one.made.out)?.placement["side/shop"], .area("work"), "a move goes by the graphs as they're saved, not as Arrange opened")

    // MARK: Undo after a choice of your own

    one = try bench(graphs: two(["work"], ["home"]))
    _ = try FolderMoves.perform(MoveRequest(item: "home/acme", newParent: "work"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    try one.arrange { _ = $0.put(["work/acme"], in: .area("home")) }
    try FolderMoves.undoLast(root: one.made.root.path, log: one.made.out, arrangement: one.arrangement)
    expectEqual(one.arrangement.graph(ofProject: "home/acme")?.id, "h", "but not over what you chose after the move")

    // MARK: A top-level project with an area of its own

    one = try bench(graphs: two(["work", "tool"], ["home"]))
    try one.made.repo("tool")
    try one.label("tool", .other, holdsProjects: false)
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("tool")])
    _ = try FolderMoves.perform(MoveRequest(item: "tool", newParent: "home"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    let homesTool = text(try one.backup("h")), worksTool = try one.backup("w")
    check(!homesTool.contains("home/tool") && text(worksTool, "left-out.json").contains("home/tool"), "left out in Tidy Up and moved into a folder of the other graph, it's still its own graph's")
    try FolderMoves.undoLast(root: one.made.root.path, log: one.made.out, arrangement: one.arrangement)
    expectEqual(FolderFile.load(from: one.made.out)?.placement, ["home/acme": .area("work")], "and undoing that leaves nothing behind")
    one = try bench(graphs: two(["work"], ["home"]))
    try one.made.repo("tool")
    try one.label("tool", .other, holdsProjects: false)
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("tool")])
    _ = try FolderMoves.perform(MoveRequest(item: "tool", newParent: "home"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    expectEqual(FolderFile.load(from: one.made.out)?.placement["home/tool"]?.leftOutFrom, nil, "one that was in no graph isn't said to have been in one")

    one = try bench(graphs: two(["work"], ["home"]))
    try one.made.repo("acme-app")
    try one.label("acme-app", .personal, holdsProjects: false)
    try one.label("home", .personal, holdsProjects: false)
    try one.arrange { _ = $0.put(["acme-app"], in: .area("work")) }
    try one.arrange { _ = $0.put(["work/till"], in: .area($0.area("home")!.id)) }
    let homesTill = text(try one.backup("h"))
    check(homesTill.contains("work/till") && !homesTill.contains("acme-app"), "a place in an area isn't named after the other graph's project")
    one = try bench(graphs: two(["work"], ["home", "acme-app"]))
    try one.made.repo("acme-app")
    try one.label("acme-app", .other, holdsProjects: false)
    try one.arrange { _ = $0.put(["home/garden"], in: .area("acme-app")) }
    try one.arrange { _ = $0.put(["acme-app"], in: .area("work")) }
    let homesGarden = try one.backup("h")
    check(!text(homesGarden).contains("acme-app") && homesGarden.untold.contains("Where home/garden goes"), "nor when there's no other folder to name, which Back Up says")

    // MARK: A worktree

    one = try bench()
    try one.made.worktree("home/acme-fix", of: "home/acme")
    var log = try CurationLog(url: one.made.out.appendingPathComponent("curation.jsonl"))
    try log.append(log.entries(for: [.hidePath(glob: "home/acme-fix/out/**", note: "")], at: anOldDate))
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("home/acme-fix")])
    for (repo, expected, why) in [("home/acme", ["w"], "what's decided about a worktree goes with its repo's"), ("home/acme/api", ["w"], "also when that's a folder in a project"), ("home/unheard-of", [], "and nowhere when nobody knows the repo"), ("/elsewhere/acme", [], "and nowhere when that isn't one of the projects")] {
        var shown = one.arrangement
        shown.projects[shown.projects.firstIndex { $0.path == "home/acme-fix" }!].worktreeOf = repo
        let found = try ["w", "h"].filter { text(try BackupContents.build(graphID: $0, arrangement: shown, outDirectory: one.made.out)).contains("acme-fix") }
        expectEqual(found, expected, why)
    }
    let listed = Arrangement(map: FolderMap(folders: one.arrangement.labels), graphs: one.plans, projects: [ArrangeProject(path: "home/acme"), ArrangeProject(path: "home/acme-fix", worktreeOf: "home/acme")], leftOut: LeftOut(lines: [LeftOut.whole("home/acme-fix")]))
    expectEqual(listed.placement, [:], "one that's on the list isn't said to be its main folder's")
    var tray = listed
    _ = tray.put(["home/acme-fix"], in: .leftOut)
    expectEqual(tray.placement, [:], "nor when it's dropped in the tray")
    _ = tray.put(["home/acme-fix"], in: .area("work"))
    _ = tray.put(["home/acme-fix"], in: .leftOut)
    expectEqual(tray.placement["home/acme-fix"]?.leftOutFrom, "work", "one you put in an area yourself is still that one's")

    // MARK: A name that changes

    // Areas are called after their first folder, so a new one can change an area's name.
    one = try bench()
    try one.made.repo("apps/desk")
    var map = FolderFile.load(from: one.made.out) ?? FolderMap()
    map.folders.append(FolderLabel(path: "apps", purpose: .work, holdsProjects: true))
    try FolderFile.save(map, to: one.made.out)
    try saveOldGraphs(one.plans, to: one.made.out)
    expectEqual(one.arrangement.graph(ofProject: "home/acme")?.id, "w", "a project stays in an area whose name changed")
    try one.arrange()
    try one.isWorks("with a new main folder in its area")

    // MARK: What nobody put in the only graph that's shown

    // Two folders share an area, which a graph was saved to have under the first one's name.
    func sharing() throws -> PlacedBench {
        let one = try bench()
        try saveOldGraphs(two(["apps"], ["home"]), to: one.made.out)
        try one.made.repo("apps/desk")
        try one.label("apps", .work)
        return one
    }
    one = try sharing()
    expectEqual(one.arrangement.graph(ofProject: "work/shop")?.id, "w", "folders that share an area share a graph")
    let shared = text(try one.backup("w")), sharedUntold = try one.backup("h").untold
    check(shared.contains("work/shop|src/b.ts|function|b") && !sharedUntold.contains("The label on work"), "also in its backup, before anything's saved")
    var sorted = FolderFile.load(from: one.made.out) ?? FolderMap()
    sorted.folders.sort { $0.path < $1.path }
    try FolderFile.save(sorted, to: one.made.out)
    try saveOldGraphs(two(["work"], ["home"]), to: one.made.out)
    expectEqual(ProjectPlaces(source: one.made.source, leftOut: LeftOut(lines: [])).graph(of: "apps/desk"), "Work", "for questions too, whichever of them it was saved under")
    try one.without("apps") { try one.arrange() }
    expectEqual(one.areas, ["h": ["home"], "w": ["apps", "work"]], "when the first of them is away, the other stays in their graph")
    try one.isWorks("with the first folder of its area away")
    one = try sharing()
    try one.arrange { arrangement in
        let apps = arrangement.labels.firstIndex { $0.path == "apps" }!
        arrangement.labels[apps].purpose = .archive
        arrangement.labels[apps].isIncluded = false
    }
    try one.arrange()
    expectEqual(one.areas, ["h": ["home"], "w": ["apps", "work"]], "or archived in Tidy Up")
    try one.isWorks("with the first folder of its area archived")
    one = try sharing()
    try one.arrange { $0.setKinds($0.kinds.filter { $0.id != "work" }) }
    expectEqual(one.areas, ["h": ["home"], "w": ["apps", "work"]], "or when their label is removed, which makes them two areas")
    one = try sharing()
    try one.without("apps") { try one.arrange { $0.moveArea("work", to: .graph("h")) } }
    expectEqual(one.areas, ["h": ["apps", "home", "work"]], "moving their area moves all of it")

    one = try bench(graphs: two(["work"], ["home"]))
    try one.withoutWork {
        try one.made.repo("acme-site")
        try one.arrange()
        expectEqual(one.areas, ["h": ["home"], "w": ["work"]], "a new folder isn't put in the only graph that's shown")
        let backup = try one.backup("h")
        check(!text(backup).contains("acme-site"), "so it isn't in that one's backup")
    }

    one = try bench(graphs: two(["work"], ["home"]))
    try one.without("home") {
        try one.made.repo("acme-site")
        try one.arrange()
        expectEqual(one.areas, ["h": ["home"], "w": ["work"]], "nor in one of which nothing else is there")
    }

    // Left out in Tidy Up, so only the list says so.
    one = try sharing()
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("apps")])
    try one.arrange()
    expectEqual(one.areas, ["h": ["home"], "w": ["apps", "work"]], "or when the first of them is left out in Tidy Up")
    // Switched on again by dragging it out of the tray, into an area that has another folder's name.
    one = try bench(graphs: two(["work"], ["home"]))
    try one.made.repo("till-app")
    try one.label("till-app", .work, holdsProjects: false, isIncluded: false)
    try one.arrange { _ = $0.put(["till-app"], in: .area("work")) }
    expectEqual(one.areas, ["h": ["home"], "w": ["work", "till-app"]], "a folder that's dragged out of the tray is in the graph it's dropped in")

    // Two areas that become one, because their label is removed.
    one = try bench(graphs: two(["work"], ["home", "attic", "misc"]))
    for (folder, purpose) in [("attic", FolderPurpose.archive), ("misc", .other)] {
        try one.made.repo(folder + "/site")
        try one.label(folder, purpose)
    }
    try one.arrange { $0.setKinds($0.kinds.filter { $0.id != "archive" }) }
    expectEqual(one.areas, ["h": ["home", "attic", "misc"], "w": ["work"]], "two areas that become one are both still in their graph")

    // An area that's removed while the rest of its graph is away.
    one = try bench(graphs: two(["work", "area-1"], ["home"]), placement: [:], areas: [client])
    try one.withoutWork { try one.arrange { $0.removeArea("area-1") } }
    expectEqual(one.areas, ["h": ["home"], "w": ["work"]], "an area you remove goes, and nothing else")
    one = try bench(graphs: two(["work", "area-1"], ["home"]), placement: [:], areas: [client])
    try one.arrange { $0.removeArea("area-1"); $0.merge() }
    expectEqual(one.areas, ["h": ["home", "work"]], "also with One Graph after that")

    // MARK: Two graphs with the same area name

    func twins(_ first: String, _ second: String) throws -> PlacedBench {
        let one = try bench(graphs: two(["work", second], ["home", first]))
        for folder in [first, second] {
            try one.made.repo(folder + "/site")
            try one.label(folder, .archive)
        }
        return one
    }
    for (first, second) in [("attic", "cellar"), ("cellar", "attic")] {
        let expected = ["h": Set(["home", first]), "w": Set(["work", second])]
        one = try twins(first, second)
        try one.arrange()
        expectEqual(one.areas, expected, "folders with the same area name stay in the graphs they were put in: \(first) first")
        let homes = text(try one.backup("h")), works = text(try one.backup("w"))
        check(!homes.contains(second) && !works.contains(first), "and neither backup names the other's")
        _ = try FolderMoves.perform(MoveRequest.rename("home/garden", to: "yard"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
        expectEqual(one.areas, expected, "also when something's moved")
        try one.without(second) { try one.arrange() }
        expectEqual(one.areas, expected, "or when one of them is away")
        try one.arrange { $0.setKinds($0.kinds.filter { $0.id != "archive" }) }
        expectEqual(one.areas, expected, "or when their label is removed")
        one = try twins(first, second)
        try one.arrange { $0.renameArea($0.area(first)!.id, to: "Old things") }
        expectEqual(one.areas, expected, "or when their area gets another name")
    }

    // Three with one name, of which one is switched off. Whichever graph is first in the file.
    func three(_ graphs: [GraphPlan]) throws -> PlacedBench {
        let one = try bench(graphs: graphs)
        for (folder, isIncluded) in [("archive", true), ("old-client", true), ("old-shop", false)] {
            try one.made.repo(folder + "/site")
            try one.label(folder, .archive, isIncluded: isIncluded)
        }
        return one
    }
    let threes = two(["work", "old-client", "old-shop"], ["home", "archive"]), asSaved = ["h": Set(["home", "archive"]), "w": Set(["work", "old-client", "old-shop"])]
    for graphs in [threes, threes.reversed()] {
        one = try three(graphs)
        try one.arrange()
        expectEqual(one.areas, asSaved, "a switched-off folder stays in its graph too, with another of its name in each")
        _ = try FolderMoves.perform(MoveRequest.rename("home/garden", to: "yard"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
        expectEqual(one.areas, asSaved, "also when something's moved")
        try one.without("old-client") { try one.arrange() }
        expectEqual(one.areas, asSaved, "or when the other one is away")
        try one.arrange { $0.setKinds($0.kinds.filter { $0.id != "archive" }) }
        expectEqual(one.areas, asSaved, "or when their label is removed")
        one = try three(graphs)
        try one.arrange { $0.moveArea("old-client", to: .graph("h")) }
        expectEqual(one.areas, ["h": ["home", "archive", "old-client"], "w": ["work", "old-shop"]], "dragging their area leaves the switched-off one, which isn't shown in it")
    }

    // Labelled in Tidy Up, which gives it the area of the other graph's only folder.
    one = try bench(graphs: two(["work"], ["home", "side"]))
    try one.made.repo("side/kite")
    try one.label("side", .other)
    try one.arrange { $0.labels[$0.labels.firstIndex { $0.path == "side" }!].purpose = .work }
    expectEqual(one.areas, ["h": ["home", "side"], "w": ["work"]], "a label doesn't put a folder in another graph")
    try one.isWorks("with a folder of Home's in an area with the same name")
    let both = one.arrangement
    expectEqual(both.graphs.map(\.id), ["h", "w"], "nor does the other graph go")
    expectEqual(["side/kite", "work/shop"].map { both.graph(ofProject: $0)?.id }, ["h", "w"], "each is shown in the graph it's saved in")
    try one.arrange { $0.moveArea("side", to: .graph("w")) }
    expectEqual(one.areas, ["h": ["home"], "w": ["work", "side"]], "dragging it there puts it there")
    expectEqual(one.arrangement.areas.filter { $0.purpose == .work }.map { Set($0.labelPaths) }, [["work", "side"]], "where the two are one area")
    one = try bench(graphs: two(["work"], ["home", "attic"]))
    try one.made.repo("attic")
    try one.label("attic", .work, holdsProjects: false)
    _ = try FolderMoves.perform(MoveRequest.rename("attic", to: "loft"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    expectEqual(one.areas, ["h": ["home", "loft"], "w": ["work"]], "also when one of them is renamed")

    // MARK: A new folder with the label of one that's gone

    one = try bench(graphs: two(["work"], ["home"]))
    for project in ["job/site", "job/shop"] { try one.made.repo(project) }
    expectEqual(one.arrangement.area("job")?.id, one.arrangement.area("work")?.id, "a new folder gets the area of one that's there")
    one = try bench(graphs: two(["work"], ["home"]))
    try one.withoutWork {
        try one.made.repo("job/site")
        try one.made.repo("job/shop")
        try one.arrange()
        expectEqual(one.areas, ["h": ["home"], "w": ["work"]], "a new folder that would get the same label isn't put in its graph")
        let untold = try one.backup("h").untold
        check(untold.contains("The label on job"), "and Back Up says it's in none")
        try FileManager.default.removeItem(atPath: one.made.at("job"))
        let afterwards = try one.backup("h").untold
        check(!afterwards.contains("The label on job"), "until it's gone")
        let listed = GraphitreeTools(source: one.made.source, cwd: "/").folders()
        check(listed.contains("home/") && !listed.contains("work/"), "AI tools aren't told of a folder that isn't there")
    }

    one = try bench(graphs: two(["work"], ["home"]))
    try one.made.repo("archive/old-site")
    try one.label("archive", .archive, isIncluded: false)
    try one.without("archive") {
        try one.arrange()
        try one.made.repo("side/kite")
        _ = try FolderMoves.perform(MoveRequest(item: "home/garden", newParent: "side"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    }
    expectEqual(FolderFile.load(from: one.made.out)?.label("archive")?.isIncluded, false, "a folder that's switched off still is once its disk is back")

    // One you make yourself, with that label.
    one = try bench(graphs: two(["work"], ["home"]))
    try one.withoutWork {
        try FolderMoves.newFolder("job", purpose: .work, root: one.made.root.path, outDirectory: one.made.out)
        try one.made.repo("job/site")
        expectEqual(one.arrangement.labels.first { $0.path == "job" }?.purpose, .work, "a folder you make has the label you gave it")
        let untold = try one.backup("h").untold
        check(untold.contains("The label on job"), "and isn't put in the graph of one that isn't there")
    }

    // MARK: A folder that nobody put in a graph

    // 0.11.1 took one that's archived out of its graph.
    one = try bench(graphs: two(["work"], ["home", "archive"]))
    for (folder, isIncluded) in [("archive", true), ("old-client", false)] {
        try one.made.repo(folder + "/site")
        try one.label(folder, .archive, isIncluded: isIncluded)
    }
    let archived = text(try one.backup("h")), archivedUntold = try one.backup("h").untold
    check(!archived.contains("old-client") && archivedUntold.contains("The label on old-client"), "a switched-off folder that's in no graph is nobody's, whatever its label")
    try one.arrange()
    expectEqual(one.areas, ["h": ["home", "archive"], "w": ["work"]], "and saving doesn't change that")

    // Nor is one that's in no graph put in the first by moving it into a folder, with a label of its own
    // or one that folders of both graphs have.
    for isShared in [false, true] {
        one = try bench(graphs: two(["work", "client"], ["home", "hobby"]), placement: [:])
        for folder in ["client", "hobby"] {
            try one.made.repo(folder + "/site")
            try one.label(folder, .reference)
        }
        try one.made.repo("acme-app")
        try one.label("acme-app", isShared ? .reference : .other, holdsProjects: false)
        var log = try CurationLog(url: one.made.out.appendingPathComponent("curation.jsonl"))
        try log.append(log.entries(for: [.hidePath(glob: "acme-app/src/old/**", note: "")], at: anOldDate))
        let before = one.areas, untold = try one.backup("h").untold
        check(untold.contains("The label on acme-app"), "a new folder is in no graph until you say")
        let move = MoveRequest(item: "acme-app", newParent: "work")
        let says = FolderMoves.check(move, root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement, rules: .empty, accounts: nil, busy: nil).updates
        check(says.contains("The arrangement: it joins Work, in the Work graph."), "the move sheet says which graph it joins")
        _ = try FolderMoves.perform(move, root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
        expectEqual(one.areas, before, "moving it into another makes no area for it in the graph it was shown in")
        let homes = text(try one.backup("h")), works = text(try one.backup("w"))
        check(!homes.contains("acme-app") && works.contains("work/acme-app/src/old/**"), "so it's in the graph of the folder it's in now, and nothing of it is in the other's backup")
        try FolderMoves.undoLast(root: one.made.root.path, log: one.made.out, arrangement: one.arrangement)
        expectEqual(one.areas, before, "undoing that puts it in no graph again")
        let again = try one.backup("h").untold
        check(again.contains("The label on acme-app"), "and Back Up says so")
    }

    // Beside one that's in no graph and comes first, two of different graphs are still two areas.
    one = try bench(graphs: two(["work", "old-jobs"], ["home", "old-kites"]), placement: [:])
    for folder in ["archive", "old-jobs", "old-kites"] {
        try one.made.repo(folder + "/site")
        try one.label(folder, .archive)
    }
    expectEqual(one.arrangement.labelAreas.filter { $0.name == "Archive" }.map(\.labelPaths), [["archive"], ["old-jobs"], ["old-kites"]], "a folder that's in no graph isn't put with one graph's when both have its label")
    expectEqual(["old-jobs/site", "old-kites/site"].map { one.arrangement.graph(ofProject: $0)?.id }, ["w", "h"], "so each is shown in its own graph")
    expectEqual(ProjectPlaces(source: one.made.source, leftOut: LeftOut(lines: [])).graph(of: "old-jobs/site"), "Work", "and asked about in it")
    try one.arrange()
    expectEqual(one.areas, ["h": ["home", "old-kites"], "w": ["work", "old-jobs"]], "and saved in it")

    // Giving it the area name of a graph's folders puts it with them, and never them with it.
    for (folder, isWorkFirst) in [("acme-app", false), ("zoo", false), ("acme-app", true), ("zoo", true)] {
        let graphs = two(["work"], ["home"])
        one = try bench(graphs: isWorkFirst ? graphs.reversed() : graphs, placement: [:])
        try one.made.repo(folder)
        let name = isWorkFirst ? "Personal" : "Work"
        try one.arrange { $0.renameArea(folder, to: name) }
        expectEqual(one.areas, isWorkFirst ? ["h": ["home", folder], "w": ["work"]] : ["h": ["home"], "w": ["work", folder]], "calling \(folder) \(name) leaves the other folders in their graph")
        expectEqual(one.plans.count, 2, "and both graphs there")

        one = try bench(graphs: isWorkFirst ? graphs.reversed() : graphs, placement: [:])
        try one.made.repo(folder)
        try one.label(folder, .other, holdsProjects: false)
        // Tidy Up changes only the label.
        try one.arrange { draft in
            let index = draft.labels.firstIndex { $0.path == folder } ?? 0
            draft.labels[index].purpose = isWorkFirst ? .personal : .work
        }
        expectEqual(one.areas, isWorkFirst ? ["h": ["home", folder], "w": ["work"]] : ["h": ["home"], "w": ["work", folder]], "and so does labelling it \(name) in Tidy Up")
    }

    // MARK: Beside a folder that's in no graph

    /// Two graphs, with folders of one project each, by label. Those that no graph lists are in none.
    func beside(_ work: [String], _ home: [String], _ labels: [(String, FolderPurpose)], off: Set<String> = [], placement: [String: Placement] = [:]) throws -> PlacedBench {
        let one = try bench(graphs: two(["work"] + work, ["home"] + home), placement: placement)
        for (folder, purpose) in labels {
            try one.made.repo(folder + "/\(folder)-1")
            try one.label(folder, purpose, isIncluded: !off.contains(folder))
        }
        return one
    }
    func move(_ item: String, into parent: String, _ one: PlacedBench) throws {
        _ = try FolderMoves.perform(MoveRequest(item: item, newParent: parent), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    }
    func undo(_ one: PlacedBench) throws { try FolderMoves.undoLast(root: one.made.root.path, log: one.made.out, arrangement: one.arrangement) }
    /// The graph that has what's decided about a project or a folder, by its backup.
    func owner(_ project: String, _ one: PlacedBench) -> String? {
        DecisionOwners(arrangement: one.arrangement, map: FolderFile.load(from: one.made.out), plans: one.plans).graph(ofProject: project)
    }

    one = try beside([], [], [("zoo", .reference)])
    try one.arrange { $0.renameArea("work", to: "Reference") }
    expectEqual(one.areas, ["h": ["home"], "w": ["work"]], "giving another folder its label doesn't put it in a graph")
    let zoo = try one.backup("w").untold
    check(zoo.contains("The label on zoo"), "and Back Up goes on saying it's in none")
    try one.arrange { $0.moveArea("work", to: .graph("h")) }
    expectEqual(one.plans.map(\.areaIDs.count), [3], "moving the area it's shown in takes it along")

    one = try beside([], [], [("lib", .reference)])
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("work")])
    try one.arrange { draft in
        let index = draft.labels.firstIndex { $0.path == "work" } ?? 0
        (draft.labels[index].purpose, draft.labels[index].isIncluded) = (.reference, true)
    }
    expectEqual(one.areas, ["h": ["home"], "w": ["work"]], "a graph's only folder that's left out on the map and then labelled in Tidy Up is still its own")
    expectEqual(one.arrangement.graph(ofProject: "work/shop")?.id, "w", "and shown in it")

    one = try beside([], ["jobs"], [("jobs", .work), ("club", .work)])
    try one.made.repo("acme-app")
    try one.label("acme-app", .work, holdsProjects: false)
    try GraphPlans.save(two(["work"], ["home", "jobs", "acme-app"]), to: one.made.out)
    try move("acme-app", into: "home", one)
    expectEqual(one.plans.map(\.id), ["h", "w"], "moving a folder keeps both graphs when one that's in none has its label")
    check(one.areas["w"] == ["work"] && owner("home/acme-app", one) == "h", "with what they had")

    one = try beside(["old-jobs"], [], [("old-jobs", .archive), ("kites", .archive)], off: ["old-jobs"])
    try one.made.repo("acme-app")
    try one.label("acme-app", .archive, holdsProjects: false, isIncluded: false)
    try GraphPlans.save(two(["work", "old-jobs", "acme-app"], ["home"]), to: one.made.out)
    try move("acme-app", into: "kites", one)
    expectEqual(owner("kites/acme-app", one), "w", "a switched-off folder that's moved into one that's in no graph is still its graph's")
    try undo(one)
    expectEqual(one.areas, ["h": ["home"], "w": ["work", "old-jobs", "acme-app"]], "and undoing that puts it back there")

    one = try beside([], [], [])
    try one.made.repo("acme-app")
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("acme-app")])
    try move("acme-app", into: "work", one)
    try undo(one)
    expectEqual([owner("acme-app", one)], [nil], "nor does undoing the move of one that's in none and left out put it in a graph")

    one = try beside([], [], [("club", .other)], off: ["club"], placement: ["club/club-1": .area("home")])
    try one.label("home", .personal, isIncluded: false)
    try GraphPlans.save(two(["work", "club"], ["home"]).reversed(), to: one.made.out)
    try move("club/club-1", into: "", one)
    let fromHome = text(try one.backup("w"))
    check(!fromHome.contains("club-1") && owner("club-1", one) == "h", "a project that's moved to the top level is still its graph's when that one's folders are switched off")
    try undo(one)
    let undone = text(try one.backup("w"))
    check(!undone.contains("club-1"), "also after undoing that")

    // Every project of a graph's only folder is placed in the other graph.
    let toHome: [String: Placement] = ["work/shop": .area("home"), "work/till": .area("home")]
    one = try beside([], [], [("lib", .reference)], placement: toHome)
    let emptied = try one.backup("w")
    check(one.arrangement.graphs.map(\.id) == ["h", "w"] && text(emptied, "folders.json").contains("work"), "a graph whose folder has nothing in it any more is still shown and backed up, with its label")
    try one.arrange { draft in
        let index = draft.labels.firstIndex { $0.path == "lib" } ?? 0
        (draft.labels[index].purpose, draft.labels[index].isIncluded) = (.work, true)
    }
    expectEqual(one.areas, ["h": ["home"], "w": ["work", "lib"]], "a folder that gets its folder's label is in it, and doesn't take that folder to the one that's shown")

    one = try beside([], [], [("lib", .reference)], placement: toHome)
    try GraphPlans.save(two(["work"], ["home"]) + [GraphPlan(id: "x", name: "Extra", areaIDs: ["lib"])], to: one.made.out)
    try one.arrange { $0.merge() }
    expectEqual(one.plans.map { Set($0.areaIDs) }, [["home", "work", "lib"]], "One Graph takes along one that has nothing in it")

    one = try beside([], [], [("lib", .work)], placement: toHome)
    try one.made.repo("acme-app")
    try one.label("acme-app", .work, holdsProjects: false)
    try GraphPlans.save(two(["work"], ["home", "acme-app"]), to: one.made.out)
    try move("acme-app", into: "home", one)
    check(one.areas["w"] == ["work"] && owner("home/acme-app", one) == "h", "nor does moving a folder with that label")

    one = try beside([], [], [("zoo", .reference)])
    try GraphPlans.save([GraphPlan(id: "x", name: "Extra", areaIDs: ["area-1"])] + two(["work"], ["home"]), to: one.made.out)
    var emptyArea = FolderFile.load(from: one.made.out) ?? FolderMap()
    emptyArea.arrangedAreas = [client]
    try FolderFile.save(emptyArea, to: one.made.out)
    try one.arrange { $0.removeArea("area-1") }
    expectEqual(owner("zoo", one), nil, "removing a graph's only area doesn't make it the graph of one that's only shown in it")

    // MARK: The name of an area that's left behind

    one = try beside([], [], [("kites", .other)], placement: ["work/shop": .area("acme-app"), "acme-app": .area("home")])
    try one.made.repo("acme-app")
    try one.label("acme-app", .other, holdsProjects: false)
    try GraphPlans.save(two(["work", "acme-app"], ["home"]), to: one.made.out)
    try move("acme-app", into: "home", one)
    let behind = text(try one.backup("w"))
    check(owner("home/acme-app", one) == "h" && owner("work/shop", one) == "w" && !behind.contains("acme-app"), "an area that a project of another graph leaves behind isn't called after it any more")

    // MARK: Left out after a move

    for (project, parent, others) in [("home/garden", "jobs", ["jobs"]), ("home/garden", "", [])] {
        one = try beside([], others, others.map { ($0, .reference) })
        try move(project, into: parent, one)
        let moved = parent.isEmpty ? "garden" : "\(parent)/garden"
        _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole(moved)])
        try undo(one)
        let lines = try LeftOut.now(for: one.made.source).lines
        check(lines.contains(LeftOut.whole(project)) && one.arrangement.placement(of: project).isLeftOut && owner(project, one) == "h", "undoing a move doesn't bring back \(moved), which you left out after it")
    }
    one = try beside([], [], [])
    _ = try FolderMoves.perform(.rename("home/garden", to: "yard"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("home/yard")])
    try undo(one)
    var leftOut = try LeftOut.now(for: one.made.source)
    check(leftOut.names("home/garden"), "nor one you renamed and then left out")
    _ = try LeftOut.change(in: one.made.source, removing: [LeftOut.whole("home/garden")])
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("home/garden")])
    try move("home/garden", into: "work", one)
    _ = try LeftOut.change(in: one.made.source, removing: [LeftOut.whole("work/garden")])
    try undo(one)
    leftOut = try LeftOut.now(for: one.made.source)
    check(!leftOut.names("home/garden"), "and one you put back after it stays back")

    // MARK: Another area's name

    one = try beside([], ["lib", "notes"], [("lib", .reference), ("acme-sdk", .reference), ("notes", .notes)])
    try one.arrange { $0.renameArea("lib", to: FolderPurpose.notes.title) }
    expectEqual(one.areas, ["h": ["home", "lib", "notes"], "w": ["work"]], "a folder that's in none isn't put in a graph by calling the area it's shown in like another one")
    let sdk = try one.backup("h").untold
    check(sdk.contains("The label on acme-sdk"), "and Back Up goes on saying so")

    one = try beside([], ["lib", "notes"], [("lib", .reference), ("notes", .notes)])
    try one.arrange { draft in
        draft.moveArea("lib", to: .graph("w"))
        draft.renameArea("lib", to: FolderPurpose.notes.title)
    }
    expectEqual(one.areas, ["h": ["home", "notes"], "w": ["work", "lib"]], "an area that's moved and then called like another one before saving is where it was moved, and the other where it was")

    one = try beside(["lib"], [], [("lib", .personal), ("club", .personal)])
    try one.arrange { $0.moveArea("club", to: .graph("w")) }
    expectEqual(one.areas, ["h": ["home"], "w": ["work", "lib", "club"]], "a folder that's in none is in the graph you drag it to, also when one there has its label")

    one = try beside(["lib"], [], [("lib", .reference), ("kites", .personal), ("zoo", .reference)])
    try GraphPlans.save(two(["work", "lib"], ["home"]).reversed(), to: one.made.out)
    try one.arrange { $0.renameArea("home", to: FolderPurpose.reference.title) }
    expectEqual(one.areas, ["h": ["home"], "w": ["work", "lib"]], "and in none when its area gets a name that another graph has too, wherever it's shown then")

    // MARK: More than one change

    one = try beside([], [], [("club", .personal), ("jobs", .work)])
    try one.made.repo("acme-app")
    try one.label("acme-app", .other, holdsProjects: false)
    try GraphPlans.save(two(["work"], ["home"]) + [GraphPlan(id: "x", name: "acme-app", areaIDs: ["acme-app"])], to: one.made.out)
    try one.arrange { $0.put(["acme-app"], in: .area("work")) }
    check(one.arrangement.graphs.map(\.id) == ["h", "w"] && owner("acme-app", one) == "w", "a graph whose only folder is a project that's put in another graph goes")

    one = try beside([], [], [("club", .other)], placement: ["club/club-1": .area("work")])
    try one.made.repo("zoo")
    try move("zoo", into: "club", one)
    expectEqual([owner("club/zoo", one), owner("club", one)], [nil, nil], "a folder that's in none still is when something is moved into it, also when nothing in it was shown")

    one = try beside(["lib"], [], [("lib", .personal), ("kites", .personal)])
    try GraphPlans.save(two(["work", "lib"], ["home"]) + [GraphPlan(id: "x", name: "Extra", areaIDs: ["area-1"])], to: one.made.out)
    var extra = FolderFile.load(from: one.made.out) ?? FolderMap()
    extra.arrangedAreas = [client]
    try FolderFile.save(extra, to: one.made.out)
    try one.arrange { draft in
        let shown = draft.graphs.first { $0.areaIDs.contains("kites") }?.id ?? ""
        draft.moveArea("kites", to: .graph(shown))
        draft.moveArea("kites", to: .graph("x"))
    }
    check(one.areas["h"] == ["home"] && one.areas["w"] == ["work", "lib"] && one.areas["x"]?.contains("kites") == true, "dropping an area on the graph it's in changes nothing, so dragging it on takes only that one")

    one = try beside([], [], [], placement: ["work/shop": .area("zoo")])
    try one.made.repo("zoo")
    try one.label("zoo", .other, holdsProjects: false)
    try GraphPlans.save(two(["work", "zoo"], ["home"]), to: one.made.out)
    try move("zoo", into: "work", one)
    check(one.arrangement.arrangedAreas.map(\.name) == ["zoo"], "a folder that had others in its area leaves an area behind")
    try undo(one)
    check(one.arrangement.arrangedAreas.isEmpty && one.place("work/shop") == .area("zoo"), "undoing a move takes back the area that was made for what else was in it")

    one = try beside([], [], [], placement: ["work/shop": .area("zoo")])
    try one.made.repo("zoo")
    try move("zoo", into: "home", one)
    expectEqual([owner("work/shop", one), owner("home/zoo", one)], [nil, "h"], "what was in the area of a folder that's in none still is in none after that folder is moved")

    // MARK: Names of graphs

    // A backup on this Mac, and the name of a repo, go by the graph's name.
    func places(_ graphs: [GraphPlan]) -> Set<String> { Set(graphs.map { BackupStore.mirror(for: BackupPlan(destination: .local), graph: $0).lastPathComponent }) }
    one = try beside([], [], [])
    try one.arrange { draft in
        draft.put(["work/shop", "work/till"], in: .newGraph)
        expectEqual(Set(draft.graphs.map(\.name)).count, 3, "graphs have different names in Arrange before it's saved")
    }
    check(one.plans.count == 3 && places(one.plans).count == 3 && one.plans.first { $0.id == "w" }?.name == "Work", "a new graph doesn't get the name of one that has nothing in it any more: \(one.plans.map(\.name))")
    one = try beside([], [], [])
    try one.made.repo("home/till")
    try one.withoutWork { try one.arrange { $0.put(["home/till"], in: .newGraph) } }
    let newOnes = one.plans.filter { $0.id != "w" && $0.id != "h" }.map(\.name)
    try one.withoutWork { try one.arrange { draft in for index in draft.graphs.indices where newOnes.contains(draft.graphs[index].name) { draft.graphs[index].name = "work" } } }
    check(one.plans.count == 3 && places(one.plans).count == 3 && one.plans.first { $0.id == "w" }?.name == "Work", "nor that of one whose folder is away: \(one.plans.map(\.name))")

    one = try beside([], [], [("acme-sdk", .notes)])
    try one.made.repo("foo-lib")
    try one.label("foo-lib", .reference, holdsProjects: false)
    var put = FolderFile.load(from: one.made.out) ?? FolderMap()
    put.placement["foo-lib"] = .area("work")
    try FolderFile.save(put, to: one.made.out)
    try GraphPlans.save(two(["work"], ["home"]) + [GraphPlan(id: "x", name: "Extra", areaIDs: ["foo-lib"])], to: one.made.out)
    expectEqual(one.arrangement.graphs.map(\.id), ["h", "w"], "a graph that has only a project that's put elsewhere isn't shown")
    try one.arrange { $0.renameArea("acme-sdk", to: FolderPurpose.reference.title) }
    expectEqual(one.areas, ["h": ["home"], "w": ["work"], "x": ["foo-lib", "acme-sdk"]], "a folder that gets its folder's label is in that one, and not in the one it was shown in")

    // MARK: What a move lists

    one = try bench(graphs: two(["work"], ["home"]))
    try move("home/garden", into: "", one)
    try move("home/acme", into: "", one)
    expectEqual(one.areas, ["h": ["home", "garden"], "w": ["work", "acme"]], "a project that's moved to the top level is listed in the graph it was in")

    one = try beside([], [], [])
    try one.made.repo("club")
    try move("club", into: "home", one)
    check(one.arrangement.arrangedAreas.allSatisfy { $0.name != "club" && $0.name != FolderPurpose.other.title }, "a folder that's alone in its area leaves none behind")

    one = try beside([], [], [("lib", .reference)], placement: ["home/garden": .area("acme-app"), "acme-sdk": .area("work")])
    for (repo, purpose) in [("acme-app", FolderPurpose.reference), ("acme-sdk", .other)] {
        try one.made.repo(repo)
        try one.label(repo, purpose, holdsProjects: false)
    }
    try GraphPlans.save(two(["work", "acme-app"], ["home", "acme-sdk"]), to: one.made.out)
    try move("acme-app", into: "work", one)
    expectEqual(owner("home/garden", one), "w", "what else was in its area stays in that graph, and doesn't go with a folder that only shared its label")
    try one.withoutWork { try move("acme-sdk", into: "home", one) }
    check(one.arrangement.arrangedAreas.allSatisfy { $0.name != "acme-sdk" } && owner("home/acme-sdk", one) == "w", "one that's in an area that isn't here now leaves none behind either")

    // MARK: Folders that aren't shown

    one = try beside(["attic"], [], [("attic", .work)], off: ["attic"])
    try one.without("attic") { try one.arrange { $0.moveArea("work", to: .graph("h")) } }
    expectEqual(one.areas, ["h": ["home", "work"], "w": ["attic"]], "moving an area takes along a folder that isn't here now, but not one that's switched off as well")

    one = try beside([], [], [])
    for (folder, purpose) in [("work", FolderPurpose.work), ("home", .personal)] { try one.label(folder, purpose, isIncluded: false) }
    expectEqual(one.arrangement.graphs.map(\.id), ["h", "w"], "with everything switched off, the graphs you made are shown, and no other")
    try one.without("home") { check(one.arrangement.graphs.filter(\.isHome).count == 1, "and one of those that are is home") }
    let itsGraphs = text(try one.backup("w"), GraphPlans.fileName)
    check(itsGraphs.contains("\"version\" : 2"), "a graph's backup says that its list of folders is the whole one")

    one = try beside([], [], [])
    try one.label("home", .personal, isIncluded: false)
    expectEqual(one.arrangement.graphs.filter(\.isHome).map(\.id), ["h"], "the home graph stays the only one that's home while its folder is switched off")

    one = try beside([], [], [])
    try one.arrange { draft in
        draft.put(["work/shop"], in: .newGraph)
        draft.put(["work/till"], in: .newGraph)
        let new = draft.graphs.filter { !["h", "w"].contains($0.id) }.map(\.id)
        for (id, name) in zip(new, ["C++", "C#"]) { for index in draft.graphs.indices where draft.graphs[index].id == id { draft.graphs[index].name = name } }
    }
    check(one.plans.count == 4 && places(one.plans).count == 4, "names that only differ in signs don't share a backup either: \(one.plans.map(\.name))")

    // MARK: Left out by a line alone

    one = try beside(["attic"], [], [("attic", .archive)], off: ["attic"])
    try one.made.repo("acme-old")
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("acme-old"), LeftOut.whole("attic")])
    expectEqual(owner("acme-old", one), nil, "a left-out project that nobody put in a graph is in none")
    try move("acme-old", into: "attic", one)
    try undo(one)
    expectEqual([owner("acme-old", one), one.place("acme-old").map { "\($0)" }], [nil, nil], "and still is after it was moved into a switched-off folder and back")
    let stillOut = try LeftOut.now(for: one.made.source)
    check(stillOut.names("acme-old"), "and it's still left out")

    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("attic/garden")])
    try move("home/garden", into: "attic", one)
    try undo(one)
    check(!one.arrangement.placement(of: "home/garden").isLeftOut, "a line about a project that was in a switched-off folder before doesn't leave out one that's moved there and back")

    // MARK: Joining a graph by a name

    one = try beside([], [], [("jobs", .other)])
    try one.arrange { $0.renameArea("jobs", to: FolderPurpose.personal.title) }
    expectEqual(one.areas, ["h": ["home", "jobs"], "w": ["work"]], "a folder that gets the name of an area is in its graph, also when it was only shown in that one before")

    one = try beside([], [], [])
    try FolderMoves.newFolder("clients", purpose: .work, root: one.made.root.path, outDirectory: one.made.out)
    expectEqual(one.areas, ["h": ["home"], "w": ["work", "clients"]], "New Folder… with the label of a folder that's in a graph makes one in that graph")

    // Two areas that were put in different graphs stay in those with one name, also before it's saved.
    for split in [true, false] {
        one = try beside([], [], [("jobs", .other)])
        try FileManager.default.removeItem(at: one.made.out.appendingPathComponent(GraphPlans.fileName))
        try one.arrange { draft in
            if split { draft.split() } else {
                draft.put(["work/shop"], in: .newGraph)
                if let new = draft.graphs.last?.id { draft.moveArea("jobs", to: .graph(new)) }
            }
            draft.renameArea("jobs", to: FolderPurpose.personal.title)
        }
        let its = one.plans.first { $0.areaIDs.contains("jobs") }
        check(its != nil && its?.areaIDs.contains("home") == false && one.plans.contains { $0.areaIDs.contains("home") }, "\(split ? "after Separate Graphs" : "after a move to a new graph"), a name doesn't put two areas in one graph: \(one.plans.map(\.areaIDs))")
    }

    // A place is only saved where it says more than the labels do.
    one = try beside([], [], [("jobs", .personal), ("club", .reference)])
    try one.arrange { $0.put(["club/club-1"], in: .area("club")) }
    expectEqual(one.place("club/club-1"), nil, "a project that's put where it is, in a folder that's in none, gets no place of its own")
    try one.arrange { $0.put(["jobs/jobs-1"], in: .area("home")) }
    expectEqual(one.place("jobs/jobs-1"), .area("home"), "one that's put in the area its folder is only shown in does")

    try GraphPlans.save([GraphPlan(id: "h", name: "Home", areaIDs: ["home", "work"], isHome: true)], to: one.made.out)
    var noPlaces = FolderFile.load(from: one.made.out) ?? FolderMap()
    noPlaces.placement = [:]
    try FolderFile.save(noPlaces, to: one.made.out)
    try one.arrange { $0.put(["jobs/jobs-1"], in: .area("home")) }
    expectEqual(one.place("jobs/jobs-1"), nil, "with one graph that says nothing, so it isn't saved, and a new label for its folder takes it along")

    // MARK: A new folder with the name of one that's gone

    one = try beside(["old-jobs"], [], [("old-jobs", .archive)])
    try one.without("old-jobs") {
        let refusal = problem { try FolderMoves.newFolder("old-jobs", purpose: .personal, root: one.made.root.path, outDirectory: one.made.out) }
        check(refusal?.contains("old-jobs") == true && refusal?.contains("Finder") == true && !FileManager.default.fileExists(atPath: one.made.at("old-jobs")), "with separate graphs, New Folder… doesn't make one that would be taken for one that's gone")
    }
    one = try beside([], [], [("old-jobs", .archive)])
    try GraphPlans.save([GraphPlan(id: "h", name: "Home", areaIDs: ["home", "work", "old-jobs"], isHome: true)], to: one.made.out)
    try FileManager.default.removeItem(atPath: one.made.at("old-jobs"))
    try FolderMoves.newFolder("old-jobs", purpose: .personal, root: one.made.root.path, outDirectory: one.made.out)
    expectEqual(FolderFile.load(from: one.made.out)?.folders.filter { $0.path == "old-jobs" }.map(\.purpose), [.personal], "with one graph it has the label you picked, and only that one")

    one = try beside([], [], [("jobs", .personal)])
    try move("home/garden", into: "jobs", one)
    expectEqual(owner("jobs/garden", one), "h", "a project that's moved into a folder that's in no graph, but shown with its own, is still its graph's")
    try move("jobs/jobs-1", into: "", one)
    expectEqual([owner("jobs-1", one), owner("jobs", one)], [nil, nil], "one that's in none still is at the top level")
    try move("jobs-1", into: "work", one)
    let itsJob = try one.backup("w").untold
    check(owner("work/jobs-1", one) == nil && itsJob.contains("Where work/jobs-1 goes"), "and after that too, because it stays in its area, which Back Up says")

    one = try beside([], [], [("jobs", .personal), ("club", .personal)], placement: ["jobs/jobs-1": .area("home")])
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("club/club-1")])
    try move("work/shop", into: "home", one)
    expectEqual([owner("jobs/jobs-1", one), owner("club/club-1", one), owner("home/shop", one)], ["h", nil, "w"], "moving a project changes nothing about the others: not one you put in the area, nor one that's left out of it")

    one = try beside([], [], [("lib", .reference)])
    try GraphPlans.save(two(["work"], ["home"]).reversed(), to: one.made.out)
    try one.arrange { draft in
        let index = draft.labels.firstIndex { $0.path == "work" } ?? 0
        (draft.labels[index].purpose, draft.labels[index].isIncluded) = (.archive, false)
    }
    expectEqual(one.areas, ["h": ["home"], "w": ["work"]], "switching off a graph's only folder doesn't make it the graph of one that's only shown in it")

    // A label nobody has saved yet isn't a decision: until it's moved, such a folder is in no graph.
    for (folders, target, joins, graph) in [(two(["work", "old-jobs"], ["home"]), "home", "Personal", "Home"), (two(["work"], ["home", "old-jobs"]), "work", "Work", "Work")] {
        one = try bench(graphs: folders, placement: [:])
        try one.made.repo("old-jobs/site")
        try one.label("old-jobs", .archive)
        try one.made.repo("archive-acme")
        let before = one.areas
        let guessed = MoveRequest(item: "archive-acme", newParent: target)
        let saysSo = FolderMoves.check(guessed, root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement, rules: .empty, accounts: nil, busy: nil).updates
        check(saysSo.contains("The arrangement: it joins \(joins), in the \(graph) graph."), "the move sheet names the graph of the folder it's moved into: \(target)")
        _ = try FolderMoves.perform(guessed, root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
        expectEqual(one.arrangement.graph(ofProject: target + "/archive-acme")?.name, graph, "which it's in then")
        expectEqual(one.areas, before, "and nothing else changes")
    }

    // A switched-off folder says nothing about a new one with its label.
    for (byHand, byList) in [(true, false), (false, false), (true, true), (false, true)] {
        one = try bench(graphs: two(["work", "old-client"], ["home"]))
        try one.made.repo("old-client/site")
        try one.label("old-client", .archive, isIncluded: byList)
        if byList { _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("old-client")]) }
        if byHand { for name in ["site", "shop"] { try one.made.repo("archive/" + name) } } else { try FolderMoves.newFolder("archive", purpose: .archive, root: one.made.root.path, outDirectory: one.made.out) }
        try one.made.repo("archive/kite")
        expectEqual(one.arrangement.labels.first { $0.path == "archive" }?.purpose, .archive, "a new folder called archive has that label")
        try one.arrange()
        expectEqual(one.areas, ["h": ["home"], "w": ["work", "old-client"]], "and isn't put in a graph by one that's switched off")
        let itsLabel = try one.backup("h").untold
        check(itsLabel.contains("The label on archive"), "which Back Up says")
        let theirs = text(try one.backup("w"))
        check(!theirs.contains("archive/"), "and nothing of it is in that one's backup")
    }
    // Nor one that's away, also when the new folder is called what the label is.
    one = try bench(graphs: two(["work", "old-client"], ["home"]))
    try one.made.repo("old-client/site")
    try one.label("old-client", .archive)
    try one.without("old-client") {
        for name in ["site", "shop"] { try one.made.repo("archive/" + name) }
        try one.arrange()
        let itsLabel = try one.backup("h").untold
        check(itsLabel.contains("The label on archive"), "nor by one that's away, when it's called what the label is")
    }
    expectEqual(one.areas, ["h": ["home"], "w": ["work", "old-client"]], "which leaves the graphs as they were")

    // Nor is it put in one by Separate Graphs, where you couldn't see it.
    one = try bench(graphs: [GraphPlan(id: "all", name: GraphPlans.defaultName, areaIDs: ["home", "work", "archive", "old-client"], isHome: true)], placement: [:])
    for (folder, isIncluded) in [("archive", true), ("old-client", false)] {
        try one.made.repo(folder + "/site")
        try one.label(folder, .archive, isIncluded: isIncluded)
    }
    try one.arrange { $0.split() }
    check(one.plans.count == 3 && !one.plans.contains { $0.areaIDs.contains("old-client") }, "a switched-off folder goes in none of the separate graphs")
    let separated = try one.backup(one.plans[0].id).untold
    check(separated.contains("The label on old-client"), "and Back Up says so")

    one = try bench(graphs: two(["work", "acme-old"], ["home", "old-stuff"]))
    for folder in ["acme-old", "old-stuff", "archive"] {
        try one.made.repo(folder + "/site")
        try one.label(folder, .archive)
    }
    let unsure = try one.backup("h").untold
    check(unsure.contains("The label on archive"), "nor is it anybody's when both graphs have a folder with its label")
    try one.arrange()
    expectEqual(one.areas, ["h": ["home", "old-stuff"], "w": ["work", "acme-old"]], "also once Arrange is saved")

    // MARK: A graph whose folders are all switched off

    for byList in [true, false] {
        one = try bench(graphs: two(["work"], ["home"]))
        if byList { _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("work")]) } else { try one.label("work", .work, isIncluded: false) }
        expectEqual(one.arrangement.graphs.map(\.id), ["h", "w"], "a graph whose folders are all switched off is still there")
        expectEqual(one.arrangement.graphs.filter(\.isHome).map(\.id), ["h"], "with one home graph")
        try one.isWorks("with all of Work's folders switched off")
        // One of its projects can still be asked about when only the list leaves them out: home/acme.
        let asked = GraphitreeTools(source: one.made.source, cwd: "/").folders()
        expectEqual(asked.contains("- Work: home/acme\n") || asked.hasSuffix("- Work: home/acme"), byList, "AI tools are told of it only when there's something in it to ask about")
        expectEqual(asked.contains("separate graphs"), byList, "and not that there's one separate graph")
        func sheet(_ parent: String) -> [String] { FolderMoves.check(MoveRequest(item: "work/shop", newParent: parent), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement, rules: .empty, accounts: nil, busy: nil).updates }
        check(sheet("home").contains("What you decided about it stays in the Work graph's backup."), "the move sheet says whose its decisions stay")
        _ = try FolderMoves.perform(MoveRequest(item: "work/shop", newParent: "home"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
        let itsOwn = text(try one.backup("w"))
        check(itsOwn.contains("home/shop|src/b.ts|function|b"), "so what you decided about a project you move out of them is in its backup")
        try one.arrange { $0.renameGraph("w", to: "Jobs") }
        expectEqual(one.plans.map(\.name), ["Home", "Jobs"], "and it can be renamed")
        expectEqual(one.areas, ["h": ["home"], "w": ["work"]], "with its folders still in it")
        try one.arrange { $0.merge() }
        expectEqual(one.plans.map(\.id), ["h"], "One Graph takes it along")
    }

    // One that only a project's place still goes by.
    one = try bench(graphs: two(["old-client"], ["home", "work", "archive"]), placement: [:])
    try one.made.repo("archive/site")
    try one.label("archive", .archive)
    try one.made.repo("old-client")
    try one.label("old-client", .archive, holdsProjects: false, isIncluded: false)
    _ = try FolderMoves.perform(MoveRequest(item: "old-client", newParent: "archive"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    expectEqual(one.arrangement.graphs.map(\.id), ["h", "w"], "a graph stays when its only folder is archived and moved into another")
    let itsPlace = text(try one.backup("w")), homesPlace = text(try one.backup("h"))
    check(itsPlace.contains("archive/old-client") && !homesPlace.contains("old-client"), "and so does its backup")
    one = try bench(graphs: two(["work"], ["home"]), placement: [:])
    try one.label("work", .work, isIncluded: false)
    for item in ["work/shop", "work/till"] { _ = try FolderMoves.perform(MoveRequest(item: item, newParent: "home"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement) }
    try FileManager.default.removeItem(atPath: one.made.at("work"))
    expectEqual(one.arrangement.graphs.map(\.id), ["h", "w"], "or when its projects are moved out and the folder is deleted")

    // MARK: A main folder's label

    one = try bench(graphs: two(["work"], ["home", "side"]))
    try one.made.repo("side/kite")
    try one.label("side", .other)
    try one.label("home", .personal)
    try one.without("home") {
        try one.arrange { $0.setNote("Kites.", forFolder: "side") }
        let homes = text(try one.backup("h"))
        check(!homes.contains("acme"), "with its own main folder away, what's decided about a project is still its graph's")
    }
    expectEqual(FolderFile.load(from: one.made.out)?.label("home")?.note, "About home.", "and that folder keeps its label")
    try one.isWorks("with its own main folder back")
    try one.without("home") { _ = try FolderMoves.perform(MoveRequest.rename("side/kite", to: "glider"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement) }
    expectEqual(FolderFile.load(from: one.made.out)?.label("home")?.note, "About home.", "also when something's moved")
    expectEqual(one.plans.first { $0.isHome }?.id, "h", "the home graph is still that")

    one = try bench(graphs: two(["work"], ["home"]))
    try one.without("home") { try one.arrange { $0.setNote("Tills.", forFolder: "work") } }
    expectEqual(one.plans.first { $0.isHome }?.id, "h", "also when none of it was shown")
    try one.without("home") { try one.arrange { $0.makeHome("w") } }
    expectEqual(one.plans.filter(\.isHome).map(\.id), ["h"], "and when the only one shown is made home, which it looked like already")

    one = try bench()
    try one.made.repo("acme-top")
    try one.label("acme-top", .personal, holdsProjects: false)
    try one.arrange { _ = $0.put(["acme-top"], in: .area("work")) }
    let homesLabels = text(try one.backup("h")), worksLabels = text(try one.backup("w"), "folders.json")
    check(!homesLabels.contains("acme-top") && worksLabels.contains("About acme-top."), "the label of a folder that's a project goes with the project")

    // MARK: One graph

    one = try bench(graphs: two(["work", "area-1"], ["home"]), placement: ["home/acme": .area("area-1")], areas: [client])
    try one.withoutWork {
        expectEqual(one.arrangement.graphs.map(\.name), ["Home", "Work"], "each graph has its own name")
        try one.arrange { $0.moveArea("area-1", to: .graph("h")) }
    }
    expectEqual(one.areas, ["h": ["home", "area-1"], "w": ["work"]], "moving a graph's last area that's shown leaves the folders that are away where they are")
    expectEqual(one.plans.map(\.name), ["Home", "Work"], "under the names they had")
    try one.withoutWork { expectEqual(one.arrangement.graphs.map(\.name), ["Home"], "also while only one is shown, so that a backup on this Mac stays in its folder") }
    one = try bench(graphs: two(["work", "area-1"], ["home"]), placement: ["home/acme": .area("area-1")], areas: [client])
    try one.withoutWork { try one.arrange { $0.merge(); $0.split() } }
    check(one.plans.contains { $0.areaIDs.contains("work") && !$0.areaIDs.contains("home") }, "One Graph and then Separate Graphs again doesn't")
    one = try bench(graphs: two(["work", "area-1"], ["home"]), placement: ["home/acme": .area("area-1")], areas: [client])
    try one.withoutWork { try one.arrange { $0.merge() } }
    expectEqual(one.areas, ["h": ["home", "area-1", "work"]], "One Graph puts everything in one")

    // MARK: A folder that's switched off

    one = try bench(graphs: two(["work"], ["home", "archive", "side"]))
    try one.made.repo("archive/old-site")
    try one.made.repo("side/kite")
    try one.label("side", .other)
    try one.label("archive", .archive, isIncluded: false)
    _ = try FolderMoves.perform(MoveRequest(item: "home/acme", newParent: "archive"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    check(one.arrangement.placement(of: "archive/acme").isLeftOut && !one.arrangement.leftOutChanges.add.contains(LeftOut.whole("archive/acme")), "a project that's moved into a folder that's switched off is left out with it")
    let homesArchive = text(try one.backup("h")), worksArchive = text(try one.backup("w"))
    check(!homesArchive.contains("acme") && worksArchive.contains("archive/acme|src/a.ts|function|a"), "and is still its graph's")
    try one.arrange()
    let savedArchive = text(try one.backup("w"))
    check(savedArchive.contains("archive/acme|src/a.ts|function|a"), "also once Arrange is saved")
    try FolderMoves.undoLast(root: one.made.root.path, log: one.made.out, arrangement: one.arrangement)
    expectEqual(one.place, .area("work"), "undoing that puts it back where it was")
    try one.isWorks("moved into a folder that's switched off, and back")
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("home")])
    check(one.arrangement.placement(of: "home/acme").isLeftOut, "switching its main folder off leaves it out too")
    try one.arrange()
    try one.isWorks("with its main folder switched off")
    // With an area only it was in.
    one = try bench(graphs: two(["area-1"], ["home", "work"]), placement: ["home/acme": .area("area-1")], areas: [client])
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("home")])
    try one.arrange()
    expectEqual(one.plans.map(\.id), ["h", "w"], "a graph stays when the folder its only project is in is switched off")
    try one.arrange { _ = $0.put(["home/acme"], in: .leftOut) }
    expectEqual(one.place?.leftOutFrom, "area-1", "dropped in the tray as well, it still has its area")
    one = try bench(graphs: two(["work"], ["home", "archive", "side"]))
    try one.made.repo("archive/old-site")
    try one.made.repo("side/kite")
    try one.label("side", .other)
    try one.label("archive", .archive, isIncluded: false)
    for item in ["archive/old-site", "home/garden"] {
        _ = try FolderMoves.perform(MoveRequest(item: item, newParent: "side"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
        try FolderMoves.undoLast(root: one.made.root.path, log: one.made.out, arrangement: one.arrangement)
        expectEqual(FolderFile.load(from: one.made.out)?.placement, ["home/acme": .area("work")], "undoing a move leaves no place behind: \(item)")
    }
    // Out of the other graph's folder, while that's switched off.
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("work")])
    _ = try FolderMoves.perform(MoveRequest(item: "work/shop", newParent: "home"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    let homesShop = text(try one.backup("h"))
    check(!homesShop.contains("shop") && !one.arrangement.placement(of: "home/shop").isLeftOut, "a project that's moved out of a switched-off folder of another graph is on the map, and still that graph's")
    try FolderMoves.undoLast(root: one.made.root.path, log: one.made.out, arrangement: one.arrangement)
    expectEqual(FolderFile.load(from: one.made.out)?.placement, ["home/acme": .area("work")], "and has no place of its own once that's undone")
    // Into another folder of the same graph, it needs none.
    one = try bench(graphs: two(["work", "apps"], ["home"]))
    try one.made.repo("apps/desk")
    try one.label("apps", .client)
    _ = try LeftOut.change(in: one.made.source, adding: [LeftOut.whole("work")])
    _ = try FolderMoves.perform(MoveRequest(item: "work/shop", newParent: "apps"), root: one.made.root.path, outDirectory: one.made.out, arrangement: one.arrangement)
    expectEqual(FolderFile.load(from: one.made.out)?.placement, ["home/acme": .area("work")], "one that's moved within its graph needs no place of its own")
    // Split by account takes along what's in a switched-off folder, and leaves it a place.
    one = try bench(graphs: [GraphPlan(id: "h", name: GraphPlans.defaultName, areaIDs: ["home", "work"], backup: BackupPlan(destination: .github, login: "me", repo: "kb"), isHome: true)], placement: ["archive/acme": .area("home")])
    try one.made.repo("archive/acme")
    try one.label("archive", .archive, isIncluded: false)
    try one.arrange { $0.splitByAccount("h") { $0.hasPrefix("work/") || $0 == "archive/acme" ? "client-me" : "me" } }
    expectEqual(FolderFile.load(from: one.made.out)?.placement["archive/acme"], .area("work"), "what's in a switched-off folder goes with its account, and comes back when that's switched on")

    // MARK: Left out before 0.12

    one = try bench(placement: ["home/acme": .leftOut(reason: "Left out")])
    for graph in ["w", "h"] {
        let backup = try one.backup(graph)
        check(!text(backup).contains("acme"), "nothing says whose a project is that was left out before 0.12, so it's in no backup")
        expectEqual(backup.untold.sorted(), ["Hide \"a\"", "Hide home/acme/src/old/**", "Where home/acme goes"], "and Back Up names what's decided about it")
    }
    try one.arrange { _ = $0.put(["home/acme"], in: .area("work")) }
    try one.arrange { _ = $0.put(["home/acme"], in: .leftOut) }
    try one.isWorks("once you've said where it goes")

    one = try bench(placement: ["home/acme": .leftOut(reason: "Left out")])
    _ = try LeftOut.change(in: one.made.source, adding: [one.acme])
    var refusal = ""
    do { try one.putBack() } catch { refusal = error.localizedDescription }
    check(refusal.contains("home/acme") && refusal.contains("Arrange"), "Put Back can't tell which graph that one goes to, and says where you can")
    let linesAfter = try LeftOut.now(for: one.made.source).lines
    check(linesAfter == [one.acme] && one.place == .leftOut(reason: "Left out"), "so it changes nothing")
    try GraphPlans.save([GraphPlan(id: "h", name: GraphPlans.defaultName, areaIDs: ["home", "work"], isHome: true)], to: one.made.out)
    try one.putBack()
    check(!one.arrangement.placement(of: "home/acme").isLeftOut, "with one graph there's nothing to ask")
}
