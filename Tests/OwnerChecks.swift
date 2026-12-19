import Foundation

// Made-up folders, labels and graphs with a few steps at random, the same ones on every run. After each
// step, whatever it didn't touch is still its graph's, what's in no graph still is, and no backup names
// another graph's project. Called from main.swift. `GRAPHITREE_SETUPS=5000` tries more of them, and
// `GRAPHITREE_FIRST_SETUP` starts further on.

/// Dice that fall the same way every time.
private struct Dice: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    mutating func pick<Item>(_ list: [Item]) -> Item { list[Int(next() % UInt64(list.count))] }
    mutating func chance(_ percent: Int) -> Bool { next() % 100 < percent }
}

func ownerChecks() throws {
    let base = try checkFolder("owners")
    defer { try? FileManager.default.removeItem(at: base) }
    let environment = ProcessInfo.processInfo.environment
    let first = environment["GRAPHITREE_FIRST_SETUP"].flatMap(Int.init) ?? 0, count = environment["GRAPHITREE_SETUPS"].flatMap(Int.init) ?? 120
    var steps = 0, faults: [String] = []
    for number in first ..< first + count {
        // Every third one has its graphs saved as 0.11 did.
        let setUp = try OwnerSetUp(base.appendingPathComponent("setup-\(number)", isDirectory: true), number: number, isOld: number % 3 == 2)
        for _ in 0 ..< 4 where setUp.fault == nil && !setUp.isOneGraph {
            try setUp.step()
            steps += 1
        }
        if let fault = setUp.fault { faults.append("set-up \(number)\n" + setUp.story.joined(separator: "\n") + "\n" + fault) }
        try FileManager.default.removeItem(at: setUp.made.root)
    }
    check(steps > count * 2, "\(steps) steps at random were tried")
    expectEqual(faults.prefix(count > 120 ? 12 : 1).joined(separator: "\n\n"), "", "and a step changed only what it's about (\(faults.count) that didn't)")
}

private final class OwnerSetUp {
    let made: MadeUpRoot
    private(set) var story: [String] = []
    private(set) var fault: String?
    private var dice: Dice
    private var here: Set<String> = []
    private let elsewhere: URL

    private static let groups = ["work", "home", "jobs", "kites", "archive-a", "club"], repos = ["acme", "zoo", "archive-b", "lib"]
    private static let purposes: [FolderPurpose] = [.work, .personal, .archive, .reference, .other]
    /// What says that nobody has put a project in a graph.
    private static let none = "none"

