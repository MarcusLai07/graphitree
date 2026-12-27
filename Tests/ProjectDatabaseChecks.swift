import Foundation
import GRDB

// Checks for reading a project's index into Graphitree's combined one. Called from main.swift.

func databaseChecks() throws {
    let base = try checkFolder("store")
    defer { try? FileManager.default.removeItem(at: base) }

    // Two made-up projects. Both have a function called formatPrice.
    let root = base.appendingPathComponent("repos", isDirectory: true)
    let shop = root.appendingPathComponent("work/shop", isDirectory: true)
    let notes = root.appendingPathComponent("home/notes", isDirectory: true)
    let shopCode = MadeUpCode(
        files: ["main.ts", "src/cart/cart.ts", "src/cart/tax/rates/vat.ts", "src/client/api.ts", "src/pay/checkout.ts"],
        items: [
            ("class", "Cart", "src/cart/cart.ts", 3),
            ("method", "Cart::add", "src/cart/cart.ts", 12),
            // Two with one name, the later one first.
            ("method", "Cart::total", "src/cart/cart.ts", 28),
            ("method", "Cart::total", "src/cart/cart.ts", 20),
            ("function", "vatFor", "src/cart/tax/rates/vat.ts", 2),
            ("function", "getCart", "src/client/api.ts", 5),
            ("import", "./cart/cart", "main.ts", 1),
            ("import", "../cart/cart", "src/pay/checkout.ts", 3),
            ("function", "formatPrice", "src/pay/checkout.ts", 8),
            ("function", "submitOrder", "src/pay/checkout.ts", 30),
        ],
        links: [
            ("imports", "./cart/cart", "src/cart/cart.ts", 1),
            ("imports", "src/pay/checkout.ts", "../cart/cart", 3),
            ("imports", "src/pay/checkout.ts", "Cart::add", 3),
            ("calls", "submitOrder", "Cart::add", 40),
            ("calls", "submitOrder", "Cart::add", 44),
            ("calls", "submitOrder", "formatPrice", 41),
        ],
        generated: ["src/client/api.ts"]
    )
    let notesCode = MadeUpCode(
        files: ["src/price.ts", "web/dist/app.js"],
        items: [("function", "formatPrice", "src/price.ts", 4), ("function", "printNote", "src/price.ts", 9), ("function", "bundled", "web/dist/app.js", 1)],
        links: [("calls", "printNote", "formatPrice", 10)]
    )
    try writeMadeUpDatabase(shopCode, in: shop)
    try writeMadeUpDatabase(notesCode, in: notes)

    // MARK: What a project holds

    let items = try ProjectDatabase(folder: shop).items(project: "work/shop")
    func item(_ label: String) -> ProjectItems.Item? { items.items.first { $0.label == label } }
    func links(_ relation: String) -> [String] {
        func short(_ id: String) -> String { id.components(separatedBy: "|").last ?? id }
        return items.links.filter { $0.relation == relation }.map { "\(short($0.source)) to \(short($0.target)) at \($0.line.map(String.init) ?? "no line")" }.sorted()
    }

    expectEqual(items.project, "work/shop", "what a project holds says whose it is")
    expectEqual(items.files, ["main.ts", "src/cart/cart.ts", "src/cart/tax/rates/vat.ts", "src/client/api.ts", "src/pay/checkout.ts"], "and lists its files")
    expectEqual(item("add"), ProjectItems.Item(id: "work/shop|src/cart/cart.ts|method|Cart::add", label: "add", kind: "method", file: "src/cart/cart.ts", line: 12, isGenerated: false),
                "ids come from names, not codegraph's own ids")
    expectEqual(item("cart.ts")?.id, "work/shop|src/cart/cart.ts|file|src/cart/cart.ts", "a file is an item too, under its path")
    expectEqual(items.items.filter { $0.label == "total" }.map { "\($0.line) \($0.id)" },
                ["20 work/shop|src/cart/cart.ts|method|Cart::total|1/2", "28 work/shop|src/cart/cart.ts|method|Cart::total|2/2"], "items that share a name are numbered by line")
    expectEqual(items.items.filter(\.isGenerated).map(\.label), ["api.ts", "getCart"], "what's in a file codegraph takes for generated is marked")
    check(!items.items.contains { $0.kind == "import" }, "import lines aren't items")
    expectEqual(links("imports"), ["main.ts to src/cart/cart.ts at 1", "src/pay/checkout.ts to Cart::add at 3"], "an import line's links belong to the file it's in")
    expectEqual(links("calls"), ["submitOrder to Cart::add at 40", "submitOrder to Cart::add at 44", "submitOrder to formatPrice at 41"], "each call keeps its line")
    let ids = Set(items.items.map(\.id))
    check(items.links.allSatisfy { ids.contains($0.source) && ids.contains($0.target) }, "no link has an end that isn't an item")

    // MARK: What uses a thing

    let till = root.appendingPathComponent("work/till", isDirectory: true)
    try writeMadeUpDatabase(MadeUpCode(
        files: ["Sources/Store.swift", "Sources/Till.swift"],
        items: [("protocol", "Store", "Sources/Store.swift", 2), ("struct", "FileStore", "Sources/Store.swift", 8), ("function", "open", "Sources/Till.swift", 5)],
        links: [
            ("calls", "open", "FileStore", 6),
            ("calls", "open", "FileStore", 6),
            ("implements", "FileStore", "Store", 8),
            ("references", "FileStore", "Store", 11),
        ]
    ), in: till)
    let tillDatabase = try DatabaseQueue(path: ProjectDatabase.url(in: till).path)
    try tillDatabase.write { db in try db.execute(sql: "UPDATE edges SET line = NULL WHERE kind = 'implements'") }
    try tillDatabase.close()

    func users(_ name: String, in project: String = "work/shop") throws -> [String] {
        try ProjectDatabase(folder: root.appendingPathComponent(project)).usersOf(name, project: project).map { use in
            "\(use.item.kind) \(use.item.label) at \(use.item.line): " + use.users.map { "\($0.label) \($0.relation) at \($0.file):\($0.line)" }.joined(separator: ", ")
        }
    }
    let usersOfAdd = ["method add at 12: checkout.ts imports at src/pay/checkout.ts:3, submitOrder calls at src/pay/checkout.ts:40, submitOrder calls at src/pay/checkout.ts:44"]
    expectEqual(try users("add"), usersOfAdd, "what uses a thing comes with file and line, in order")
    expectEqual(try users("Cart::add"), usersOfAdd, "its full name finds it too")
    expectEqual(try users("Cart.add"), usersOfAdd, "with a dot as well, the way most languages write it")
    expectEqual(try users("Cart.ad"), [], "but not a part of it")
    expectEqual(try ProjectDatabase(folder: shop).usersOf("formatPrice", project: "work/shop").first?.users.first?.id, "work/shop|src/pay/checkout.ts|function|submitOrder",
                "a user has the id cleanup rules know it by")
    let usersOfCart = ["file cart.ts at 1: main.ts imports at main.ts:1, checkout.ts imports at src/pay/checkout.ts:3"]
    expectEqual(try users("src/cart/cart.ts"), usersOfCart, "a file is used by the files that import it, or anything in it")
    expectEqual(try users("work/shop/src/cart/cart.ts"), usersOfCart, "its path may start at the graph's root")
    expectEqual(try users("cart.ts"), usersOfCart, "and its name alone will do")
    expectEqual(try users("total"), ["method total at 20: ", "method total at 28: "], "two things with one name are kept apart, used or not")
    expectEqual(try users("Cart"), ["class Cart at 3: "], "holding a thing isn't using it")
    expectEqual(try users("nope"), [], "a name nothing has finds nothing")
    expectEqual(try users("Store", in: "work/till"), ["protocol Store at 2: FileStore implements at Sources/Store.swift:8, FileStore references at Sources/Store.swift:11"],
                "a use with no line of its own gets its user's first line")
    expectEqual(try users("FileStore", in: "work/till"), ["struct FileStore at 8: open calls at Sources/Till.swift:6"], "two uses on one line are one place")

    // MARK: Whether the files changed

    let stamped = base.appendingPathComponent("stamped", isDirectory: true)
    func stamp(_ files: [String], at seconds: TimeInterval) throws -> String {
        try writeMadeUpDatabase(MadeUpCode(files: files, items: [], links: []), in: stamped, at: Date(timeIntervalSince1970: seconds))
        return try ProjectDatabase(folder: stamped).stamp()
    }
    let stampBefore = try stamp(["a.ts", "b.ts"], at: 1_800_000_000)
    let stampAgain = try stamp(["a.ts", "b.ts"], at: 1_800_000_000)
    let stampReread = try stamp(["a.ts", "b.ts"], at: 1_800_000_000.5)
    let stampOneGone = try stamp(["a.ts"], at: 1_800_000_000)
    let stampNoFiles = try stamp([], at: 1_800_000_000)
    expectEqual(stampAgain, stampBefore, "a project whose files didn't change keeps its stamp")
    check(stampReread != stampBefore, "a file that was read again changes it")
    check(stampOneGone != stampBefore, "so does a file that went")
    check(stampNoFiles != stampBefore && !stampNoFiles.isEmpty, "and a project with no files has one too")

    // MARK: A project in the combined index

    let cache = base.appendingPathComponent("cache", isDirectory: true)
    let source = GraphSource(outDirectory: root.appendingPathComponent("graphify-out", isDirectory: true))
    let index = try GraphIndex.openCombined(source: source, cacheDirectory: cache)
    let noRules = RuleSet(entries: [])
    let monday = Date(timeIntervalSince1970: 1_800_000_000)
    let tuesday = monday.addingTimeInterval(24 * 3600)
    func store(_ project: String, in index: GraphIndex, at date: Date = monday, rules: RuleSet = noRules) throws {
        let database = try ProjectDatabase(folder: root.appendingPathComponent(project))
        try index.store(try database.items(project: project), stamp: try database.stamp(), at: date, rules: rules, codegraphVersion: try database.codegraphVersion())
    }
    try store("work/shop", in: index)
    try store("home/notes", in: index)

    func folder(_ id: String) throws -> String? {
        try index.queue.read { try String.fetchOne($0, sql: "SELECT folder FROM nodes WHERE id = ?", arguments: [id]) }
    }
    let add = "work/shop|src/cart/cart.ts|method|Cart::add"
    let submitOrder = "work/shop|src/pay/checkout.ts|function|submitOrder"
    expectEqual(try folder(add), "src/cart", "an item knows its folder")
    expectEqual(try folder("work/shop|src/cart/tax/rates/vat.ts|function|vatFor"), "src/cart", "two levels down at most")
    expectEqual(try folder("work/shop|main.ts|file|main.ts"), "Top level", "a file beside the project's root is in Top level")

    let addRow = try index.nodeRow(id: add)
    expectEqual(addRow?.path, "work/shop/src/cart/cart.ts", "paths are from the graph's root, as your path rules expect")
    expectEqual(addRow?.project, "work/shop", "an item knows its project")
    expectEqual(addRow?.kind, "method", "and what kind of thing it is")
    expectEqual(EditorLink.line(from: addRow?.location), 12, "it opens at its line")

    let neighbours = try index.neighbours(of: submitOrder)
    expectEqual(neighbours.rows.map { "\($0.relation) \($0.label)" }.sorted(), ["calls add", "calls formatPrice", "contains checkout.ts"], "something called twice is listed once")
    expectEqual(try index.search("submitOrder").map(\.count), [3], "and an item's count is its links")
    expectEqual(try index.search("formatPrice").map(\.subtitle).sorted(), ["home/notes/src/price.ts L4", "work/shop/src/pay/checkout.ts L8"], "search finds a name in both projects")

    let projects = try index.scene(at: .projects, showHidden: false)
    expectEqual(projects.nodes.map(\.id).sorted(), ["home/notes", "work/shop"], "the map has both projects")
    expectEqual(projects.edges.count, 0, "two functions with one name in two projects are never linked")
    let generated = try index.findings(rules: noRules)[.generated] ?? []
    expectEqual(generated.map(\.anchor).sorted(), ["home/notes/web/dist/", "work/shop/src/client/api.ts"], "generated code is what codegraph marks, and what your paths say")
    func fileCount() throws -> Int? { try index.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM files") } }
    let overview = try index.overview()
    expectEqual(overview.nodes, 18, "every item is counted")
    expectEqual(try fileCount(), 7, "and every file")

    // The map and Browse go through folders.
    let cartFile = SceneLevel.symbols(project: "work/shop", folder: "src/cart", path: "work/shop/src/cart/cart.ts")
    expectEqual(try index.location(ofNode: add)?.levels, [.projects, .folders(project: "work/shop"), .files(project: "work/shop", folder: "src/cart"), cartFile], "the map can go straight to an item")
    expectEqual(try index.scene(at: cartFile, showHidden: false).groups.map(\.label).sorted(), ["Class", "File", "Method"], "a file's items are coloured by kind")
    var row = try index.outlineChildren(of: nil).first { $0.title == "work/shop" }
    for _ in 1...2 { row = try index.outlineChildren(of: row).first { $0.title == "cart.ts" || $0.title == "src/cart" } }
    expectEqual(try index.outlineChildren(of: row).map(\.title).sorted(), ["Cart", "add", "cart.ts", "total", "total"], "Browse opens down to a file's items")

    // A map of one repo has its paths from the repo.
    let kite = base.appendingPathComponent("kite", isDirectory: true)
    try FileManager.default.createDirectory(at: kite.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try writeMadeUpDatabase(MadeUpCode(files: ["kite/wind.ts"], items: [("function", "lift", "kite/wind.ts", 3)], links: []), in: kite)
    let single = try GraphIndex.openCombined(source: GraphSource(outDirectory: kite.appendingPathComponent("graphify-out")), cacheDirectory: cache)
    try single.store(try ProjectDatabase(folder: kite).items(project: "kite"), stamp: "", at: monday, rules: noRules)
    expectEqual(try single.nodeRow(id: "kite|kite/wind.ts|function|lift")?.path, "kite/wind.ts", "a map of one repo has paths from the repo")
    expectEqual(try single.queue.read { try String.fetchAll($0, sql: "SELECT DISTINCT folder FROM nodes") }, ["kite"], "where a folder named like the repo is still a folder")
    expectEqual(try single.projectStatuses().first?.codegraphVersion, nil, "a version nobody gave is unknown, not guessed")

    // MARK: Copying it again

    func labels(in index: GraphIndex, _ project: String) throws -> [String] {
        try index.queue.read { try String.fetchAll($0, sql: "SELECT label FROM nodes WHERE project = ? ORDER BY label", arguments: [project]) }
    }
    try store("work/shop", in: index)
    expectEqual(try index.overview().nodes, 18, "copying a project again doesn't double it")
    expectEqual(try index.overview().edges, overview.edges, "nor its links")
    expectEqual(try index.search("submitOrder").count, 1, "nor what search finds")
    expectEqual(try index.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM nodes_fts") }, 18, "and the words kept for search don't pile up")

    let before = try labels(in: index, "work/shop")
    let linksBefore = try index.overview().edges
    try writeMadeUpDatabase(MadeUpCode(files: ["src/coupon.ts"], items: [("function", "applyCoupon", "src/coupon.ts", 2), ("function", "couponFor", "src/coupon.ts", 9)],
                                       links: [("calls", "applyCoupon", "couponFor", 3)]), in: shop)
    // Anything that goes wrong after the old items went and some of the new ones came.
    try index.queue.write { try $0.execute(sql: "CREATE TRIGGER made_up BEFORE INSERT ON edges BEGIN SELECT RAISE(ABORT, 'made up'); END") }
    check((try? store("work/shop", in: index, at: tuesday)) == nil, "a copy can fail halfway")
    expectEqual(try labels(in: index, "work/shop"), before, "a copy that fails leaves the project as it was")
    expectEqual(try index.overview().edges, linksBefore, "its links too")
    expectEqual(try index.search("applyCoupon").count, 0, "and search finds nothing of the new one")
    try index.queue.write { try $0.execute(sql: "DROP TRIGGER made_up") }

    try store("work/shop", in: index, at: tuesday)
    expectEqual(try labels(in: index, "work/shop"), ["applyCoupon", "coupon.ts", "couponFor"], "a copy that works replaces all of it")
    expectEqual(try index.search("submitOrder").count, 0, "search no longer finds what went")
    expectEqual(try fileCount(), 3, "and its old files are gone")
    expectEqual(try labels(in: index, "home/notes"), ["app.js", "bundled", "formatPrice", "price.ts", "printNote"], "the other project isn't touched")
    try writeMadeUpDatabase(shopCode, in: shop)
    try store("work/shop", in: index)

    // MARK: How each project's last refresh went

    func status(_ project: String, in index: GraphIndex) throws -> ProjectStatus? {
        try index.projectStatuses().first { $0.project == project }
    }
    let shopStamp = try ProjectDatabase(folder: shop).stamp()
    expectEqual(try index.projectStatuses().map(\.project), ["home/notes", "work/shop"], "every project copied in has a status")
    expectEqual(try status("work/shop", in: index), ProjectStatus(project: "work/shop", state: .ready, indexedAt: monday, codegraphVersion: "1.6.7", stamp: shopStamp),
                "with when it was read, and what read it")
    try index.mark("work/shop", .failed, at: tuesday, problem: "The disk is full.")
    expectEqual(try status("work/shop", in: index), ProjectStatus(project: "work/shop", state: .failed, indexedAt: monday, codegraphVersion: "1.6.7", stamp: shopStamp, problem: "The disk is full."),
                "a failed refresh keeps the old items' age, and says what went wrong")
    expectEqual(try labels(in: index, "work/shop"), before, "and the old items")
    try index.mark("work/shop", .ready, at: tuesday)
    expectEqual(try status("work/shop", in: index), ProjectStatus(project: "work/shop", state: .ready, indexedAt: tuesday, codegraphVersion: "1.6.7", stamp: shopStamp),
                "a refresh that found nothing new makes it current without a copy")
    try index.mark("work/broken", .failed, at: tuesday, problem: "The disk is full.")
    expectEqual(try status("work/broken", in: index), ProjectStatus(project: "work/broken", state: .failed, indexedAt: nil, codegraphVersion: nil, stamp: nil, problem: "The disk is full."),
                "a project that never worked has no age")
    try index.mark("work/shop", .failed, at: tuesday, problem: "It took too long.")
    expectEqual(try status("work/shop", in: index)?.problem, "It took too long.", "the last thing that went wrong is the one that's told")
    try store("work/shop", in: index)
    expectEqual(try status("work/shop", in: index)?.problem, nil, "and it goes once a copy works")

    try store("work/till", in: index)
    try index.mark("work/till", .noCode, at: tuesday)
    expectEqual(try status("work/till", in: index), ProjectStatus(project: "work/till", state: .noCode, indexedAt: tuesday, codegraphVersion: nil, stamp: nil),
                "a project whose code went is listed as that, and is copied again when some comes back")
    expectEqual(try labels(in: index, "work/till"), [], "with nothing left of it on the map")

    try store("work/till", in: index)
    // A folder that held projects was once a project itself, so their files can be there twice.
    try index.store(ProjectItems(project: "home", files: ["notes/src/price.ts"], items: [], links: []), stamp: "", at: monday, rules: noRules)
    try store("home/notes", in: index)
    try index.keepOnly(["home/notes", "work/shop"])
    expectEqual(try index.projectStatuses().map(\.project), ["home/notes", "work/shop"], "a project that's gone or left out leaves the index")
    expectEqual(try index.search("FileStore").count, 0, "search finds nothing of it")
    expectEqual([try index.overview().nodes, try fileCount(), try index.overview().edges], [18, 7, overview.edges], "and the ones kept are whole")

    // MARK: Cleanup rules

    let rules = RuleSet(entries: [
        CurationEntry(id: "r1", at: "2026-12-14T09:20:00Z", op: CurationEntry.Op.hideNode, node: add),
        CurationEntry(id: "r2", at: "2026-12-14T09:20:00Z", op: CurationEntry.Op.hidePath, glob: "work/shop/src/client/**"),
        CurationEntry(id: "r3", at: "2026-12-14T09:20:00Z", op: CurationEntry.Op.rejectEdge, target: "work/shop|src/pay/checkout.ts|function|formatPrice", source: submitOrder, relation: "calls"),
        CurationEntry(id: "r4", at: "2026-12-14T09:20:00Z", op: CurationEntry.Op.hidePath, glob: "home/notes/web/**"),
    ])
    func hidden(_ index: GraphIndex) throws -> [String] {
        try index.queue.read { try String.fetchAll($0, sql: "SELECT label FROM nodes WHERE hidden != 0 ORDER BY label") }
    }
    try index.apply(rules)
    let hiddenEverywhere = try hidden(index)
    let removedEverywhere = try index.overview().removedEdges
    expectEqual(hiddenEverywhere, ["add", "api.ts", "app.js", "bundled", "getCart"], "rules find items by their new ids and paths")
    try store("work/shop", in: index, rules: rules)
    expectEqual(try hidden(index), hiddenEverywhere, "a hidden item stays hidden when its project is copied again")
    expectEqual(try index.overview().removedEdges, removedEverywhere, "and so does a link that was taken out")
    try index.markAllRead(since: .now)
    expectEqual(try index.orphanedRules(rules), [], "no rule is taken for one whose item has gone")
    try store("work/shop", in: index)
    expectEqual(try hidden(index), ["app.js", "bundled"], "copying one project leaves the other's hidden items alone")

    try index.apply(noRules)
    expectEqual(try hidden(index), [], "undoing the rules shows everything again")
    try store("work/shop", in: index, rules: rules)
    expectEqual(try hidden(index), ["add", "api.ts", "getCart"], "rules given with a project are applied to that one")

    // MARK: Questions across projects

    try index.apply(noRules)
    let both = ["home/notes", "work/shop"]
    let found = try index.searchItems("where do we add to the cart", in: ["work/shop"])
    expectEqual(found.first, AnswerItem(id: add, label: "add", kind: "method", path: "work/shop/src/cart/cart.ts", location: "L12", project: "work/shop", isGenerated: false),
                "a question finds items by its words")
    expectEqual(try index.searchItems("CART", in: both).map(\.label), ["Cart", "cart.ts", "getCart", "add", "total", "total", "vat.ts", "vatFor"],
                "a word in the name counts for more than one in the path, and generated code comes after your own")
    expectEqual(try index.searchItems("src", in: ["work/shop"]).suffix(2).map(\.label), ["api.ts", "getCart"], "that holds when its names are shorter")
    expectEqual(try index.searchItems("the cart's total", in: ["work/shop"]).first?.label, "total", "a word in both the name and the path counts once, so more of the question wins")
    try store("work/till", in: index)
    expectEqual(try index.searchItems("store", in: ["work/till"]).prefix(3).map(\.label), ["Store", "FileStore", "Store.swift"], "the closest name comes first, not the busiest")
    try index.keepOnly(["home/notes", "work/shop"])
    expectEqual(try index.searchItems("cart", in: both).filter(\.isGenerated).map(\.label), ["getCart"], "generated code is marked as that")
    expectEqual(try index.searchItems("format price", in: both).prefix(2).map(\.project).sorted(), both, "a question can reach several projects")
    let inNotes = try index.searchItems("format price", in: ["home/notes"])
    check(!inNotes.isEmpty && inNotes.allSatisfy { $0.path.hasPrefix("home/notes/") }, "a search keeps to the projects it was given")
    expectEqual(try index.searchItems("format price", in: []).count, 0, "with no projects there's nothing to search")
    expectEqual(try index.searchItems("cart", in: both, limit: 3).map(\.label), ["Cart", "cart.ts", "getCart"], "only the best are listed")
    expectEqual(try index.searchItems("what is it for, and where?", in: both).count, 0, "common words find nothing")
    expectEqual(try index.searchItems("%", in: both).count + index.searchItems("", in: both).count, 0, "and neither does a question with no words")
    let pasted = (0..<3_000).map { "word\($0)" }.joined(separator: " ") + " submitOrder"
    expectEqual(try index.searchItems(pasted, in: both).map(\.label), ["submitOrder"], "a page pasted in as a question still works")
    try index.apply(rules)
    expectEqual(try index.searchItems("cart", in: both).map(\.label), ["Cart", "cart.ts", "total", "total", "vat.ts", "vatFor"], "what you've hidden isn't listed")

    // MARK: Opening it

    func opened(_ out: String, in cache: URL) throws -> GraphIndex {
        try GraphIndex.openCombined(source: GraphSource(outDirectory: base.appendingPathComponent(out, isDirectory: true)), cacheDirectory: cache)
    }
    expectEqual(try opened("repos/graphify-out", in: cache).projectStatuses().count, 2, "opening it again keeps what's in it")
    expectEqual(try opened("repos/graphitree-data", in: cache).projectStatuses().count, 2, "it's the same index once Graphitree's files have moved")
    expectEqual(try opened("elsewhere/graphitree-data", in: cache).projectStatuses().count, 0, "another root has its own")

    // An AI tool's server can be days older than the app, and each opens the index for itself.
    let names = try FileManager.default.contentsOfDirectory(atPath: cache.path).filter { $0.hasSuffix(".sqlite") }
    check(!names.isEmpty && names.allSatisfy { $0.hasSuffix("-\(GraphIndex.schemaVersion).sqlite") }, "another version of Graphitree, with another layout, has a file of its own")

    let damagedCache = base.appendingPathComponent("damaged", isDirectory: true)
    try store("work/shop", in: opened("repos/graphify-out", in: damagedCache))
    for file in try FileManager.default.contentsOfDirectory(at: damagedCache, includingPropertiesForKeys: nil) {
        try String(repeating: "not a database ", count: 400).write(to: file, atomically: true, encoding: .utf8)
    }
    let repaired = try opened("repos/graphify-out", in: damagedCache)
    try store("work/shop", in: repaired)
    expectEqual(try repaired.projectStatuses().count, 1, "a damaged index is thrown away, since every project can be copied again")

    // An AI tool in a sandbox can read the index and not write to it.
    let sealed = base.appendingPathComponent("sealed", isDirectory: true)
    let beforeSealing = try opened("repos/graphify-out", in: sealed)
    try store("work/shop", in: beforeSealing)
    _ = try beforeSealing.queue.writeWithoutTransaction { try Row.fetchOne($0, sql: "PRAGMA wal_checkpoint(TRUNCATE)") }
    try beforeSealing.queue.close()
    for file in try FileManager.default.contentsOfDirectory(at: sealed, includingPropertiesForKeys: nil) {
        if file.pathExtension == "sqlite" {
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        } else {
            try FileManager.default.removeItem(at: file)
        }
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sealed.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sealed.path) }
    let readOnly = try opened("repos/graphify-out", in: sealed)
    expectEqual(try readOnly.searchItems("submit order", in: both).first?.label, "submitOrder", "a tool that can't write still gets answers from the last copy")
    check((try? readOnly.mark("work/shop", .failed, at: tuesday)) == nil, "and is told when it can't save something")

    // MARK: Several at once, as the app, the command and AI tools are

    let shared = base.appendingPathComponent("shared", isDirectory: true)
    let app = try opened("repos/graphify-out", in: shared)
    let command = try opened("repos/graphify-out", in: shared)
    try store("home/notes", in: app)

    // One is in the middle of a copy when the other starts its own.
    let copying = DispatchSemaphore(value: 0), finishCopy = DispatchSemaphore(value: 0), secondDone = DispatchSemaphore(value: 0)
    var firstCopy: Result<Void, Error>?, secondCopy: Result<Void, Error>?
    DispatchQueue.global().async {
        firstCopy = Result {
            try app.queue.write { db in
                try db.execute(sql: "UPDATE projects SET stamp = 'half done'")
                copying.signal()
                finishCopy.wait()
            }
        }
    }
    copying.wait()
    let reader = try opened("repos/graphify-out", in: shared)
    expectEqual(try reader.projectStatuses().first?.stamp, try ProjectDatabase(folder: notes).stamp(), "someone reading during a copy isn't held up, and sees the last finished one")
    DispatchQueue.global().async {
        secondCopy = Result { try store("work/shop", in: command) }
        secondDone.signal()
    }
    check(secondDone.wait(timeout: .now() + 0.3) == .timedOut, "a second copy waits for the first")
    finishCopy.signal()
    check(secondDone.wait(timeout: .now() + 10) == .success, "and goes ahead once that's done")
    check((try? firstCopy?.get()) != nil && (try? secondCopy?.get()) != nil, "with neither failing")
    expectEqual(try reader.projectStatuses().map(\.project), both, "and both projects there")

    let duringRead = try reader.queue.read { db in
        let start = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM nodes")
        try store("work/till", in: command)
        return [start, try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM nodes")]
    }
    expectEqual(duringRead, [18, 18], "a copy doesn't wait for someone reading, who sees one state throughout")

    // Everyone opens an index that isn't there yet, and copies a project of their own, over and over.
    let people = 6
    for round in 1...5 {
        let fresh = base.appendingPathComponent("fresh-\(round)", isDirectory: true)
        let lock = NSLock()
        var problems: [String] = []
        DispatchQueue.concurrentPerform(iterations: people) { person in
            do {
                let own = try opened("repos/graphify-out", in: fresh)
                for copy in 1...4 {
                    let project = "work/p\(person)"
                    let file = ProjectItems.Item(id: "\(project)|a.ts|file|a.ts", label: "a.ts", kind: "file", file: "a.ts", line: 1, isGenerated: false)
                    let function = ProjectItems.Item(id: "\(project)|a.ts|function|copy\(copy)", label: "copy\(copy)", kind: "function", file: "a.ts", line: 2, isGenerated: false)
                    let items = ProjectItems(project: project, files: ["a.ts"], items: [file, function], links: [.init(source: file.id, target: function.id, relation: "contains", line: nil)])
                    try own.store(items, stamp: "\(copy)", at: monday, rules: noRules)
                }
            } catch { lock.withLock { problems.append("\(error)") } }
        }
        expectEqual(problems, [], "\(people) at once can make the index and fill it (\(round))")
        let result = try opened("repos/graphify-out", in: fresh)
        expectEqual(try result.projectStatuses().map(\.stamp), Array(repeating: "4", count: people), "each project ends on its last copy (\(round))")
        expectEqual(try [result.overview().nodes, result.overview().edges, result.search("copy4").count, result.search("copy3").count], [people * 2, people, people, 0], "with nothing lost or left over (\(round))")
    }
}

/// Index files that an older version of Graphitree made, which nothing reads any more.
func oldIndexesChecks() throws {
    let manager = FileManager.default
    let cache = try checkFolder("old-indexes")
    defer { try? manager.removeItem(at: cache) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let current = GraphIndex.schemaVersion

    func make(_ name: String, daysAgo days: Double) throws {
        let file = cache.appendingPathComponent(name)
        try Data("index".utf8).write(to: file)
        var used = URLResourceValues()
        used.contentModificationDate = now.addingTimeInterval(-days * 86400)
        used.contentAccessDate = used.contentModificationDate
        var url = file
        try url.setResourceValues(used)
    }
    func left() throws -> [String] { try manager.contentsOfDirectory(atPath: cache.path).sorted() }

    // From before 0.12, which named them after the graph alone.
    try make("0123456789abcdef.sqlite", daysAgo: 31)
    // From an older layout. The second was written to yesterday, by an AI tool started before the update.
    for side in ["", "-wal", "-shm"] { try make("combined-0123456789abcdef-\(current - 1).sqlite" + side, daysAgo: 31) }
    try make("combined-aaaaaaaaaaaaaaaa-\(current - 1).sqlite", daysAgo: 60)
    try make("combined-aaaaaaaaaaaaaaaa-\(current - 1).sqlite-wal", daysAgo: 1)
    // This version's, however long ago it was used, and a newer version's, after going back a release.
    try make("combined-0123456789abcdef-\(current).sqlite", daysAgo: 90)
    try make("combined-0123456789abcdef-\(current + 1).sqlite", daysAgo: 90)
    // Used 8 days ago.
    try make("fedcba9876543210.sqlite", daysAgo: 8)
    // Not Graphitree's.
    for name in ["notes.sqlite", "combined-mine-\(current - 1).sqlite", "0123456789abcdef.sqlite.zip"] { try make(name, daysAgo: 90) }

    let kept = [
        "0123456789abcdef.sqlite.zip", "combined-0123456789abcdef-\(current).sqlite", "combined-0123456789abcdef-\(current + 1).sqlite",
        "combined-aaaaaaaaaaaaaaaa-\(current - 1).sqlite", "combined-aaaaaaaaaaaaaaaa-\(current - 1).sqlite-wal", "combined-mine-\(current - 1).sqlite", "fedcba9876543210.sqlite", "notes.sqlite",
    ].sorted()
    GraphIndex.removeOutdated(in: cache, now: now)
    expectEqual(try left(), kept, "index files of older layouts go once nothing has used them for 30 days, and nothing else does")
    GraphIndex.removeOutdated(in: cache, now: now.addingTimeInterval(30 * 86400))
    expectEqual(try left(), kept.filter { !$0.hasPrefix("combined-aaaa") && !$0.hasPrefix("fedc") }, "one that was still in use goes 30 days after its last use")
    GraphIndex.removeOutdated(in: cache.appendingPathComponent("none"), now: now)
}
