import Foundation
import GRDB

// Checks for the graph: cleanup decisions, search and outline, scenes, and the
// graphs of single repos. Called from main.swift.

let fileManager = FileManager.default

// MARK: - Two made-up projects in the combined index

let curationSandbox = fileManager.temporaryDirectory.appendingPathComponent("gstudio-\(UUID().uuidString)")

/// What the screens read: work/one and personal/two, as codegraph would give them.
enum MadeUpMap {
    static let root = curationSandbox.appendingPathComponent("projects")
    static let out = root.appendingPathComponent("graphitree-data")
    static let cache = curationSandbox.appendingPathComponent("combined")

    static func id(_ project: String, _ file: String, _ kind: String, _ name: String) -> String {
        ProjectItems.id(project: project, file: file, kind: kind, name: name)
    }
    static let a = id("work/one", "src/a.ts", "function", "a")
    static let loner = id("work/one", "src/b.ts", "function", "loner")

    static func items(_ project: String, _ items: [(kind: String, name: String, file: String)], links: [(String, String, String)], generated: Set<String> = []) -> ProjectItems {
        let ids = Dictionary(uniqueKeysWithValues: items.map { ($0.name, id(project, $0.file, $0.kind, $0.name)) })
        return ProjectItems(
            project: project, files: Set(items.map(\.file)).sorted(),
            items: items.enumerated().map { .init(id: ids[$1.name]!, label: $1.name, kind: $1.kind, file: $1.file, line: $0 + 1, isGenerated: generated.contains($1.file)) },
            links: links.map { .init(source: ids[$0.1]!, target: ids[$0.2]!, relation: $0.0, line: 1) }
        )
    }

    static let one = items("work/one", [
        ("function", "a", "src/a.ts"), ("function", "b", "src/b.ts"), ("function", "c", "src/b.ts"), ("function", "loner", "src/b.ts"),
        ("class", "User", "src/generated/User.ts"), ("class", "Query", "src/api/client.ts"),
    ], links: [("calls", "a", "b"), ("imports", "a", "User"), ("calls", "c", "Query")], generated: ["src/api/client.ts"])
    static let two = items("personal/two", [("class", "Json", "src/json.ts"), ("function", "other", "src/other.ts")], links: [("calls", "other", "Json")])

    static let source = GraphSource(outDirectory: out)
    static func index() throws -> GraphIndex { try .openCombined(source: source, cacheDirectory: cache) }
}