    init(_ root: URL, number: Int, isOld: Bool) throws {
        dice = Dice(state: UInt64(number) &* 7919 &+ 13)
        elsewhere = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-elsewhere")
        made = try MadeUpRoot(root)
        try DataFolder.mark(made.out)
        for folder in ["work", "home"] { try FileManager.default.removeItem(atPath: made.at(folder)) }

        var map = FolderMap(), listed: [String: [String]] = [:]
        let ids = dice.chance(40) ? ["h", "w", "x"] : ["h", "w"]
        for folder in Self.groups + Self.repos {
            let isFixed = folder == "work" || folder == "home"
            guard isFixed || dice.chance(55) else { continue }
            try make(folder)
            let purpose = folder == "work" ? .work : folder == "home" ? .personal : dice.pick(Self.purposes)
            guard isFixed || dice.chance(75) else { continue }
            map.folders.append(FolderLabel(path: folder, purpose: purpose, holdsProjects: Self.groups.contains(folder), isIncluded: folder == "home" || dice.chance(80)))
            if isFixed || dice.chance(70) { listed[folder == "work" ? "w" : folder == "home" ? "h" : dice.pick(ids), default: []].append(folder) }
        }
        if dice.chance(50) { map.folders.shuffle(using: &dice) }
        if dice.chance(30) {
            map.arrangedAreas = [ArrangedArea(id: "area-1", name: dice.pick(["Client", "Work", "Archive"]), purpose: .client)]
            listed[dice.pick(ids), default: []].append("area-1")
        }
        var plans = ids.compactMap { id in listed[id].map { GraphPlan(id: id, name: ["h": "Home", "w": "Work"][id] ?? "Extra", areaIDs: $0, isHome: id == "h") } }
        if dice.chance(50) { plans.reverse() }
        if isOld {
            for index in plans.indices {
                var names = Set<String>()
                let folders = map.folders.filter { label in plans[index].areaIDs.contains(label.path) && (!label.isIncluded || names.insert(label.areaName.lowercased()).inserted) }
                plans[index].areaIDs = folders.map(\.path) + plans[index].areaIDs.filter { $0 == "area-1" }
            }
        }
        let places = plans.flatMap(\.areaIDs).filter { $0 == "area-1" || map.label($0)?.isIncluded == true }
        for folder in here.sorted() where Self.groups.contains(folder) && dice.chance(30) {
            let place = dice.pick(places)
            if place != folder { map.placement["\(folder)/\(folder)1"] = dice.chance(70) ? .area(place) : .leftOut(reason: "Left out", from: place) }
        }
        try FolderFile.save(map, to: made.out)
        try GraphPlans.save(plans, to: made.out)
        if isOld {
            // As the move to Graphitree's own folder does.
            try saveOldGraphs(plans, to: made.out)
            try GraphPlans.save(GraphPlans.load(from: made.out) ?? [], to: made.out)
        }
        // What's switched off or left out has a line in the list, unless it's from before 0.12. So can a
        // folder that only the map or Build left out, and one that's gone.
        var lines = map.folders.filter { !$0.isIncluded }.map(\.path) + map.placement.filter(\.value.isLeftOut).map(\.key)
        lines = lines.sorted().filter { _ in dice.chance(60) } + (here.sorted() + ["home/acme", "jobs/lib"]).filter { $0 != "home" && dice.chance(8) }
        _ = try LeftOut.change(in: made.source, adding: Set(lines).map(LeftOut.whole))
        story.append("left out: \(lines)")
        story.append("graphs: " + plans.map { "\($0.id) \($0.areaIDs)" }.joined(separator: ", "))
        story.append("labels: " + map.folders.map { "\($0.path) \($0.areaName)\($0.isIncluded ? "" : " (off)")" }.joined(separator: ", "))
        story.append("places: \(map.placement.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }), here: \(here.sorted())")
    }

    var isOneGraph: Bool { (GraphPlans.load(from: made.out)?.count ?? 0) < 2 }

    private func make(_ folder: String) throws {
        if Self.repos.contains(folder) { try made.repo(folder) } else { for inside in ["1", "2"] { try made.repo("\(folder)/\(folder)\(inside)") } }
        here.insert(folder)
    }

    private func isThere(_ path: String) -> Bool { FileManager.default.fileExists(atPath: made.at(path)) }

    // MARK: Who has what

    private var opened: Arrangement { made.arrangement(notMine: ["lib"]) }

    private func decisions(_ arrangement: Arrangement) -> DecisionOwners {
        DecisionOwners(arrangement: arrangement, map: FolderFile.load(from: made.out), plans: GraphPlans.load(from: made.out))
    }

    private func owners(_ arrangement: Arrangement) -> [String: String] {
        let owners = decisions(arrangement)
        return Dictionary(uniqueKeysWithValues: arrangement.projects.map { ($0.path, owners.graph(ofProject: $0.path) ?? Self.none) })
    }

    private func leftOut(_ arrangement: Arrangement) -> Set<String> { Set(arrangement.leftOut.map(\.path)) }

    private func main(_ project: String) -> String { ProjectPlaces.mainFolder(of: project) }

    /// The area that says whose a project is, which is none for one that's left out from nowhere.
    private func place(_ project: String, _ arrangement: Arrangement) -> String {
        arrangement.placement[project].map { $0.areaID ?? $0.leftOutFrom ?? Self.none } ?? main(project)
    }

    /// Compares with who had what, and what was `out`. A step says what it may have `touched`, what it may
    /// have left out or put back, and whether one graph can be what's left.
    private func compare(_ before: [String: String], out: Set<String>? = nil, away: String? = nil, mayJoin: Bool = false, renamed: (String) -> String = { $0 }, mayLeaveOut: (String) -> Bool = { _ in false }, touched: (String) -> Bool = { _ in false }) {
        guard fault == nil else { return }
        let now = opened, after = owners(now), outNow = leftOut(now)
        if mayJoin, isOneGraph { return }
        if let out {
            for project in before.keys.sorted() where main(project) != away && !mayLeaveOut(project) && out.contains(project) != outNow.contains(renamed(project)) {
                return fault = "\(project) is \(out.contains(project) ? "back" : "left out")"
            }
        }
        for (project, owner) in before.sorted(by: { $0.key < $1.key }) where main(project) != away && !touched(project) {
            if isOneGraph { return fault = "every graph is one now, with \(project)" }
            if let new = after[renamed(project)], new == owner { continue }
            return fault = "\(project) went from \(owner) to \(after[renamed(project)] ?? "nowhere")"
        }
        guard !isOneGraph else { return }
        for (project, owner) in after.sorted(by: { $0.key < $1.key }) where owner != Self.none && !now.graphs.contains(where: { $0.id == owner }) { return fault = "\(owner) isn't shown, so \(project) is in no backup" }
        for graph in now.graphs {
            guard let bundle = try? BackupContents.build(graphID: graph.id, arrangement: now, outDirectory: made.out) else { return fault = "\(graph.id) has no backup" }
            // A graph keeps the title it has in Arrange, also when it was made for a project that's gone from it.
            let all = text(bundle).replacingOccurrences(of: "\"name\" : \"\(graph.name)\"", with: ""), owners = decisions(now)
            for (project, owner) in after.sorted(by: { $0.key < $1.key }) where owner != graph.id {
                if all.contains("\"\(project)\"") || all.contains("`\(project)`") || (project.contains("/") && all.contains(project)) { return fault = "\(project), which \(owner) has, is in \(graph.id)'s backup" }
            }
            for folder in here.sorted() where owners.graph(ofProject: folder) != graph.id && all.contains("\"path\" : \"\(folder)\"") { return fault = "the label of \(folder) is in \(graph.id)'s backup" }
        }
    }

    // MARK: Steps

    func step() throws {
        try step(Int(dice.next() % 16))
    }

    private func step(_ kind: Int) throws {
        let start = opened, before = owners(start), areas = start.graphs.flatMap { $0.areaIDs.compactMap(start.area) }
        switch kind {
        case 0 ... 2: try arrangeAreas(start, before, areas)
        case 3 ... 4: try arrangeProject(start, before, areas)
        case 5 ... 6: try label(start, before)
        case 7: try leaveOut(start, before)
        case 8 ... 9: try takeAway(before)
        case 10: try newFolder(before)
        case 11: try twoAtOnce(start)
        case 12: try moveSeveral(start, before)
        default: try moveFolder(start, before)
        }
    }

    private func save(_ draft: Arrangement, from start: Arrangement, _ what: String) throws {
        story.append(what)
        try draft.save(from: start, in: made.source)
    }