/// Opens it, filling it first if it's empty.
func openCuration() throws -> Workspace {
    let index = try MadeUpMap.index()
    if try index.projectStatuses().isEmpty {
        for path in ["work/one/src/a.ts", "work/one/src/b.ts", "personal/two/src/json.ts"] {
            let url = MadeUpMap.root.appendingPathComponent(path)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        try DataFolder.create(in: MadeUpMap.root)
        for project in [MadeUpMap.one, MadeUpMap.two] { try index.store(project, stamp: "first", at: anOldDate, rules: RuleSet(entries: [])) }
    }
    return try Workspace(source: MadeUpMap.source, cacheDirectory: MadeUpMap.cache)
}

func curationChecks() throws {
    expectEqual(Detector.allCases, [.generated, .duplicates], "Graph health keeps two checks")
    let workspace = try openCuration()
    var snapshot = try workspace.snapshot()
    check(!snapshot.canUndo, "nothing to undo at first")
    expectEqual(snapshot.projects.map(\.project), ["personal/two", "work/one"], "the screens know each project and how its last refresh went")
    expectEqual(snapshot.findings[.generated]?.map(\.location).sorted(), ["work/one/src/api/client.ts", "work/one/src/generated/"], "generated code is found from codegraph's own mark, or your paths")
    expectEqual(snapshot.overview.nodes, 8, "every item is counted")

    // Hide a generated folder through the path rule.
    let folder = snapshot.findings[.generated]!.first { $0.location.hasSuffix("/") }!
    snapshot = try workspace.perform([folder.removal])
    expectEqual(snapshot.overview.hiddenNodes, 1, "what's in it is hidden")
    expectEqual(snapshot.overview.noiseNodes, 1, "hidden noise stops counting")
    expectEqual(snapshot.overview.removedEdges, 1, "with the links to it")
    expectEqual(snapshot.count(.generated), 1, "and it leaves the queue")
    expectEqual(snapshot.rules.first?.affects, "1 item", "rule reports its effect")
    check(snapshot.canUndo, "can undo after a decision")

    // Keep is remembered across a reopen.
    let kept = snapshot.findings[.generated]![0]
    snapshot = try workspace.perform([.keep(findingID: kept.id, note: kept.title)])
    expectEqual(snapshot.count(.generated), 0, "kept finding leaves the queue")
    expectEqual([snapshot.overview.hiddenNodes, snapshot.overview.noiseNodes], [1, 1], "keeping doesn't hide it, so it still counts")

    let reopened = try openCuration()
    var reopenedSnapshot = try reopened.snapshot()
    expectEqual(reopenedSnapshot.count(.generated), 0, "keep survives reopening")
    expectEqual(reopenedSnapshot.overview.hiddenNodes, 1, "hide survives reopening")
    expectEqual(reopenedSnapshot.rules.count, 2, "rules survive reopening")

    // Undo restores nodes and links.
    reopenedSnapshot = try reopened.undoLastBatch()
    expectEqual(reopenedSnapshot.rules.count, 1, "undo removes the last batch")
    reopenedSnapshot = try reopened.undoLastBatch()
    expectEqual(reopenedSnapshot.rules.count, 0, "everything undone")
    expectEqual(reopenedSnapshot.overview.hiddenNodes, 0, "undo restores nodes")
    expectEqual(reopenedSnapshot.overview.removedEdges, 0, "undo restores links")
    check(!reopenedSnapshot.canUndo, "nothing left to undo")

    // The log only grows.
    let logURL = MadeUpMap.out.appendingPathComponent("curation.jsonl")
    let logText = try String(contentsOf: logURL, encoding: .utf8)
    expectEqual(logText.split(separator: "\n").count, 4, "undo appends instead of rewriting")

    // Damage tolerance.
    let torn = curationSandbox.appendingPathComponent("torn.jsonl")
    try (logText + "{ this is torn").write(to: torn, atomically: true, encoding: .utf8)
    var damaged = try CurationLog(url: torn)
    expectEqual(damaged.unreadableLines, 1, "torn line is reported")
    expectEqual(damaged.entries.count, 4, "good lines still load")
    try damaged.append(damaged.entries(for: [.hideNode(id: MadeUpMap.loner, label: "loner")]))
    let reread = try CurationLog(url: torn)
    expectEqual(reread.entries.count, 5, "append after a torn line stays on its own line")
    var future = reread.entries[0]
    future.op = "merge_nodes"
    future.id = "r99"
    check(RuleSet(entries: [future]).active.isEmpty, "unknown ops are ignored, not applied")

    // MARK: The same files in two projects

    let twinRoot = curationSandbox.appendingPathComponent("twins")
    let twinSource = GraphSource(outDirectory: try { try fileManager.createDirectory(at: twinRoot.appendingPathComponent("work/app"), withIntermediateDirectories: true); return try DataFolder.create(in: twinRoot) }())
    let twins = try GraphIndex.openCombined(source: twinSource, cacheDirectory: MadeUpMap.cache)
    for project in ["work/app", "work/app-old"] {
        let items = (1...20).map { (kind: "function", name: "f\($0)", file: "src/f\($0).ts") }
        try twins.store(MadeUpMap.items(project, items, links: []), stamp: "first", at: anOldDate, rules: RuleSet(entries: []))
    }
    let twinWorkspace = try Workspace(source: twinSource, cacheDirectory: MadeUpMap.cache)
    expectEqual(try twinWorkspace.scene(at: .projects, showHidden: false).colouredBy, "Coloured by project", "projects all in one area are each coloured on their own")
    let twin = try twinWorkspace.snapshot()
    expectEqual(twin.findings[.duplicates]?.map(\.title), ["work/app-old"], "the same files under two projects are found, and the copy that's gone from the Mac is the one to hide")

    // MARK: Search and outline

    let browseWorkspace = try openCuration()
    expectEqual(try browseWorkspace.search("loner").first?.title, "loner", "search finds a label")
    expectEqual(try browseWorkspace.search("jso").first?.title, "Json", "search matches part of a label")
    let pathHits = try browseWorkspace.search("src/generated")
    check(pathHits.contains { $0.title == "User" }, "search finds a path")
    let shortHits = try browseWorkspace.search("a")
    check(shortHits.contains { $0.title == "a" }, "search handles very short terms")
    expectEqual(try browseWorkspace.search("zzzz nothing").count, 0, "unmatched search is empty")
    check((try? browseWorkspace.search("quo\"te")) != nil, "quotes in a search don't break it")
    let projectsOutline = try browseWorkspace.outlineChildren(of: nil)
    check(projectsOutline.contains { $0.title == "work/one" }, "outline starts with projects")
    let aDetail = try browseWorkspace.nodeDetail(id: MadeUpMap.a)
    expectEqual(aDetail?.neighbours.map(\.label).sorted(), ["User", "b"], "inspector lists neighbours")
    expectEqual(aDetail?.absolutePath, MadeUpMap.root.appendingPathComponent("work/one/src/a.ts").path, "inspector resolves the file")
    expectEqual(try browseWorkspace.nodeDetail(id: MadeUpMap.id("personal/two", "src/other.ts", "function", "other"))?.absolutePath, nil, "a file that's gone since has no path to open")
    expectEqual(EditorLink.line(from: "L153"), 153, "location parses to a line")
    expectEqual(EditorLink.line(from: nil), nil, "no location, no line")
    expectEqual(EditorLink.vscodeURL(path: "/a/[id]/b c.ts", line: 3)?.absoluteString, "vscode://file/a/%5Bid%5D/b%20c.ts:3", "editor link encodes the path")

    // MARK: Asking in the app

    let asking = try GraphIndex.openCombined(source: browseWorkspace.source, cacheDirectory: MadeUpMap.cache)
    let asked = try asking.searchItems("where is json read", in: ["personal/two", "work/one"])
    expectEqual(asked.map(\.label), ["Json"], "a question finds what has its words in its name")
    expectEqual(GraphScene.answer(question: "where is json read", items: asked).nodes.filter { $0.ring == 1 }.map(\.label), ["personal/two"], "and is drawn by project")
    expectEqual(try asking.searchItems("how is it", in: ["personal/two", "work/one"]).count, 0, "a question with no words of its own finds nothing")
}

func graphSceneChecks() throws {
    try folderMapChecks()

    let sceneWorkspace = try openCuration()
    expectEqual(try sceneWorkspace.rootLevel(), .projects, "machine-wide graph starts at projects")
    let projectScene = try sceneWorkspace.scene(at: .projects, showHidden: false)
    expectEqual(projectScene.nodes.map(\.id), ["work/one", "personal/two"], "the map starts with the projects, biggest first")
    expectEqual(projectScene.edges.count, 0, "no lines between projects")
    expectEqual(projectScene.groups.first { $0.label == "Personal" }?.slot, 0, "personal projects keep the first colour")
    expectEqual(projectScene.groups.first { $0.label == "Work" }?.slot, 1, "work projects keep the second colour")
    expectEqual(projectScene.colouredBy, "Coloured by area", "and the legend says projects are coloured by area")
    expectEqual(projectScene.nodes.first { $0.id == "work/one" }?.noise, 2, "projects report their generated nodes")
    expectEqual(projectScene.nodes.first { $0.id == "personal/two" }?.noise, nil, "projects without generated nodes report none")

    let shopMap = try MadeUpShop.open()
    let shopLevels: [SceneLevel] = [.folders(project: "work/shop"), .files(project: "work/shop", folder: "src/cart"), .symbols(project: "work/shop", folder: "src/cart", path: MadeUpShop.cart)]
    let shopLines = try shopLevels.flatMap { level in [try shopMap.scene(at: level, showHidden: false), try shopMap.ringScene(at: level, showHidden: false)] }.map { $0.edges.filter { $0.tree != true }.map { [$0.source, $0.target] } }
    func ends(_ line: [String]) -> String { line.sorted().joined(separator: " ") }
    check(shopLines.contains { $0.count > 2 } && shopLines.allSatisfy { $0.map(ends) == $0.map(ends).sorted() }, "a scene's lines are always in the same order, so a refresh that changed nothing there leaves the picture alone")

    let smaller = GraphScene(nodes: [], edges: [], groups: [SceneGroup(id: 0, label: "Classes", count: 9, slot: 0), SceneGroup(id: 1, label: "Functions", count: 4, slot: 1)], omittedNodes: 0)
    let grown = GraphScene(nodes: [], edges: [], groups: [SceneGroup(id: 0, label: "Functions", count: 12, slot: 0), SceneGroup(id: 1, label: "Classes", count: 9, slot: 1)], omittedNodes: 0)
    expectEqual([grown.group(0, from: smaller), grown.group(nil, from: smaller), GraphScene(nodes: [], edges: [], groups: [], omittedNodes: 0).group(0, from: smaller)], [1, nil, nil], "a group you picked stays picked when a refresh makes another one bigger")

    // Review mode: one finding at a time, drawn as a constellation.
    let reviewFindings = try sceneWorkspace.snapshot().findings
    if let generatedFinding = reviewFindings[.generated]?.first {
        let generatedScene = try sceneWorkspace.reviewScene(for: generatedFinding)
        expectEqual(generatedScene.nodes.first { $0.ring == 0 }?.noise, generatedFinding.count, "a generated finding is all noise")
        check(generatedScene.nodes.contains { $0.ring == 1 }, "a generated finding shows what it covers")
    } else {
        check(false, "the fixture has a generated finding to review")
    }

    let ordered = ReviewQueue.ordered(try openCuration().snapshot().findings[.generated] ?? [])
    check(zip(ordered, ordered.dropFirst()).allSatisfy { $0.count >= $1.count }, "review starts with the biggest finding")
    if let last = ordered.last, ordered.count >= 2 {
        expectEqual(ReviewQueue.neighbour(of: last.id, in: ordered)?.id, ordered[ordered.count - 2].id, "after the last finding, review steps back")
        expectEqual(ReviewQueue.neighbour(of: ordered[0].id, in: ordered)?.id, ordered[1].id, "otherwise review moves forward")
    }
    expectEqual(ReviewQueue.neighbour(of: "only", in: []), nil, "an empty queue has nothing next")

    check(FuzzyMatch.score("rv gen", in: "Review Generated Code") != nil, "fuzzy match skips letters")
    expectEqual(FuzzyMatch.score("xyz", in: "Rules"), nil, "fuzzy match needs every letter in order")
    let about = "Limits, calls and cost for your AI tools"
    check(FuzzyMatch.score("limits", title: "Usage", about: about) != nil && FuzzyMatch.score("AI cost", title: "Usage", about: about) != nil, "a command is found by the words in what it does")
    check(FuzzyMatch.score("lim", title: "Usage", about: about) != nil, "from the start of one")
    for query in ["imits", "limits zebra", "l", ""] where query != "" { expectEqual(FuzzyMatch.score(query, title: "Usage", about: about), nil, "but not by \(query)") }
    check((FuzzyMatch.score("cost", title: "Usage", about: about) ?? 0) < (FuzzyMatch.score("cost", title: "Undo the Cost Rule of a Very Long Name", about: "") ?? 0), "and one with the word in its name comes first")
    expectEqual(FuzzyMatch.score("usage", title: "Usage", about: about), FuzzyMatch.score("usage", in: "Usage"), "a name still counts as it did")
    expectEqual(UndoTarget.now(isEditingText: true, hasPanel: true, canUndoDecision: true), .text, "while text is being edited, undo is for the text and nothing else")
    expectEqual(UndoTarget.now(isEditingText: false, hasPanel: true, canUndoDecision: true), .panel, "then for the open panel")
    expectEqual(UndoTarget.now(isEditingText: false, hasPanel: false, canUndoDecision: true), .decision, "then for the last decision")
    expectEqual(UndoTarget.now(isEditingText: false, hasPanel: false, canUndoDecision: false), .nothing, "or for nothing")
    expectEqual(FuzzyMatch.score("odys", in: "work/rawdata-sync-starter"), nil, "letters scattered across words don't match")
    check((FuzzyMatch.score("odys", in: "personal/odyssey") ?? 0) > (FuzzyMatch.score("odys", in: "Switch to personal/odyssey") ?? 0), "the shorter name wins an equal match")
    check((FuzzyMatch.score("rul", in: "Rules") ?? 0) > (FuzzyMatch.score("rul", in: "Undo Last Rule") ?? 0), "a prefix match ranks first")
    check((FuzzyMatch.score("gc", in: "Generated Code") ?? 0) > (FuzzyMatch.score("gc", in: "Config Keys Changes") ?? 0), "word starts rank higher")

    let sizes = try sceneWorkspace.projectSizes()
    let sizeCounts: [Int] = sizes.map { $0.nodes }
    check(!sizes.isEmpty && sizeCounts == sizeCounts.sorted(by: >), "projects come largest first")

    // Areas group by where things live, independently of colour groups.
    expectEqual(projectScene.nodes.first { $0.id == "work/one" }?.area, "Work", "projects sit in their owner's area")

    // Rings view data.
    let ringProjects = try sceneWorkspace.ringScene(at: .projects, showHidden: false)
    let centre = ringProjects.nodes.first { $0.id == GraphScene.ringCenterID }
    expectEqual(centre?.ring, 0, "rings have a centre")
    expectEqual(centre?.label, "Projects", "the centre is the current level")
    expectEqual(ringProjects.nodes.filter { $0.ring == 1 }.map(\.id).sorted(), ["personal/two", "work/one"], "ring one is the current level's items")
    let ringTwo = ringProjects.nodes.filter { $0.ring == 2 }
    expectEqual(ringTwo.map { "\($0.parent ?? "") \($0.label) \($0.value)" }.sorted(), ["personal/two src 2", "work/one src 4", "work/one src/api 1", "work/one src/generated 1"], "ring two holds each project's folders, with their sizes")
    check(ringTwo.allSatisfy { node in ringProjects.nodes.first { $0.id == node.parent }?.group == node.group }, "children share their parent's colour group")
    expectEqual(GraphScene.ringChild(ringTwo[0].id)?.parent, ringTwo[0].parent, "ring-two IDs carry their parent")
    expectEqual(ringProjects.edges.filter { $0.tree == true }.count, ringProjects.nodes.count - 1, "every ring node has one tree line inward")
    expectEqual(ringProjects.edges.filter { $0.tree != true }.count, projectScene.edges.count, "real links are kept alongside tree lines")
    let ringLimited = try sceneWorkspace.ringScene(at: .projects, showHidden: false, nodeLimit: 4)
    expectEqual(ringLimited.nodes.count, 4, "rings respect the node limit")
    expectEqual(ringLimited.omittedNodes, ringProjects.nodes.count - 4, "rings report what they left out")
    let ringCounts = Dictionary(grouping: ringProjects.nodes.filter { $0.ring == 2 }, by: \.parent).mapValues(\.count)
    check(ringCounts.values.allSatisfy { $0 <= GraphScene.ringChildLimit }, "no item shows more than the ring child limit")
    check(ringProjects.nodes.filter { $0.ring == 1 }.count <= GraphScene.ringItemLimit, "the first ring stays under its limit")
    let oddID = GraphScene.ringChildID(parent: "work/one/src/[id]/a.ts", child: "x:y")
    expectEqual(GraphScene.ringChild(oddID)?.child, "x:y", "ring IDs survive paths with odd characters")
    check(GraphScene.ringChild("work/one") == nil, "ordinary IDs aren't ring children")
}

/// work/shop and home/notes, read from made-up codegraph databases, as a refresh fills the map.
enum MadeUpShop {
    static let cart = "work/shop/src/cart/cart.ts"
    static let add = "work/shop|src/cart/cart.ts|method|Cart::add"

    static func open() throws -> Workspace {
        let root = curationSandbox.appendingPathComponent("shop")
        let source = GraphSource(outDirectory: try DataFolder.create(in: root))
        let index = try GraphIndex.openCombined(source: source, cacheDirectory: MadeUpMap.cache)
        let shop = MadeUpCode(
            files: ["main.ts", "src/cart/cart.ts", "src/cart/tax/rates/vat.ts", "src/pay/api.ts", "src/pay/checkout.ts"],
            items: [
                ("class", "Cart", "src/cart/cart.ts", 3), ("method", "Cart::add", "src/cart/cart.ts", 12), ("method", "Cart::total", "src/cart/cart.ts", 20),
                ("enum_member", "lowRate", "src/cart/tax/rates/vat.ts", 2),
                ("interface", "ApiOrder", "src/pay/api.ts", 1), ("function", "submitOrder", "src/pay/checkout.ts", 8),
            ],
            links: [
                ("imports", "main.ts", "src/pay/checkout.ts", 1), ("imports", "src/pay/checkout.ts", "main.ts", 2),
                ("imports", "src/pay/checkout.ts", "src/cart/cart.ts", 1), ("calls", "submitOrder", "Cart::add", 9),
                ("calls", "Cart::total", "lowRate", 21),
            ],
            generated: ["src/pay/api.ts"]
        )
        let notes = MadeUpCode(files: ["src/price.ts"], items: [("function", "formatPrice", "src/price.ts", 4)], links: [])
        for (project, code) in [("work/shop", shop), ("home/notes", notes)] {
            let folder = root.appendingPathComponent(project)
            try writeMadeUpDatabase(code, in: folder)
            try index.store(try ProjectDatabase(folder: folder).items(project: project), stamp: "first", at: anOldDate, rules: RuleSet(entries: []))
        }
        return try Workspace(source: source, cacheDirectory: MadeUpMap.cache)
    }
}

/// The levels inside a project: its folders, a folder's files and a file's items.
func folderMapChecks() throws {
    let shop = try MadeUpShop.open()
    let foldersLevel = SceneLevel.folders(project: "work/shop")
    let cartLevel = SceneLevel.files(project: "work/shop", folder: "src/cart")
    let cartFileLevel = SceneLevel.symbols(project: "work/shop", folder: "src/cart", path: MadeUpShop.cart)
    /// Each line by its ends, in either order, with how many links it stands for.
    func lines(_ scene: GraphScene) -> [String] {
        scene.edges.filter { $0.tree != true }.map { [$0.source, $0.target].sorted().joined(separator: " and ") + ": \($0.weight)" }.sorted()
    }

    // MARK: A project's folders

    let folders = try shop.scene(at: foldersLevel, showHidden: false)
    expectEqual(folders.nodes.map(\.label), ["src/cart", "src/pay", "Top level"], "a project opens on its folders, biggest first, with Top level for files in none")
    expectEqual(folders.nodes.map(\.value), [6, 4, 1], "a folder's size is everything in it, deeper folders too")
    expectEqual(folders.nodes.map(\.noise), [nil, 2, nil], "and it says how much of that is generated")
    expectEqual(lines(folders), ["Top level and src/pay: 2", "src/cart and src/pay: 2"], "lines between folders are the links between their files, one line for both ways")
    expectEqual(folders.nodes.map(\.area), ["src", "src", "Top level"], "Areas puts folders together by the main folder they're in")
    expectEqual(Set(folders.nodes.map(\.group)).count, 3, "each folder has a colour of its own in the legend")

    // MARK: A folder's files

    let cart = try shop.scene(at: cartLevel, showHidden: false)
    expectEqual(cart.nodes.map(\.label), ["cart.ts", "vat.ts"], "a folder opens on its files, deeper ones too")
    expectEqual(lines(cart), ["\(MadeUpShop.cart) and work/shop/src/cart/tax/rates/vat.ts: 1"], "with the links between them")
    expectEqual(cart.nodes.map(\.area), ["src/cart", "src/cart/tax/rates"], "Areas splits them by the folder each is really in")
    expectEqual(cart.groups.map(\.label), ["src/cart", "src/cart/tax/rates"], "and so do the colours")
    let loose = try shop.scene(at: .files(project: "work/shop", folder: "Top level"), showHidden: false)
    expectEqual(loose.nodes.map { "\($0.label) in \($0.area ?? "")" }, ["main.ts in Top level"], "Top level opens on the files in no folder")

    // MARK: A file's items

    let items = try shop.scene(at: cartFileLevel, showHidden: false)
    expectEqual(items.nodes.map(\.label).sorted(), ["Cart", "add", "cart.ts", "total"], "a file opens on what's in it")
    expectEqual(items.edges.count, 3, "with the links inside the file, and not the ones that leave it")
    func group(_ label: String) -> String? {
        items.nodes.first { $0.label == label }.flatMap { node in items.groups.first { $0.id == node.group }?.label }
    }
    expectEqual([group("Cart"), group("add"), group("total")], ["Class", "Method", "Method"], "items are coloured by what kind of thing they are")
    expectEqual(items.nodes.first { $0.label == "add" }?.area, "Method", "and Areas splits them the same way")
    let rates = try shop.scene(at: .symbols(project: "work/shop", folder: "src/cart", path: "work/shop/src/cart/tax/rates/vat.ts"), showHidden: false)
    expectEqual(rates.groups.map(\.label).sorted(), ["Enum member", "File"], "a kind is written in plain words")
    let api = try shop.scene(at: .symbols(project: "work/shop", folder: "src/pay", path: "work/shop/src/pay/api.ts"), showHidden: false)
    check(api.nodes.count == 2 && api.nodes.allSatisfy { $0.noise == $0.value }, "everything in a generated file is marked as that")
    check(items.nodes.allSatisfy { $0.noise == nil }, "and nothing in one of your own")

    let limited = try shop.scene(at: cartFileLevel, showHidden: false, nodeLimit: 3)
    expectEqual([limited.nodes.count, limited.omittedNodes], [3, 1], "a level draws as many as it's allowed, and says how many it left out")

    // MARK: Going up and down

    expectEqual(shop.childLevel(of: .projects, nodeID: "work/shop"), foldersLevel, "one step in from a project")
    expectEqual(shop.childLevel(of: foldersLevel, nodeID: "src/cart"), cartLevel, "one step in from a folder")
    expectEqual(shop.childLevel(of: cartLevel, nodeID: MadeUpShop.cart), cartFileLevel, "one step in from a file")
    expectEqual(shop.childLevel(of: cartFileLevel, nodeID: MadeUpShop.add), nil, "and an item is the last step")
    expectEqual(try [.projects, foldersLevel, cartLevel, cartFileLevel].map { try shop.title(of: $0) }, ["Projects", "work/shop", "src/cart", "cart.ts"], "each level is named after what you opened")
    expectEqual(try shop.location(ofNode: MadeUpShop.add), NodeLocation(levels: [.projects, foldersLevel, cartLevel, cartFileLevel], isHidden: false), "an item is reached through its project, folder and file")
    expectEqual(try shop.location(ofNode: "work/shop|gone.ts|function|gone"), nil, "an item that's gone is nowhere")

    // MARK: Rings

    func outer(_ scene: GraphScene) -> [String] {
        scene.nodes.filter { $0.ring == 2 }.map { "\($0.label) in \($0.parent.map { ($0 as NSString).lastPathComponent } ?? "")" }.sorted()
    }
    let ringFolders = try shop.ringScene(at: foldersLevel, showHidden: false)
    expectEqual(outer(ringFolders), ["api.ts in pay", "cart.ts in cart", "checkout.ts in pay", "main.ts in Top level", "vat.ts in cart"], "Rings draws a project's folders with their files outside")
    expectEqual(ringFolders.nodes.first?.label, "work/shop", "around the project")
    expectEqual(lines(ringFolders), lines(folders), "and keeps the links between folders")
    expectEqual(outer(try shop.ringScene(at: cartLevel, showHidden: false)), ["Cart in cart.ts", "add in cart.ts", "cart.ts in cart.ts", "lowRate in vat.ts", "total in cart.ts", "vat.ts in vat.ts"], "a folder's files have their items outside")
    expectEqual(outer(try shop.ringScene(at: cartFileLevel, showHidden: false)), [], "and a file's items have nothing outside")
    let vat = ringFolders.nodes.first { $0.label == "vat.ts" }.flatMap { GraphScene.ringChild($0.id) }
    let vatLevel = vat.flatMap { ring in shop.childLevel(of: foldersLevel, nodeID: ring.parent).flatMap { shop.childLevel(of: $0, nodeID: ring.child) } }
    expectEqual(vatLevel, .symbols(project: "work/shop", folder: "src/cart", path: "work/shop/src/cart/tax/rates/vat.ts"), "opening something on the outer ring goes through what it's behind")

    // MARK: In words

    let all = try shop.scene(at: .projects, showHidden: false)
    expectEqual([folders.colouredBy, cart.colouredBy, items.colouredBy], ["Coloured by folder", "Coloured by folder", "Coloured by kind"], "the legend says what the colours stand for")
    expectEqual(all.summary(at: .projects), "2 projects. Double-click one to open it.", "the map says what it shows")
    expectEqual(folders.summary(at: foldersLevel), "3 folders, joined by 2 lines. Double-click one to open it.", "with the lines between them")
    expectEqual(ringFolders.summary(at: foldersLevel), folders.summary(at: foldersLevel), "Rings counts the same folders and lines, not what's around them")
    expectEqual(cart.summary(at: cartLevel), "2 files, joined by 1 line. Double-click one to open it.", "one line is one line")
    expectEqual(loose.summary(at: .files(project: "work/shop", folder: "Top level")), "1 file. Double-click to open it.", "and one file one file")
    expectEqual(items.summary(at: cartFileLevel), "4 items, joined by 3 lines.", "an item doesn't open")
    expectEqual(limited.summary(at: cartFileLevel).hasSuffix("1 smaller one isn't drawn."), true, "what's left out is said")

    // MARK: What you've hidden

    _ = try shop.perform([.hideNode(id: MadeUpShop.add, label: "add"), .hidePath(glob: "work/shop/src/pay/**", note: "pay")])
    expectEqual(try shop.scene(at: foldersLevel, showHidden: false).nodes.map { "\($0.label) \($0.value)" }, ["src/cart 5", "Top level 1"], "a folder that's all hidden isn't drawn, and hidden items aren't counted")
    expectEqual(try shop.scene(at: foldersLevel, showHidden: true).nodes.filter(\.ghost).map(\.label), ["src/pay"], "until you ask for hidden ones, which are greyed out")
    expectEqual(try shop.scene(at: foldersLevel, showHidden: false).edges.count, 0, "its links go with it")
    expectEqual(try shop.scene(at: cartFileLevel, showHidden: false).nodes.map(\.label).sorted(), ["Cart", "cart.ts", "total"], "a hidden item isn't drawn in its file")
    expectEqual(try shop.scene(at: cartFileLevel, showHidden: true).nodes.filter(\.ghost).map(\.label), ["add"], "until you ask for it")
    expectEqual(outer(try shop.ringScene(at: foldersLevel, showHidden: false)), ["cart.ts in cart", "main.ts in Top level", "vat.ts in cart"], "Rings leaves them out too")
    expectEqual(try shop.location(ofNode: MadeUpShop.add)?.isHidden, true, "going straight to a hidden item says it's hidden")
    _ = try shop.undoLastBatch()

    let total = MadeUpShop.add.replacingOccurrences(of: "::add", with: "::total")
    _ = try shop.perform([.hideNode(id: MadeUpShop.add, label: "add"), .hideNode(id: total, label: "total")])
    expectEqual(lines(try shop.scene(at: foldersLevel, showHidden: false)), ["Top level and src/pay: 2", "src/cart and src/pay: 1"], "a hidden item's links don't count towards the line between two folders")
    expectEqual(lines(try shop.scene(at: foldersLevel, showHidden: true)), lines(folders), "until you ask for hidden ones")
    expectEqual(lines(try shop.scene(at: cartLevel, showHidden: false)), [], "and two files joined only by a hidden item aren't joined")
    expectEqual(lines(try shop.scene(at: cartLevel, showHidden: true)), lines(cart), "until you ask for those")
    _ = try shop.undoLastBatch()

    _ = try shop.perform([.hidePath(glob: "work/shop/src/cart/tax/**", note: "tax")])
    expectEqual(outer(try shop.ringScene(at: foldersLevel, showHidden: false)).filter { $0.hasSuffix("in cart") }, ["cart.ts in cart"], "Rings leaves out a hidden file in a folder that isn't hidden")
    expectEqual(outer(try shop.ringScene(at: foldersLevel, showHidden: true)).filter { $0.hasSuffix("in cart") }, ["cart.ts in cart", "vat.ts in cart"], "until you ask for it")
    _ = try shop.undoLastBatch()
    try browseFolderChecks(shop)
}

/// Browse has the same levels as the map, and each of its rows can be shown there.
func browseFolderChecks(_ shop: Workspace) throws {
    let projects = try shop.outlineChildren(of: nil)
    expectEqual(projects.map { "\($0.title) \($0.count)" }, ["work/shop 11", "home/notes 2"], "Browse starts with the projects, biggest first")
    let folders = try shop.outlineChildren(of: projects[0])
    expectEqual(folders.map { "\($0.title) \($0.count)" }, ["src/cart 6", "src/pay 4", "Top level 1"], "a project opens on the same folders as on the map")
    let files = try shop.outlineChildren(of: folders[0])
    expectEqual(files.map(\.title), ["cart.ts", "vat.ts"], "a folder opens on its files")
    expectEqual(files.map(\.subtitle), [MadeUpShop.cart, "work/shop/src/cart/tax/rates/vat.ts"], "with where each one is")
    let items = try shop.outlineChildren(of: files[0])
    expectEqual(items.map(\.title), ["Cart", "add", "cart.ts", "total"], "a file opens on its items, the busiest first")
    expectEqual(try shop.outlineChildren(of: items[0]).count, 0, "and an item has nothing under it")
    if case .symbol(let id, _, let location) = items[1].kind {
        expectEqual([EditorLink.line(from: location), EditorLink.line(from: try shop.nodeDetail(id: id)?.location)], [12, 12], "an item still opens at its line")
    } else {
        check(false, "a file's rows are items")
    }
    let rows = projects + folders + files + items
    expectEqual(Set(rows.map(\.id)).count, rows.count, "no two rows are taken for each other")
    expectEqual([folders[0], folders[2], items[0]].map(\.countLine), ["6 items", "1 item", "3 links"], "a row says how much is in it")

    _ = try shop.perform([.hidePath(glob: "work/shop/src/pay/**", note: "pay")])
    let withHidden = try shop.outlineChildren(of: projects[0])
    expectEqual(withHidden.filter(\.isHidden).map(\.title), ["src/pay"], "Browse still lists a folder you've hidden, as hidden")
    expectEqual(withHidden.map(\.countLine), ["6 items", "4 items, 4 hidden", "1 item"], "and how much of it is")
    _ = try shop.undoLastBatch()

    // MARK: From Browse to the map

    let all = SceneLevel.projects, inShop = SceneLevel.folders(project: "work/shop"), inCart = SceneLevel.files(project: "work/shop", folder: "src/cart")
    expectEqual(projects[0].kind.mapPlace(under: all), MapPlace(levels: [all], target: "work/shop"), "a project is shown among the projects")
    expectEqual(folders[0].kind.mapPlace(under: all), MapPlace(levels: [all, inShop], target: "src/cart"), "a folder in its project")
    expectEqual(files[0].kind.mapPlace(under: all), MapPlace(levels: [all, inShop, inCart], target: MadeUpShop.cart), "a file in its folder")
    expectEqual(items[0].kind.mapPlace(under: all), nil, "an item is looked up by its id instead")
    expectEqual(projects[0].kind.mapPlace(under: inShop), MapPlace(levels: [inShop], target: nil), "a map of one project has no list of projects to show it in")
    expectEqual(files[0].kind.mapPlace(under: inShop), MapPlace(levels: [inShop, inCart], target: MadeUpShop.cart), "so its folders and files start there")
    for row in projects + folders + files {
        guard let place = row.kind.mapPlace(under: all), let level = place.levels.last else { continue }
        let drawn = try shop.scene(at: level, showHidden: false).nodes.map(\.id)
        check(place.target.map(drawn.contains) ?? false, "\(row.title) is drawn where Browse says it is")
    }
}

func orphanedRuleChecks() throws {
    let workspace = try openCuration()
    var snapshot = try workspace.perform([
        .hideNode(id: "shop_gone_oldthing", label: "oldThing()"),
        .hidePath(glob: "work/nowhere/**", note: "gone"),
        .keep(findingID: "generated:work/one/src/gone/", note: "gone/"),
        .hideNode(id: MadeUpMap.loner, label: "loner"),
    ])
    let index = try MadeUpMap.index()
    expectEqual(snapshot.rules.filter(\.isOrphaned).count, 0, "before every project has been read, no decision is said to match nothing")
    try index.markAllRead(since: .now.addingTimeInterval(-60))
    expectEqual(try workspace.snapshot().rules.filter(\.isOrphaned).count, 0, "nor one that's newer than that")
    try index.markAllRead(since: .now.addingTimeInterval(60))
    snapshot = try workspace.snapshot()
    check(snapshot.rules.contains { $0.isOrphaned && $0.summary.contains("oldThing") }, "a decision whose item has gone is still listed")
    expectEqual(snapshot.rules.filter(\.isOrphaned).count, 3, "rules pointing at nothing are orphaned")
    expectEqual(snapshot.rules.first { $0.summary.contains("loner") }?.isOrphaned, false, "a live rule isn't orphaned")
    expectEqual(snapshot.rules.first { $0.isOrphaned }?.affects, "Matches nothing", "orphaned rules say so")
    snapshot = try workspace.undo(ruleIDs: snapshot.rules.filter(\.isOrphaned).map(\.id))
    expectEqual(snapshot.rules.filter(\.isOrphaned).count, 0, "orphaned rules can be cleared")
    snapshot = try workspace.undo(ruleIDs: snapshot.rules.map(\.id))
    expectEqual(snapshot.rules.count, 0, "and so can the rest")
}

func singleRepoGraphChecks() throws {
    let sandbox = curationSandbox.appendingPathComponent("single")
    let repo = sandbox.appendingPathComponent("personal/repo")
    try fileManager.createDirectory(at: repo.appendingPathComponent("src"), withIntermediateDirectories: true)
    try madeUpGit(repo, "init", "-q")
    try Data().write(to: repo.appendingPathComponent("src/a.ts"))
    let source = GraphSource(outDirectory: try DataFolder.create(in: repo))
    expectEqual(source.scheme.singleRepoName, "repo", "a git root is one project")
    let index = try GraphIndex.openCombined(source: source, cacheDirectory: MadeUpMap.cache)
    // One of its folders has the repo's own name.
    try index.store(MadeUpMap.items("repo", [("function", "a", "src/a.ts"), ("function", "b", "app/b.ts"), ("function", "c", "generated/c.ts"), ("function", "d", "repo/wind/d.ts")], links: [("calls", "a", "b")]),
                    stamp: "first", at: anOldDate, rules: RuleSet(entries: []))
    let workspace = try Workspace(source: source, cacheDirectory: MadeUpMap.cache)
    let snapshot = try workspace.snapshot()
    expectEqual(try workspace.rootLevel(), .folders(project: "repo"), "a single project opens straight onto its folders")
    expectEqual(try workspace.scene(at: .folders(project: "repo"), showHidden: false).nodes.map(\.label), ["app", "generated", "repo/wind", "src"], "which are all there")
    expectEqual(try workspace.scene(at: .files(project: "repo", folder: "repo/wind"), showHidden: false).nodes.map { "\($0.label) in \($0.area ?? "")" }, ["d.ts in repo/wind"], "a folder named like the repo keeps its name")
    expectEqual(try workspace.outlineChildren(of: nil).map(\.title), ["app", "generated", "repo/wind", "src"], "and so does Browse")
    expectEqual(try workspace.location(ofNode: MadeUpMap.id("repo", "src/a.ts", "function", "a"))?.levels,
                [.folders(project: "repo"), .files(project: "repo", folder: "src"), .symbols(project: "repo", folder: "src", path: "src/a.ts")], "and going to an item starts from them")
    expectEqual(snapshot.findings[.generated]?.map(\.location), ["generated/"], "folder at the top of a repo counts as generated")
    expectEqual(try workspace.nodeDetail(id: MadeUpMap.id("repo", "src/a.ts", "function", "a"))?.absolutePath, repo.appendingPathComponent("src/a.ts").path, "its files open from the repo")
    try fileManager.createDirectory(at: sandbox.appendingPathComponent("app"), withIntermediateDirectories: true)
    try Data().write(to: sandbox.appendingPathComponent("app/b.ts"))
    expectEqual(try workspace.nodeDetail(id: MadeUpMap.id("repo", "app/b.ts", "function", "b"))?.absolutePath, nil, "and a file that's gone doesn't open another one, from a folder above")
    try index.store(MadeUpMap.items("site.io", [("function", "page", "src/page.ts")], links: []), stamp: "first", at: anOldDate, rules: RuleSet(entries: []))
    expectEqual(try index.guideProjects().projects.map(\.name), ["repo", "site.io"], "the guide lists a project with a dot in its name")
    try index.keepOnly(["repo"])
    _ = try workspace.perform([.hideNode(id: MadeUpMap.id("repo", "app/b.ts", "function", "b"), label: "b")])
    check(fileManager.fileExists(atPath: source.outDirectory.appendingPathComponent("curation.jsonl").path), "each graph has its own rules")
    let machineRules = try CurationLog(url: MadeUpMap.out.appendingPathComponent("curation.jsonl"))
    check(!machineRules.entries.contains { $0.note == "b" && $0.op == "hide_node" }, "rules don't leak between graphs")
    try index.store(MadeUpMap.items("repo", [("function", "e", "bundle.ts"), ("function", "f", "src/bundle.ts")], links: [], generated: ["bundle.ts"]), stamp: "second", at: anOldDate, rules: RuleSet(entries: []))
    if let bundle = try workspace.snapshot().findings[.generated]?.first(where: { $0.path == "bundle.ts" }) {
        expectEqual(try workspace.perform([bundle.removal]).overview.hiddenNodes, 1, "hiding a generated file at the top of a repo doesn't hide others with its name")
    } else {
        check(false, "a generated file at the top of a repo is found")
    }
    expectEqual(GraphCatalog.discover(under: sandbox).map(\.name), ["personal/repo"], "catalog finds per-repo graphs")
    expectEqual(GraphCatalog.discover(under: MadeUpMap.root).first?.name, "Machine-wide", "graph at the root is the machine-wide one")
}