    private func arrangeAreas(_ start: Arrangement, _ before: [String: String], _ areas: [AreaInfo]) throws {
        guard !areas.isEmpty else { return }
        var draft = start
        let area = dice.pick(areas), names = Set([area.id] + area.labelPaths), from = start.graph(ofArea: area.id), out = leftOut(start)
        // With a new name it's only put in a graph when nothing it's shown with was in one.
        let isFree = area.labelPaths.allSatisfy { start.savedGraph(of: $0) == nil }
        func isIn(_ project: String) -> Bool { names.contains(place(project, start)) }
        switch dice.pick(["name", "name", "purpose", "move", "new", "add", "remove"]) {
        case "name":
            let name = dice.pick(["Work", "Personal", "Archive", "Own", "Reference"])
            draft.renameArea(area.id, to: name)
            try save(draft, from: start, "call \(names) \(name)")
            compare(before, out: out) { before[$0] == Self.none && isFree && isIn($0) }
        case "purpose":
            let purpose = dice.pick(Self.purposes)
            draft.setPurpose(purpose, ofArea: area.id)
            try save(draft, from: start, "make \(names) \(purpose.title)")
            compare(before, out: out)
        case "add":
            _ = draft.addArea(purpose: dice.pick(Self.purposes), toGraph: dice.pick(start.graphs).id, name: dice.pick(["Work", "Personal", "Extra"]))
            try save(draft, from: start, "add an area")
            compare(before, out: out)
        case "remove":
            guard area.isMade else { return }
            draft.removeArea(area.id)
            try save(draft, from: start, "remove \(area.id)")
            compare(before, out: out, mayJoin: from?.areaIDs.count == 1, touched: isIn)
        case let step:
            let target = dice.pick(start.graphs)
            draft.moveArea(area.id, to: step == "new" ? .newGraph : .graph(target.id))
            try save(draft, from: start, "move \(names) to \(step == "new" ? "a new graph" : target.id)")
            // A graph whose last area is moved out goes, or is the graph of the new folders left in it.
            compare(before, out: out, mayJoin: from?.areaIDs.compactMap(start.area).allSatisfy { other in other.id == area.id || (!other.isMade && other.labelPaths.allSatisfy { start.savedGraph(of: $0) == nil }) } ?? true) { project in
                isIn(project) || (before[project] == Self.none && start.area(place(project, start)).flatMap { start.graph(ofArea: $0.id) }?.id == from?.id)
            }
            guard fault == nil, !isOneGraph, step == "move", target.id != from?.id else { return }
            let now = owners(opened)
            for project in before.keys.sorted() where isIn(project) && now[project] != target.id { return fault = "\(project) is \(now[project] ?? "nowhere")'s, not \(target.id)'s" }
        }
    }

    private func arrangeProject(_ start: Arrangement, _ before: [String: String], _ areas: [AreaInfo]) throws {
        guard !areas.isEmpty, !start.projects.isEmpty else { return }
        var draft = start
        let project = dice.pick(start.projects).path, target: Arrangement.Target = dice.pick([.area(dice.pick(areas).id), .area(dice.pick(areas).id), .leftOut, .newGraph])
        guard draft.put([project], in: target) == nil else { return }
        try save(draft, from: start, "put \(project) in \(target)")
        compare(before, out: leftOut(start), mayLeaveOut: { $0 == project }) { $0 == project && target != .leftOut }
        guard fault == nil else { return }
        let now = opened
        if now.placement(of: project).isLeftOut != (target == .leftOut), start.project(project)?.worktreeOf == nil { return fault = "\(project) is\(target == .leftOut ? "n't" : "") left out" }
        if case .area(let id) = target, let its = decisions(now).graph(ofProject: project), its != start.savedGraph(of: start.area(id)?.id ?? id) { fault = "\(project) is \(its)'s" }
    }

    /// Tidy Up changes only the label.
    private func label(_ start: Arrangement, _ before: [String: String]) throws {
        var draft = start
        let index = dice.pick(Array(draft.labels.indices)), purpose = dice.pick(Self.purposes), folder = draft.labels[index].path
        (draft.labels[index].purpose, draft.labels[index].isIncluded) = (purpose, !purpose.isLeftOutByDefault)
        try save(draft, from: start, "label \(folder) \(purpose.title)")
        compare(before, out: leftOut(start), mayLeaveOut: { main($0) == folder }) { before[$0] == Self.none && (main($0) == folder || start.placement[$0].flatMap { $0.areaID ?? $0.leftOutFrom } == folder) }
    }

    /// Saves something while a folder isn't there, as when its disk isn't attached.
    private func takeAway(_ before: [String: String]) throws {
        let folder = dice.pick(here.sorted()), url = URL(fileURLWithPath: made.at(folder))
        guard isThere(folder) else { return }
        try FileManager.default.moveItem(at: url, to: elsewhere)
        let less = opened
        var draft = less, names = Set<String>()
        if let area = less.graphs.flatMap({ $0.areaIDs.compactMap(less.area) }).randomElement(using: &dice), dice.chance(50) {
            names = Set([area.id] + area.labelPaths)
            draft.renameArea(area.id, to: "Own")
        } else if let label = less.labels.first {
            draft.setNote("Mine \(dice.next() % 100)", forFolder: label.path)
        }
        let out = leftOut(less)
        try save(draft, from: less, "without \(folder): " + (names.isEmpty ? "a note" : "call \(names) Own"))
        func isRenamed(_ project: String) -> Bool { before[project] == Self.none && (names.contains(main(project)) || less.placement(of: project).areaID.map(names.contains) == true) }
        compare(before, out: out, away: folder, touched: isRenamed)
        try FileManager.default.moveItem(at: elsewhere, to: url)
        compare(before, touched: isRenamed)
    }

    private func newFolder(_ before: [String: String]) throws {
        if dice.chance(50), let folder = (Self.groups + Self.repos).filter({ !here.contains($0) && !isThere($0) }).randomElement(using: &dice) {
            try make(folder)
            story.append("make \(folder) in Finder")
            compare(before)
            let then = opened, had = owners(then)
            var noted = then
            noted.setNote("Mine.", forFolder: "home")
            try save(noted, from: then, "a note")
            return compare(had)
        }
        let name = dice.pick(["archive", "misc"]), purpose = dice.pick(Self.purposes)
        guard !isThere(name) else { return }
        story.append("New Folder… \(name) \(purpose.title)")
        try FolderMoves.newFolder(name, purpose: purpose, root: made.root.path, outDirectory: made.out)
        try make(name)
        compare(before)
    }

    private func moveFolder(_ start: Arrangement, _ before: [String: String]) throws {
        guard !start.projects.isEmpty else { return }
        let project = dice.pick(start.projects).path, parents = start.labels.filter(\.holdsProjects).map(\.path).filter { $0 != main(project) }
        guard !parents.isEmpty else { return }
        let request = MoveRequest(item: project, newParent: project.contains("/") && dice.chance(30) ? "" : dice.pick(parents)), target = request.target
        guard target != project, !isThere(target) else { return }
        story.append("move \(project) to \(target)")
        let had = decisions(start).graph(ofProject: main(target))
        let out = leftOut(start)
        func isOff(_ path: String) -> Bool { start.labels.first { $0.path == main(path) }?.isIncluded == false }
        _ = try FolderMoves.perform(request, root: made.root.path, outDirectory: made.out, arrangement: start)
        // One that's left out with its folder, or comes into one that's left out, takes what that gives it.
        let follows = isOff(project) || isOff(target)
        compare(before, out: out, renamed: { $0 == project ? target : $0 }, mayLeaveOut: { $0 == project && follows }) { $0 == project && before[$0] == Self.none }
        // One that's in no graph can only join the one of the folder it's moved into.
        if fault == nil, before[project] == Self.none, let new = owners(opened)[target], new != Self.none, new != had || !target.contains("/") { fault = "\(target) was in none and is \(new)'s" }
        guard fault == nil, dice.chance(60) else { return }
        // Sometimes after something else, which stays.
        let hadSteps = story.count
        if dice.chance(50) { try step([0, 3, 4, 5, 7].randomElement(using: &dice) ?? 0) }
        guard fault == nil, !isOneGraph else { return }
        let isAlone = story.count == hadSteps, then = opened, had2 = owners(then), out2 = leftOut(then)
        story.append("undo")
        try FolderMoves.undoLast(root: made.root.path, log: made.out, arrangement: then)
        if isAlone { return compare(before, out: out) }
        func back(_ path: String) -> String { path == target ? project : path }
        let isOffNow = then.labels.contains { !$0.isIncluded && ($0.path == main(target) || $0.path == main(project)) }
        // Back in its folder, it's that one's graph's again, or in none when that graph is gone.
        let now = owners(opened)[project], isGone = GraphPlans.load(from: made.out)?.contains { $0.id == before[project] } == false
        let isBack = now == before[project] || (now == Self.none && isGone)
        // With one graph shown already, the other can have had only this folder.
        compare(had2, out: out2, mayJoin: then.graphs.count < 2, renamed: back, mayLeaveOut: { $0 == target && (follows || isOffNow) }) { $0 == target && (isBack || before[project] == Self.none) }
    }

    /// Tidy Up moves several of the top level into one folder.
    private func moveSeveral(_ start: Arrangement, _ before: [String: String]) throws {
        let parents = start.labels.filter(\.holdsProjects).map(\.path)
        guard let parent = parents.randomElement(using: &dice) else { return }
        let items = start.projects.map(\.path).filter { !$0.contains("/") && $0 != parent && !isThere(parent + "/" + $0) }.shuffled(using: &dice).prefix(3)
        guard items.count > 1 else { return }
        story.append("move \(items.joined(separator: ", ")) into \(parent)")
        let had = decisions(start).graph(ofProject: parent), out = leftOut(start)
        func isOff(_ path: String) -> Bool { start.labels.first { $0.path == path }?.isIncluded == false }
        try FolderMoves.move(Array(items), into: parent, root: made.root.path, log: made.out, arrangement: start)
        compare(before, out: out, renamed: { items.contains($0) ? parent + "/" + $0 : $0 }, mayLeaveOut: { items.contains($0) && (isOff($0) || isOff(parent)) }) { items.contains($0) && before[$0] == Self.none }
        let now = owners(opened)
        for item in items where fault == nil && before[item] == Self.none {
            if let new = now[parent + "/" + item], new != Self.none, new != had { fault = "\(item) was in none and is \(new)'s" }
        }
    }

    /// Two changes in Arrange, saved at once and one by one: what's in a graph is in the same one after.
    private func twoAtOnce(_ start: Arrangement) throws {
        func pick(_ arrangement: Arrangement) -> [(folder: String, change: Int, name: String, graph: String)] {
            let folders = arrangement.labels.filter(\.isIncluded).map(\.path), graphs = arrangement.graphs.map(\.id)
            guard !folders.isEmpty else { return [] }
            return (0 ..< 2).map { _ in (dice.pick(folders), Int(dice.next() % 2), dice.pick(["Work", "Personal", "Archive", "Own"]), dice.pick(graphs)) }
        }
        let changes = pick(start)
        func make(_ change: (folder: String, change: Int, name: String, graph: String), _ draft: inout Arrangement) {
            guard let area = draft.area(change.folder), draft.graphs.contains(where: { $0.id == change.graph }) else { return }
            if change.change == 0 { draft.renameArea(area.id, to: change.name) } else { draft.moveArea(area.id, to: .graph(change.graph)) }
        }
        let copy = made.out.deletingLastPathComponent().appendingPathComponent(".copy")
        try FileManager.default.copyItem(at: made.out, to: copy)
        for change in changes {
            let each = opened
            var draft = each
            make(change, &draft)
            try draft.save(from: each, in: made.source)
        }
        let oneByOne = owners(opened), listed = start.saved.flatMap(\.areaIDs), wasOne = isOneGraph
        try FileManager.default.removeItem(at: made.out)
        try FileManager.default.moveItem(at: copy, to: made.out)
        var draft = start
        for change in changes { make(change, &draft) }
        try save(draft, from: start, "at once: " + changes.map { $0.change == 0 ? "call the area of \($0.folder) \($0.name)" : "move the area of \($0.folder) to \($0.graph)" }.joined(separator: ", "))
        guard !wasOne, !isOneGraph else { return }
        let atOnce = owners(opened)
        for (project, owner) in oneByOne.sorted(by: { $0.key < $1.key }) where listed.contains(place(project, start)) && atOnce[project] != owner {
            return fault = "\(project) is \(atOnce[project] ?? "nowhere")'s, and one by one it's \(owner)'s"
        }
        compare(atOnce)
    }

    /// Leaves something out on the map, or puts it back in Build.
    private func leaveOut(_ start: Arrangement, _ before: [String: String]) throws {
        guard !start.projects.isEmpty else { return }
        let out = leftOut(start)
        let what = dice.chance(50) ? dice.pick(here.sorted()) : dice.pick(start.projects).path, line = LeftOut.whole(what)
        if try LeftOut.now(for: made.source).lines.contains(line) {
            story.append("put back \(what)")
            // It refuses when it can't tell where.
            _ = try? LeftOut.change(in: made.source, removing: [line])
        } else {
            story.append("leave out \(what)")
            _ = try LeftOut.change(in: made.source, adding: [line])
        }
        compare(before, out: out, mayLeaveOut: { $0 == what || main($0) == what })
    }
}
