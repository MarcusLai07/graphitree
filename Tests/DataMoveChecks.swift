import Foundation
import GRDB

// Checks for moving from graphify's folder to Graphitree's own: finding the folder, carrying the
// cleanup decisions, the move itself, and what AI tools' settings say. Everything is made up: the
// folders, the repos and the home folder. Called from main.swift.

/// Every file and link under a folder, with what it holds, to tell whether anything changed.
func everything(in folder: URL) -> [String: String] {
    let manager = FileManager.default
    var found: [String: String] = [:]
    for path in (try? manager.subpathsOfDirectory(atPath: folder.path)) ?? [] {
        let full = folder.appendingPathComponent(path).path
        if let target = try? manager.destinationOfSymbolicLink(atPath: full) {
            found[path] = "link to " + target
        } else if let data = manager.contents(atPath: full) {
            found[path] = data.base64EncodedString()
        } else {
            found[path] = "folder"
        }
    }
    return found
}

/// Runs git in a made-up repo, as someone made up, and gives what it printed.
@discardableResult
func madeUpGit(_ repo: URL, _ arguments: String...) throws -> String {
    let result = try ProcessRunner.run("/usr/bin/git", ["-C", repo.path, "-c", "user.name=Check", "-c", "user.email=check@example.com", "-c", "commit.gpgsign=false", "-c", "core.excludesFile="] + arguments)
    guard result.status == 0 else { throw PlaybookError(message: "git \(arguments.joined(separator: " ")): \(result.errors)") }
    return result.output
}

func dataFolderChecks() throws {
    let base = try checkFolder("data-folder")
    defer { try? FileManager.default.removeItem(at: base) }
    let manager = FileManager.default
    /// A folder with these files in it.
    @discardableResult
    func folder(_ path: String, _ files: String...) throws -> URL {
        let url = base.appendingPathComponent(path, isDirectory: true)
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        for file in files { try "{}".write(to: url.appendingPathComponent(file), atomically: true, encoding: .utf8) }
        return url
    }
    func root(_ name: String) -> URL { base.appendingPathComponent(name, isDirectory: true) }
    /// Where the command finds Graphitree's folder, from the top of the made-up folders.
    func locate(_ cwd: String = "elsewhere", explicit: String? = nil, saved: [String: String] = [:]) -> String? {
        // Every one of them has been opened in Graphitree. SafetyChecks has one that wasn't.
        GraphLocator.find(explicit: explicit.map { base.appendingPathComponent($0).path }, cwd: base.appendingPathComponent(cwd).path,
                          home: base.appendingPathComponent("home").path, saved: { saved[$0] },
                          mapped: { ["moved", "before", "no-graph", "moved/work/own", "moved/work/fake"].map { base.appendingPathComponent($0).path } }).folder
            .map { String($0.path.dropFirst(base.path.count + 1)) }
    }

    // MARK: Finding it

    let moved = try DataFolder.create(in: folder("moved"))
    expectEqual(moved.path, root("moved").path + "/graphitree-data", "Graphitree's folder is graphitree-data, beside the projects")
    check(DataFolder.isOne(moved) && !manager.fileExists(atPath: moved.path + "/graph.json"), "and is known by its marker, with no graph.json")
    try folder("moved/work/shop/src")
    expectEqual(locate("moved/work/shop/src"), "moved/graphitree-data", "it's found from inside a project")
    try folder("before/graphify-out", "graph.json", "playbook.json")
    expectEqual(locate("before"), "before/graphify-out", "before the move, the old one still works")
    try folder("no-graph/graphify-out", "PLAYBOOK.md")
    expectEqual(locate("no-graph"), "no-graph/graphify-out", "with or without a graph in it")
    try folder("moved/graphify-out", "graph.json", "playbook.json")
    expectEqual(locate("moved/work"), "moved/graphitree-data", "with both, it's the new one")

    // Review focus 2: graphify was run in a repo, or its folder was left there.
    try folder("moved/work/shop/graphify-out", "graph.json", "GRAPH_REPORT.md")
    expectEqual(locate("moved/work/shop/src"), "moved/graphitree-data", "a graphify-out with nothing of Graphitree's in it is passed over")
    try folder("moved/work/own/graphify-out", "graph.json", "folders.json")
    expectEqual(locate("moved/work/own"), "moved/work/own/graphify-out", "one with something of Graphitree's isn't")
    try folder("moved/work/fake/graphitree-data", "playbook.json")
    expectEqual(locate("moved/work/fake"), "moved/graphitree-data", "a folder that only has the name isn't Graphitree's")

    expectEqual(locate(explicit: "moved/graphitree-data"), "moved/graphitree-data", "the folder can be named")
    expectEqual(locate(explicit: "moved"), "moved/graphitree-data", "or the one it's in")
    expectEqual(locate(explicit: "moved/graphify-out"), "moved/graphitree-data", "a chat app still set to the old one gets the new one")
    expectEqual(locate(explicit: "before/graphify-out"), "before/graphify-out", "or the old one, until it has moved")
    let ruled = try folder("ruled/graphitree-data")
    try folder("ruled/graphitree-data/rules", "me.md")
    check(DataFolder.ownFiles(in: ruled).contains(OwnRules.folderName) && DataFolder.contents.contains { $0.name == "Your own rules" }, "your own rules are part of Graphitree's folder when it moves")
    try folder("kept-copy", "graph.json", "playbook.json")
    expectEqual(locate(explicit: "kept-copy"), "kept-copy", "an old one under another name can still be named")
    try folder("repo-with-seeds/seeds")
    check(locate("moved", explicit: "repo-with-seeds") == nil, "a repo that has a folder called seeds isn't taken for one, and naming a wrong folder finds nothing")

    // MARK: What's saved, and the usual place

    let old = base.appendingPathComponent("before/graphify-out").path
    expectEqual(locate(saved: ["graphOutDirectory": old, "dataDirectory": moved.path]), "moved/graphitree-data", "elsewhere it's the one open in Graphitree, and the new setting wins")
    expectEqual(locate(saved: ["graphOutDirectory": old]), "before/graphify-out", "the old setting still counts")
    expectEqual(locate(saved: ["graphOutDirectory": old, "dataDirectory": base.path + "/gone/graphitree-data"]), "before/graphify-out", "also when the new one's folder has gone")
    check(locate() == nil, "with nothing open and nothing in the usual place, there's none")
    try DataFolder.create(in: folder("home/Documents/GitHub"))
    expectEqual(locate(), "home/Documents/GitHub/graphitree-data", "the usual place comes last")

    // MARK: Making one

    expectEqual(try DataFolder.create(in: root("moved")).path, moved.path, "making it again gives the one that's there")
    try folder("moved/work/fake/graphitree-data", "notes.txt")
    try manager.removeItem(at: root("moved/work/fake").appendingPathComponent("graphitree-data/playbook.json"))
    expectEqual(problem { try DataFolder.create(in: root("moved/work/fake")) }, "There's already a folder called graphitree-data in \(AgentGuide.abbreviate(root("moved/work/fake").path)), and it isn't Graphitree's. Rename it or move it away first.", "someone's own folder of that name is left alone")
    check(!manager.fileExists(atPath: root("moved/work/fake").path + "/graphitree-data/graphitree.json"), "with no marker put in it")
    try folder("unmarked/graphitree-data", "playbook.json", "curation.jsonl")
    let unmarked = problem { try DataFolder.create(in: root("unmarked")) }
    check(unmarked?.contains("graphitree.json has gone") == true && unmarked?.contains("isn't Graphitree's") == false, "one of Graphitree's that has lost its marker isn't called someone else's")

    // MARK: The other places that go by its name

    let source = GraphSource(outDirectory: moved)
    try folder("moved/graphitree-data.partial")
    try folder("moved/graphify-out.before")
    expectEqual(source.rootPath, root("moved").path, "its root is the folder it's in")
    expectEqual(ProjectPlaces(source: source, leftOut: .init(lines: [])).projects().filter { $0.hasPrefix("graph") }, [], "it isn't a project, whole or half made")
    expectEqual(FolderScan.scan(root: root("moved").path, identity: []).folders.map(\.path), ["work"], "nor a main folder to label")
    try #"{"dependencies":{"sonner":"1"}}"#.write(to: moved.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
    expectEqual(StackScan.scan(root: root("moved").path, projects: ["work/shop"]).libraries.count, 0, "nor is it read for the stack")
    check(FolderMoves.nameProblem("graphitree-data") != nil, "and no folder can be given its name")
    let visited = UsageInsights.build(events: [UsageEvent(date: .now, via: "cli", tool: "ask", query: "cart", found: 1, cwd: moved.path)], sessions: SessionScan(), playbook: Playbook(), root: root("moved").path, scheme: source.scheme)
    expectEqual(visited.projects.map { $0.name }, [], "and questions asked in it aren't about a project")
    expectEqual(GraphCatalog.discover(under: root("moved")).map(\.name), ["Machine-wide", "work/own"], "the list of folders to open has each once, and none that isn't Graphitree's")
    expectEqual(GraphCatalog.discover(under: root("moved")).first?.outDirectory.lastPathComponent, "graphitree-data", "with the new one where there are both")
    expectEqual(GraphCatalog.mapped([root("moved").path, root("moved/work/shop").path], excluding: []).map(\.name), ["moved"], "also for folders mapped elsewhere")

    // MARK: In a repo

    func repo(_ name: String, ignoring ignored: String? = nil) throws -> URL {
        let url = try folder(name)
        try madeUpGit(url, "init", "-q")
        if let ignored { try ignored.write(to: url.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8) }
        try folder(name + "/graphify-out", "playbook.json")
        return url
    }
    func excluded(_ repo: URL) -> String { (try? String(contentsOf: repo.appendingPathComponent(".git/info/exclude"), encoding: .utf8)) ?? "" }

    // Review focus 4
    let ignoring = try repo("ignoring", ignoring: "graphify-out/\n")
    try madeUpGit(ignoring, "add", "-A")
    try madeUpGit(ignoring, "commit", "-q", "-m", "Start")
    let hidden = try DataFolder.create(in: ignoring)
    expectEqual(try madeUpGit(ignoring, "status", "--porcelain"), "", "in a repo that ignores graphify-out, the new folder is hidden from git")
    let once = excluded(ignoring)
    try DataFolder.hideFromGit(hidden)
    expectEqual(excluded(ignoring), once, "and the line is only added once")

    let following = try repo("following")
    try madeUpGit(following, "add", "-A")
    try madeUpGit(following, "commit", "-q", "-m", "Start")
    let before = excluded(following)
    try DataFolder.create(in: following)
    expectEqual(try madeUpGit(following, "status", "--porcelain"), "?? graphitree-data/\n", "where git follows the old folder, the new one can be committed as well")
    expectEqual(excluded(following), before, "with nothing written")

    let already = try repo("already", ignoring: "graph*/\n")
    let untouched = excluded(already)
    try DataFolder.create(in: already)
    expectEqual(excluded(already), untouched, "nor where the repo's own rules hide it")

    let inside = try folder("ignoring/apps/[shop]", "a.ts")
    try DataFolder.create(in: inside)
    expectEqual(try madeUpGit(ignoring, "status", "--porcelain", "-uall"), "?? apps/[shop]/a.ts\n", "a folder inside a repo is hidden as well, brackets and all")
}

/// A made-up root as graphify and Graphitree 0.11 left it, with projects that codegraph has since
/// been run on.
struct OldFolder {
    let root: URL
    let old: URL
    let cache: URL
    var new: URL { root.appendingPathComponent("graphitree-data", isDirectory: true) }

    /// graphify's items: id, label and file.
    static let items = [
        ("shop_cart", "cart.ts", "work/shop/src/cart/cart.ts"),
        ("shop_cart_legacytotal", "legacyTotal()", "work/shop/src/cart/cart.ts"),
        ("shop_cart_add", ".add()", "work/shop/src/cart/cart.ts"),
        ("shop_cart_total", ".total()", "work/shop/src/cart/cart.ts"),
        ("shop_checkout_submitorder", "submitOrder()", "work/shop/src/pay/checkout.ts"),
        ("shop_gone_oldthing", "oldThing()", "work/shop/src/gone.ts"),
        ("shop_package_scripts", "scripts", "work/shop/package.json"),
        ("till_drawer_opendrawer", "openDrawer()", "work/till/src/drawer.ts"),
        ("notes_json", "Json", "home/notes/src/json.ts"),
        ("string", "String", ""),
    ]
    static let shop = MadeUpCode(
        files: ["src/cart/cart.ts", "src/gen/api.ts", "src/pay/checkout.ts", "vendor/lib.ts"],
        items: [
            ("function", "legacyTotal", "src/cart/cart.ts", 3), ("class", "Cart", "src/cart/cart.ts", 8), ("method", "Cart::add", "src/cart/cart.ts", 12),
            ("method", "Cart::total", "src/cart/cart.ts", 20), ("class", "Basket", "src/cart/cart.ts", 30), ("method", "Basket::total", "src/cart/cart.ts", 34),
            ("function", "submitOrder", "src/pay/checkout.ts", 38), ("function", "generatedCall", "src/gen/api.ts", 1), ("function", "vendored", "vendor/lib.ts", 1),
        ],
        links: [("calls", "submitOrder", "Cart::add", 40), ("imports", "src/pay/checkout.ts", "src/cart/cart.ts", 1)],
        generated: ["src/gen/api.ts"]
    )

    init(_ base: URL) throws {
        root = base.appendingPathComponent("repos", isDirectory: true)
        old = root.appendingPathComponent("graphify-out", isDirectory: true)
        cache = base.appendingPathComponent("cache", isDirectory: true)
        for folder in ["work/shop", "work/till", "home/notes", "graphify-out"] { try FileManager.default.createDirectory(at: root.appendingPathComponent(folder), withIntermediateDirectories: true) }
        try FolderFile.save(FolderMap(folders: [
            FolderLabel(path: "work", purpose: .work, note: "Client work", holdsProjects: true),
            FolderLabel(path: "home", purpose: .personal, holdsProjects: true),
        ]), to: old)
        try writeGraph(Self.items)
    }

    func writeGraph(_ items: [(String, String, String)]) throws {
        let nodes = items.map { ["id": $0.0, "label": $0.1, "source_file": $0.2, "file_type": "code", "community": 0] as [String: Any] }
        try JSONSerialization.data(withJSONObject: ["directed": false, "nodes": nodes, "links": []] as [String: Any]).write(to: old.appendingPathComponent("graph.json"))
    }

    /// The combined index, with the projects' code in it and these cleanup rules.
    func index(rules: [CurationEntry] = []) throws -> GraphIndex {
        let index = try GraphIndex.openCombined(source: GraphSource(outDirectory: old), cacheDirectory: cache)
        for (project, code) in [
            ("work/shop", Self.shop),
            ("home/notes", MadeUpCode(files: ["src/json.ts"], items: [("class", "Json", "src/json.ts", 2)], links: [])),
        ] {
            let folder = root.appendingPathComponent(project)
            try writeMadeUpDatabase(code, in: folder)
            try index.store(ProjectDatabase(folder: folder).items(project: project), stamp: "made up", at: .now, rules: RuleSet(entries: rules))
        }
        try index.mark("work/till", .failed, at: .now)
        return index
    }
}

/// Lines of the log as 0.11 wrote them, for decisions 0.12 can no longer make.
func oldDecisions(from number: Int) -> String {
    """
    {"at":"2026-12-14T09:20:00Z","batch":"old1","id":"r\(number)","label":"scripts","op":"hide_config_label"}
    {"at":"2026-12-14T09:20:00Z","batch":"old2","id":"r\(number + 1)","note":"Json","op":"reject_edges","scope":"cross_project","target":"notes_json"}

    """
}

func carriedDecisionChecks() throws {
    let base = try checkFolder("carry")
    defer { try? FileManager.default.removeItem(at: base) }
    let made = try OldFolder(base)
    let index = try made.index()
    let old = try OldGraph.items(in: made.old.appendingPathComponent("graph.json"))
    expectEqual(old["shop_cart_legacytotal"], OldItem(path: "work/shop/src/cart/cart.ts", label: "legacyTotal()"), "an old item is read with its file and name")
    expectEqual(old["string"], OldItem(path: "", label: "String"), "also one with no file")

    let logURL = base.appendingPathComponent("curation.jsonl")
    /// A log with these decisions, each made on its own, on 14 December.
    func log(_ actions: [CurationAction], then more: String = "") throws -> CurationLog {
        try? FileManager.default.removeItem(at: logURL)
        var log = try CurationLog(url: logURL)
        for action in actions { try log.append(log.entries(for: [action], at: anOldDate)) }
        if !more.isEmpty { try Data((String(contentsOf: logURL, encoding: .utf8) + more).utf8).write(to: logURL) }
        return try CurationLog(url: logURL)
    }
    let now = anOldDate.addingTimeInterval(3 * 86_400)
    func carry(_ actions: [CurationAction]) throws -> CarriedDecisions { try CarriedDecisions.carry(log(actions), old: old, index: index, now: now) }
    /// What a set of decisions hides in the new index.
    func hidden(by entries: [CurationEntry]) throws -> Set<String> {
        let index = try made.index(rules: entries)
        return try index.queue.read { try String.fetchSet($0, sql: "SELECT id FROM nodes WHERE hidden = 1") }
    }

    // MARK: One of each kind

    var full = try log([
        .hideNode(id: "shop_cart_legacytotal", label: "legacyTotal()"),
        .hidePath(glob: "work/shop/vendor/**", note: "work/shop/vendor/"),
        .keep(findingID: "generated:work/shop/src/gen/", note: "gen/"),
        .hideNode(id: "shop_gone_oldthing", label: "oldThing()"),
    ], then: oldDecisions(from: 5) + "{\"id\":\"r7\",\"at\":\"2026-12-14T09:20:00Z\",\"op\":\"from_a_newer_app\"}\nnot a decision")
    let before = try String(contentsOf: logURL, encoding: .utf8)
    let carried = try CarriedDecisions.carry(full, old: old, index: index, now: now)
    try full.append(carried.add)
    let after = try CurationLog(url: logURL)

    expectEqual(try String(String(contentsOf: logURL, encoding: .utf8).prefix(before.count)), before, "your log is kept to the byte, and only added to")
    expectEqual(carried.add.map { [$0.op, $0.rule ?? ""] }, [["revoke", "r1"], ["hide_node", ""], ["revoke", "r5"], ["revoke", "r6"]], "with the old decision taken back and the new one made, and what's no longer needed taken back too")
    expectEqual(carried.add.map(\.id), ["r8", "r9", "r10", "r11"], "numbered on from what's there")
    let hiddenNow = try hidden(by: after.entries)
    check(hiddenNow.contains("work/shop|src/cart/cart.ts|function|legacyTotal"), "a hidden item is matched by its file and name")
    check(hiddenNow.contains("work/shop|vendor/lib.ts|function|vendored"), "a path rule carries over as it is")
    expectEqual(hiddenNow.count, 3, "and nothing else is hidden: the item, the file in the hidden folder, and what's in it")
    check(RuleSet(entries: after.entries).keptFindings.contains("generated:work/shop/src/gen/"), "so does keeping something in Graph health")
    expectEqual(carried.lost, ["Hide \"oldThing\" in work/shop/src/gone.ts: that item isn't in the new index"], "what can't be matched is named")
    expectEqual(carried.notNeeded, [
        "Hide the config key \"scripts\": config files aren't in the new index",
        "Reject links between projects on \"Json\": the new index has none",
    ], "rules about config keys and links between projects are listed as no longer needed")
    expectEqual(carried.carried, 3, "and the rest are counted")
    let made9 = after.entries.first { $0.id == "r9" }
    expectEqual(made9?.at, after.entries.first?.at, "a carried decision keeps the day you made it")
    expectEqual(made9?.batch, after.entries.first?.batch, "and what it's undone with")
    expectEqual(made9?.note, "legacyTotal()", "and its name")

    let again = try CarriedDecisions.carry(after, old: old, index: index, now: now)
    expectEqual(again.add, [], "carrying a log that's been carried adds nothing")
    expectEqual(again.carried, 3, "because those decisions already fit")
    expectEqual(again.notNeeded, [], "and what wasn't needed is only listed once")

    // MARK: Matching an item

    func carriedNode(_ id: String, _ label: String) throws -> String? { try carry([.hideNode(id: id, label: label)]).add.last?.node }
    expectEqual(try carriedNode("shop_cart_add", ".add()"), "work/shop|src/cart/cart.ts|method|Cart::add", "graphify's dot and brackets aren't part of a name")
    expectEqual(try carriedNode("shop_cart", "cart.ts"), "work/shop|src/cart/cart.ts|file|src/cart/cart.ts", "a file is matched as well")
    let ambiguous = try carry([.hideNode(id: "shop_cart_total", label: ".total()")])
    expectEqual(ambiguous.lost, ["Hide \"total\" in work/shop/src/cart/cart.ts: 2 items there have that name"], "two possible matches is no match")
    check(ambiguous.add.isEmpty && ambiguous.carried == 0, "and nothing is guessed")
    let twoOld = old.merging(["shop_gone_legacytotal": OldItem(path: "work/shop/src/cart/cart.ts", label: "legacyTotal()")]) { first, _ in first }
    let either = try CarriedDecisions.carry(log([.hideNode(id: "shop_gone_legacytotal", label: "legacyTotal()")]), old: twoOld, index: index, now: now)
    expectEqual([either.lost, either.add.map(\.op)], [["Hide \"legacyTotal\" in work/shop/src/cart/cart.ts: 2 items there have that name"], []], "nor when the old graph had two and one is left, because it can be the other one")
    expectEqual(try carry([.hideNode(id: "till_drawer_opendrawer", label: "openDrawer()")]).waiting.map(\.inWords), ["Hide \"openDrawer\" in work/till/src/drawer.ts: work/till isn't indexed"], "one about a project that couldn't be indexed waits for it")
    let gone = old.merging(["gone_a_first": OldItem(path: "work/gone/src/a.ts", label: "first()"), "gone_a_second": OldItem(path: "work/gone/src/a.ts", label: "second()")]) { first, _ in first }
    let noProject = try CarriedDecisions.carry(log([.hideNode(id: "gone_a_first", label: "first()"), .rejectLink(source: "gone_a_first", target: "gone_a_second", relation: "calls", note: "one to the other")]), old: gone, index: index, now: now)
    expectEqual(noProject.lost, ["Hide \"first\" in work/gone/src/a.ts: work/gone isn't there any more", "Reject the link \"one to the other\": work/gone isn't there any more"], "one about a project that has gone is named, and doesn't wait for ever")
    expectEqual(noProject.waiting, [], "nor is anything promised about it")
    let copies = made.root.appendingPathComponent(GraphCopies.notes, isDirectory: true)
    try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
    try (GraphCopies.marks[GraphCopies.notes]! + " -->\n").write(to: copies.appendingPathComponent("shop.md"), atomically: true, encoding: .utf8)
    let worktree = made.root.appendingPathComponent("work/shop-fix", isDirectory: true), away = made.root.appendingPathComponent("work/away")
    try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
    try "gitdir: \(made.at("work/shop"))/.git/worktrees/shop-fix\n".write(to: worktree.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    try FileManager.default.createSymbolicLink(atPath: away.path, withDestinationPath: "/Volumes/no-such-disk/away")
    let never = [
        "loose": OldItem(path: "work/tool.ts", label: "run()"), "note": OldItem(path: "ai-memory/shop.md", label: "Shop"),
        "fix": OldItem(path: "work/shop-fix/src/a.ts", label: "fix()"), "far": OldItem(path: "work/away/src/a.ts", label: "far()"),
    ]
    let noWait = try CarriedDecisions.carry(log(["loose": "run()", "note": "Shop", "fix": "fix()", "far": "far()"].sorted { $0.key > $1.key }.map { .hideNode(id: $0.key, label: $0.value) }), old: never, index: index, now: now)
    expectEqual(noWait.waiting.map(\.project), ["work/away"], "nothing waits for what will never be indexed, and a project on a disk that isn't attached can be")
    expectEqual(noWait.lost, ["Hide \"run\" in work/tool.ts: work isn't one of your projects", "Hide \"fix\" in work/shop-fix/src/a.ts: work/shop-fix is a worktree, not a project of its own"], "a file beside the projects is named, and so is a worktree's")
    expectEqual(noWait.notNeeded, ["Hide \"Shop\" in ai-memory/shop.md: it's in a copy Graphitree made for graphify, which isn't needed any more"], "and a copy Graphitree made is no longer needed")
    for made in [copies, worktree, away] { try FileManager.default.removeItem(at: made) }
    expectEqual(try carry([.hideNode(id: "unheard_of", label: "mystery()")]).lost, ["Hide \"mystery\": the old graph doesn't have it, so there's no file to find it by"], "so is an item the old graph no longer has")
    expectEqual(try carry([.hideNode(id: "string", label: "String")]).notNeeded, ["Hide \"String\": things without a file aren't in the new index"], "and things that had no file are no longer there to hide")

    let two = try carry([.hideNode(id: "shop_cart_add", label: ".add()"), .hideNode(id: "shop_checkout_submitorder", label: "submitOrder()")])
    expectEqual(two.add.map { $0.id }, ["r3", "r4", "r5", "r6"], "two carried at once each have numbers of their own")
    let fromTheTop = [ "x": OldItem(path: made.root.path + "/work/shop/src/pay/checkout.ts", label: "submitOrder()") ]
    expectEqual(try CarriedDecisions.carry(log([.hideNode(id: "x", label: "submitOrder()")]), old: fromTheTop, index: index, now: now).add.last?.node, "work/shop|src/pay/checkout.ts|function|submitOrder", "a path from the top of the disk is understood")

    var undone = try log([.hideNode(id: "shop_gone_oldthing", label: "oldThing()")])
    try undone.append(undone.revocations(of: ["r1"], at: anOldDate))
    expectEqual(try CarriedDecisions.carry(undone, old: old, index: index, now: now), CarriedDecisions(), "a decision you undid isn't carried or listed")

    // MARK: Rejected links

    func link(_ source: String, _ target: String, _ relation: String) throws -> CarriedDecisions { try carry([.rejectLink(source: source, target: target, relation: relation, note: "one to the other")]) }
    let rejected = try link("shop_cart_add", "shop_checkout_submitorder", "calls")
    expectEqual(rejected.add.last.map { [$0.source, $0.target, $0.relation] }, ["work/shop|src/cart/cart.ts|method|Cart::add", "work/shop|src/pay/checkout.ts|function|submitOrder", "calls"], "a rejected link is carried when both ends match, whichever way round it was")
    expectEqual(try link("shop_checkout_submitorder", "shop_gone_oldthing", "calls").lost, ["Reject the link \"one to the other\": \"oldThing\" in work/shop/src/gone.ts isn't in the new index"], "and named when one doesn't")
    expectEqual(try link("shop_cart_legacytotal", "shop_cart_add", "calls").notNeeded, ["Reject the link \"one to the other\": the new index has no link between them"], "a link that's gone needs no rejecting")
    expectEqual(try link("shop_checkout_submitorder", "shop_cart_add", "uses").lost, ["Reject the link \"one to the other\": the new index has another kind of link between them, calls"], "one of another kind isn't rejected for you")
    expectEqual(try link("shop_cart_add", "notes_json", "references").notNeeded, ["Reject the link \"one to the other\": the new index has no links between projects"], "nor is one between projects needed")

    // graphify says `imports_from` where codegraph says `imports`.
    try made.writeGraph(OldFolder.items + [("shop_checkout", "checkout.ts", "work/shop/src/pay/checkout.ts")])
    let withCheckout = try OldGraph.items(in: made.old.appendingPathComponent("graph.json"))
    let imports = try CarriedDecisions.carry(log([.rejectLink(source: "shop_checkout", target: "shop_cart", relation: "imports_from", note: "")]), old: withCheckout, index: index, now: now)
    expectEqual(imports.add.last?.relation, "imports", "the two tools' words for one kind of link are matched")

    // MARK: Kept findings

    expectEqual(try carry([.keep(findingID: "duplicate:work/shop", note: "work/shop")]).carried, 1, "keeping a project that's there twice carries over")
    expectEqual(try carry([
        .keep(findingID: "cross:notes_json", note: "Json"), .keep(findingID: "label:scripts", note: "scripts"), .keep(findingID: "missing:work/shop/gone.ts", note: "gone.ts"),
        .keep(findingID: "isolated:shop_cart", note: "cart.ts"), .keep(findingID: "nosource:string", note: "String"),
    ]).notNeeded, ["Json", "scripts", "gone.ts", "cart.ts", "String"].map { "Keep \"\($0)\": Graph health no longer checks for that" }, "what Graph health no longer checks needs no keeping")

    // MARK: A map of a single repo

    let repo = base.appendingPathComponent("depot", isDirectory: true)
    try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
    let alone = try GraphIndex.openCombined(source: GraphSource(outDirectory: repo.appendingPathComponent("graphify-out")), cacheDirectory: made.cache)
    try writeMadeUpDatabase(OldFolder.shop, in: repo)
    try alone.store(ProjectDatabase(folder: repo).items(project: "depot"), stamp: "made up", at: .now, rules: RuleSet(entries: []))
    let paths = ["a": "src/cart/cart.ts", "b": "home/depot/src/cart/cart.ts", "c": repo.path + "/src/cart/cart.ts"].mapValues { OldItem(path: $0, label: "legacyTotal()") }
    for (id, from) in [("a", "the repo"), ("b", "a folder above it"), ("c", "the top of the disk")] {
        let one = try CarriedDecisions.carry(log([.hideNode(id: id, label: "legacyTotal()")]), old: paths, index: alone, now: now)
        expectEqual(one.add.last?.node, "depot|src/cart/cart.ts|function|legacyTotal", "in a single repo's map, paths from \(from) are understood")
    }
    let rules = try CarriedDecisions.carry(log([
        .hidePath(glob: "home/depot/vendor/**", note: ""), .hidePath(glob: repo.path + "/src/pay/checkout.ts", note: ""), .keep(findingID: "generated:home/depot/src/gen/", note: ""),
        .hidePath(glob: "src/cart/**", note: ""), .hidePath(glob: "**/*.snap", note: ""),
    ]), old: paths, index: alone, now: now)
    expectEqual(rules.add.compactMap { $0.glob ?? $0.finding }, ["vendor/**", "src/pay/checkout.ts", "generated:src/gen/"], "so are the paths of rules and of what you kept")
    expectEqual(rules.carried, 5, "and the ones that fit stay as they are")
    // A name on its own would match in every folder.
    var flat = OldFolder.shop
    flat.files += ["index.ts", "src/index.ts"]
    try writeMadeUpDatabase(flat, in: repo)
    try alone.store(ProjectDatabase(folder: repo).items(project: "depot"), stamp: "with a file at the top", at: .now, rules: RuleSet(entries: []))
    let top = try CarriedDecisions.carry(log([.hidePath(glob: "home/depot/index.ts", note: ""), .hidePath(glob: "src/depot/index.ts", note: ""), .keep(findingID: "generated:home/depot/index.ts", note: "")]), old: paths, index: alone, now: now)
    for rule in top.add.filter({ $0.op == CurationEntry.Op.hidePath }) {
        let one = RuleSet(entries: [rule])
        expectEqual(["index.ts", "src/index.ts"].map { one.hidingRule(node: "", path: $0) != nil }, [true, false], "hiding one file at the top of a repo doesn't hide others with its name")
        try alone.store(ProjectDatabase(folder: repo).items(project: "depot"), stamp: "again", at: .now, rules: one)
        expectEqual(try alone.orphanedRules(one), [], "and Build knows it's in use")
    }
    expectEqual(top.add.compactMap(\.finding), ["generated:index.ts"], "and keeping it goes by its path")

    // MARK: Old files that are odd

    try #"{"nodes":[{"id":"x","label":"X","source_file":"x.ts"},{"id":7},{"label":"no id"},{"id":"y"}]}"#.write(to: made.old.appendingPathComponent("graph.json"), atomically: true, encoding: .utf8)
    expectEqual(try OldGraph.items(in: made.old.appendingPathComponent("graph.json")), ["x": OldItem(path: "x.ts", label: "X"), "y": OldItem(path: "", label: "")], "one broken item doesn't lose the rest")
    try "{".write(to: made.old.appendingPathComponent("graph.json"), atomically: true, encoding: .utf8)
    check(problem { try OldGraph.items(in: made.old.appendingPathComponent("graph.json")) } != nil, "a broken graph isn't taken for an empty one")
}

/// The report as the move's last screen has it.
func reportText(_ report: DataMove.Report) -> String {
    MoveWords.parts(of: report).map { part in
        ([MoveWords.title(of: part.kind)] + part.lines.map { "- " + $0.what + ($0.detail.map { ": " + $0 } ?? "") }).joined(separator: "\n")
    }.joined(separator: "\n\n")
}

extension DataMove.Step {
    /// Once the new folder is in use, what goes wrong is named in the report instead.
    var canFail: Bool { self != .links && self != .notes }
}

extension OldFolder {
    /// Puts in what a long-used folder has: a Playbook, decisions, skills served to repos, notes and
    /// what graphify wrote. `home` is the made-up home folder Claude Code's notes are in.
    func fill(home: URL) throws {
        let manager = FileManager.default
        func write(_ text: String, _ path: String, in folder: URL? = nil) throws {
            let url = (folder ?? old).appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        // Graphitree's own files.
        var playbook = Playbook()
        playbook.libraries = [PlaybookLibrary(name: "sonner", task: "Toasts", purpose: "One small import.", verified: true)]
        var skill = PlaybookSkill(name: "plan-slices")
        skill.description = "Cut approved work into slices."
        skill.body = "One check per slice."
        playbook.skills = [skill]
        var workflow = Workflow.standard
        if let plan = workflow.index(of: "plan") { workflow.stations[plan].skills = ["plan-slices"] }
        playbook.workflow = workflow
        try PlaybookFile.save(playbook, to: old, now: anOldDate)
        try write("{}", "playbook.before-import-2026-11-02.json")
        try GraphPlans.save([], to: old)
        try write("# Guide\n", AgentGuide.fileName)
        try write("{}", FolderMoves.fileName)
        try write("{}", Seeds.recordName)
        try write("Seed\n", "seeds/work/shop/AGENTS.md")
        var log = try CurationLog(url: old.appendingPathComponent("curation.jsonl"))
        try log.append(log.entries(for: [
            .hideNode(id: "shop_cart_legacytotal", label: "legacyTotal()"), .hidePath(glob: "work/shop/vendor/**", note: "work/shop/vendor/"),
            .hideNode(id: "shop_gone_oldthing", label: "oldThing()"),
        ], at: anOldDate))
        try Data((String(contentsOf: log.url, encoding: .utf8) + oldDecisions(from: 4)).utf8).write(to: log.url)
        // What Graphitree and graphify can make again, or don't need.
        for file in ["graph.clean.json", "memory-places.json", "folders/work.json", "graphs/app.json", "graph.json.bak", "graph.html", "GRAPH_REPORT.md", "manifest.json", "cost.json", "cache/ast/a.json",
                     ".graphify_labels.json", "2026-12-01/graph.json", "wiki/index.md", ".DS_Store"] { try write("{}", file) }
        try write("Mine\n", "my-notes.txt")
        try write("# Mine\nwork/shop/vendor/\n/work/till/old/\n!work/shop/vendor/keep.ts\n", ".graphifyignore", in: root)
        // Claude Code's notes, and the copies Graphitree made of them.
        let note = home.appendingPathComponent(".claude/projects/-made-up/memory/cart.md")
        try write("The cart holds lines.\n", note.lastPathComponent, in: note.deletingLastPathComponent())
        for (file, text) in GraphCopies.madeUp { try write(text, file, in: root) }
        // Two repos the workflow is served to. One of them has gone since.
        for project in ["work/shop", "home/gone"] { try madeUpGit(makeFolder(project), "init", "-q") }
        let requests = [WorkflowServing.Request(path: at("work/shop"), project: "work/shop", purpose: .work), WorkflowServing.Request(path: at("home/gone"), project: "home/gone", purpose: .personal)]
        let served = try WorkflowServing.serve(requests, workflow: workflow, playbook: playbook, outDirectory: old, now: anOldDate)
        expectEqual(served.problems, [:], "the made-up repos are served")
        try manager.removeItem(atPath: at("home/gone"))
        try manager.createSymbolicLink(atPath: at("work/shop/.claude/skills/own"), withDestinationPath: at("work/till"))
    }

    func at(_ path: String) -> String { root.path + "/" + path }

    private func makeFolder(_ project: String) throws -> URL {
        let url = root.appendingPathComponent(project, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

func dataMoveChecks() throws {
    let base = try checkFolder("data-move")
    defer { try? FileManager.default.removeItem(at: base) }
    let manager = FileManager.default
    let home = base.appendingPathComponent("home", isDirectory: true)
    let made = try OldFolder(base)
    try made.fill(home: home)
    let index = try made.index()
    let old = made.old, new = made.new, partial = made.root.appendingPathComponent("graphitree-data.partial")
    let now = anOldDate.addingTimeInterval(3 * 86_400)
    func exists(_ url: URL) -> Bool { WorkflowServing.exists(url.path) }
    func link(_ path: String) -> String { (try? manager.destinationOfSymbolicLink(atPath: made.at(path))) ?? "none" }
    func pick(_ folder: URL) -> String { GraphitreeTools(source: GraphSource(outDirectory: folder), cwd: made.root.path).pick("toasts") }
    func inUse() -> String? { GraphLocator.find(cwd: made.root.path, home: home.path, saved: { _ in nil }, mapped: { [made.root.path] }).folder?.lastPathComponent }
    /// Graphitree's own files in a folder, with what they hold.
    func own(_ folder: URL) -> [String: String] {
        let names = Set(DataFolder.ownFiles(in: folder))
        return everything(in: folder).filter { names.contains(String($0.key.prefix { $0 != "/" })) }
    }
    let oldBefore = everything(in: old), repoBefore = everything(in: made.root), ownBefore = own(old), pickBefore = pick(old)
    check(ownBefore.count > 15 && pickBefore.contains("sonner"), "the made-up folder has files of Graphitree's to move")

    // MARK: Failing halfway

    struct Stopped: Error {}
    for step in DataMove.Step.allCases where step.canFail {
        check(problem { try DataMove.run(from: old, root: made.root, index: index, now: now) { if $0 == step { throw Stopped() } } } != nil, "a move that fails at \"\(step)\" says so")
        check(!exists(new) && !exists(partial), "and leaves no new folder, whole or half made")
        expectEqual(inUse(), "graphify-out", "with the old one still in use")
        check(everything(in: made.root) == repoBefore, "and nothing changed")
    }

    // MARK: The move

    var steps: [DataMove.Step] = []
    let (folder, report) = try DataMove.run(from: old, root: made.root, index: index, now: now) { steps.append($0) }
    expectEqual(steps, DataMove.Step.allCases, "each step is reported")
    expectEqual(folder.path, new.path, "the new folder is beside the old one")
    expectEqual(inUse(), "graphitree-data", "and is the one in use")
    check(!exists(partial), "with nothing half made left")
    check(everything(in: old) == oldBefore, "the old folder is left exactly as it was")

    var copied = own(new), kept = ownBefore
    // The list of what's left out is made by the move, where there's none yet.
    copied.removeValue(forKey: "left-out.json")
    let logged = copied.removeValue(forKey: "curation.jsonl"), logBefore = kept.removeValue(forKey: "curation.jsonl")
    expectEqual(copied.keys.sorted(), kept.keys.sorted(), "every file of Graphitree's is copied")
    check(copied == kept, "the same to the byte")
    let newLog = String(decoding: Data(base64Encoded: logged ?? "") ?? Data(), as: UTF8.self), oldLog = String(decoding: Data(base64Encoded: logBefore ?? "") ?? Data(), as: UTF8.self)
    check(!oldLog.isEmpty && newLog.hasPrefix(oldLog) && newLog.contains("work/shop|src/cart/cart.ts|function|legacyTotal"), "and the decisions are added to")
    expectEqual(pick(new), pickBefore, "the Playbook answers the same")
    expectEqual(Set(try manager.contentsOfDirectory(atPath: new.path)).subtracting(DataFolder.ownFiles(in: new)), ["graphitree.json", "move-report.json"], "and nothing of graphify's came along")

    expectEqual(report.moved, DataFolder.ownFiles(in: old), "the report says what moved")
    expectEqual(report.leftOut, 2, "how many left-out paths came along")
    expectEqual(report.carried, 2, "how many decisions carried over")
    expectEqual(report.lost, ["Hide \"oldThing\" in work/shop/src/gone.ts: that item isn't in the new index"], "what couldn't")
    expectEqual(report.notNeeded, ["Hide the config key \"scripts\": config files aren't in the new index", "Reject links between projects on \"Json\": the new index has none"], "what's no longer needed")
    expectEqual(report.leftBehind, ["my-notes.txt"], "and a file neither tool made is named, not lost")
    expectEqual(DataMove.savedReport(in: new), report, "it's kept in the folder")

    expectEqual(LeftOut.load(from: new).lines, [.init(project: "work/shop", pattern: "/vendor/"), .init(project: "work/till", pattern: "/old/")], ".graphifyignore is carried into the new list")
    check(report.problems.contains("The line \"!work/shop/vendor/keep.ts\" in .graphifyignore has no match in the new list, so what it brings back stays left out."), "and a line that can't be is named")
    check(exists(made.root.appendingPathComponent(".graphifyignore")), "the old list stays")

    // MARK: Served skills

    expectEqual(link("work/shop/.agents/skills/plan-slices"), new.path + "/served/skills/plan-slices", "served links point at the new folder")
    expectEqual(link("work/shop/.claude/skills/plan-slices"), "../../.agents/skills/plan-slices", "and Claude's still goes through the repo's own")
    check((try? String(contentsOfFile: made.at("work/shop/.claude/skills/plan-slices/SKILL.md"), encoding: .utf8))?.contains("One check per slice.") == true, "so the skill can be read")
    expectEqual(link("work/shop/.claude/skills/own"), made.at("work/till"), "a link that isn't Graphitree's is never touched")
    expectEqual(try manager.contentsOfDirectory(atPath: made.at("work/shop/.agents/skills")), ["plan-slices"], "and nothing else is left there")
    expectEqual(report.relinked, ["work/shop"], "the report names each repo")
    check(report.unfinished.contains { $0.contains("home/gone") }, "and one that isn't there any more")
    check(!exists(made.root.appendingPathComponent("home/gone")), "which isn't made again")
    expectEqual([report.problems.count, report.unfinished.count], [1, 1], "with no other problems")

    // MARK: Notes

    check(!exists(made.root.appendingPathComponent("ai-memory")), "Graphitree's copies of memory notes go")
    check(exists(home.appendingPathComponent(".claude/projects/-made-up/memory/cart.md")), "and Claude's originals stay")
    check(!exists(made.root.appendingPathComponent("playbook")), "the copy of the Playbook that graphify read goes too")

    // MARK: Again

    let after = everything(in: made.root)
    let second = try DataMove.run(from: old, root: made.root, index: index, now: now.addingTimeInterval(60))
    expectEqual(second.report, report, "running it again gives the same report")
    check(everything(in: made.root) == after, "and changes nothing")

    // MARK: Going back to 0.11, and forward again

    expectEqual(DataMove.changedSince(in: new), [], "nothing has changed in the old folder since")
    /// What 0.11 writes while it's used again.
    func useOld(_ file: String, at date: Date, in folder: URL? = nil) throws {
        let url = (folder ?? old).appendingPathComponent(file)
        if !exists(url) { try "{}".write(to: url, atomically: true, encoding: .utf8) }
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }
    let later = Date.now.addingTimeInterval(3600)
    let aside = base.appendingPathComponent("aside")
    try manager.copyItem(at: old, to: aside)
    for file in ["AGENT_GUIDE.md", "graph.json", "graph.clean.json"] { try useOld(file, at: later) }
    expectEqual(DataMove.changedSince(in: new), [], "what 0.11 writes by itself isn't a change of yours")
    try useOld("playbook.json", at: later)
    try useOld("playbook.before-import-2026-12-18.json", at: later)
    try useOld(".graphifyignore", at: later, in: made.root)
    expectEqual(DataMove.changedSince(in: new), ["Your Playbook", "What you left out"], "what was decided there after the move is named, not passed over")
    DataMove.rememberOld(in: new)
    expectEqual(DataMove.changedSince(in: new), [], "once it has been said, it isn't said again")
    try useOld("curation.jsonl", at: later.addingTimeInterval(60))
    expectEqual(DataMove.changedSince(in: new), ["Cleanup decisions"], "until the next change")
    try manager.removeItem(at: old)
    expectEqual(DataMove.changedSince(in: new), [], "and with the old folder gone there's nothing to say")
    try manager.moveItem(at: aside, to: old)

    // The repo was served from 0.11 again, or was on a disk that wasn't plugged in.
    try manager.removeItem(atPath: made.at("work/shop/.agents/skills/plan-slices"))
    try manager.createSymbolicLink(atPath: made.at("work/shop/.agents/skills/plan-slices"), withDestinationPath: old.path + "/served/skills/plan-slices")
    expectEqual(WorkflowServing.repoint(from: old, to: new).done, ["work/shop"], "a link that's back at the old folder is put right at the next launch")
    expectEqual(link("work/shop/.agents/skills/plan-slices"), new.path + "/served/skills/plan-slices", "where it should point")
    expectEqual(WorkflowServing.repoint(from: old, to: new).done, [], "and then there's nothing left to do")
    let otherWay = base.appendingPathComponent("other-way")
    try manager.createSymbolicLink(at: otherWay, withDestinationURL: made.root)
    func relink(_ target: String) throws {
        try manager.removeItem(atPath: made.at("work/shop/.agents/skills/plan-slices"))
        try manager.createSymbolicLink(atPath: made.at("work/shop/.agents/skills/plan-slices"), withDestinationPath: target)
    }
    try relink(otherWay.path + "/graphify-out/served/skills/plan-slices")
    expectEqual(WorkflowServing.repoint(from: old, to: new).done, ["work/shop"], "also when the link was written through another path to the same folder")
    try relink(old.path + "/served/skills/plan-slices")
    expectEqual(WorkflowServing.repoint(from: otherWay.appendingPathComponent("graphify-out"), to: new).done, ["work/shop"], "or the folder was opened through one")
    try relink(old.path + "/served/skills/plan-slices")
    try DataMove.run(from: old, root: made.root, index: index, now: now)
    expectEqual(link("work/shop/.agents/skills/plan-slices"), new.path + "/served/skills/plan-slices", "and moving again does it too")

    let goneRepo = WorkflowServing.load(from: old).repos.keys.first { $0.hasSuffix("/home/gone") } ?? ""
    expectEqual(reportText(report), """
        What moved
        - Your Playbook: playbook.json, PLAYBOOK.md, playbook.before-import-2026-11-02.json
        - Folder labels: folders.json
        - Separate graphs: graphs.json
        - Cleanup decisions: curation.jsonl, with 2 still in force
        - The workflow your repos are served: workflow-serving.json, served
        - What new repos were given: seeds.json, seeds
        - Folders you moved: folder-moves.json
        - The guide AI tools read: AGENT_GUIDE.md
        - What's left out of the index: 2 paths from .graphifyignore
        - Links to the workflow's skills: 1 repo: work/shop

        Couldn't be carried over
        - Hide "oldThing" in work/shop/src/gone.ts: that item isn't in the new index

        No longer needed
        - Hide the config key "scripts": config files aren't in the new index
        - Reject links between projects on "Json": the new index has none

        Stayed behind in graphify-out
        - my-notes.txt

        To look at
        - The line "!work/shop/vendor/keep.ts" in .graphifyignore has no match in the new list, so what it brings back stays left out.
        - home/gone isn't at \(goneRepo) any more, so its links to the workflow's skills weren't changed.
        """, "the report can be read as text, in plain words")
    expectEqual(reportText(DataMove.Report()), "", "with empty parts left out")

    try oddMoveChecks(base.appendingPathComponent("odd", isDirectory: true), home: home)
}

private func oddMoveChecks(_ base: URL, home: URL) throws {
    let manager = FileManager.default
    func fresh(_ name: String) throws -> OldFolder {
        let made = try OldFolder(base.appendingPathComponent(name, isDirectory: true))
        try made.fill(home: home)
        return made
    }
    func move(_ made: OldFolder) throws -> DataMove.Report { try DataMove.run(from: made.old, root: made.root, index: made.index(), now: anOldDate).report }

    // Someone has their own folder of that name.
    let taken = try fresh("taken")
    try manager.createDirectory(at: taken.new, withIntermediateDirectories: true)
    try "mine".write(to: taken.new.appendingPathComponent("mine.txt"), atomically: true, encoding: .utf8)
    check(problem { try move(taken) }?.contains("isn't Graphitree's") == true, "someone's own graphitree-data stops the move")
    expectEqual(everything(in: taken.new).count, 1, "and isn't touched")

    // Someone puts something in it while the rest is copied.
    let filled = try fresh("filled")
    try manager.createDirectory(at: filled.new, withIntermediateDirectories: true)
    check(problem {
        try DataMove.run(from: filled.old, root: filled.root, index: filled.index(), now: anOldDate) { step in
            if step == .finishing { try "mine".write(to: filled.new.appendingPathComponent("mine.txt"), atomically: true, encoding: .utf8) }
        }
    } != nil, "a folder that was empty at the start is looked at again before it's replaced")
    expectEqual(Array(everything(in: filled.new).keys), ["mine.txt"], "so nothing in it is lost")

    // An empty one is no hindrance, and what goes wrong once the new folder is in use is only named.
    let late = try fresh("late")
    try manager.createDirectory(at: late.new, withIntermediateDirectories: true)
    let locked = late.at("work/shop/.agents/skills/plan-slices")
    expectEqual(try ProcessRunner.run("/usr/bin/chflags", ["-h", "uchg", locked]).status, 0, "a made-up link can be locked")
    defer { _ = try? ProcessRunner.run("/usr/bin/chflags", ["-h", "nouchg", locked]) }
    // A note of someone's own, beside Graphitree's copies.
    try "Mine\n".write(toFile: late.at("ai-memory/work/mine.md"), atomically: true, encoding: .utf8)
    struct Stopped: Error {}
    let named = try DataMove.run(from: late.old, root: late.root, index: late.index(), now: anOldDate) { if !$0.canFail { throw Stopped() } }.report
    check(DataFolder.isOne(late.new), "an empty graphitree-data is filled, and nothing after that stops the move")
    check(named.unfinished.contains { $0.hasPrefix(".agents/skills/plan-slices in work/shop still points at the old folder") } && named.relinked.isEmpty, "a link that can't be changed is named")
    expectEqual(try manager.contentsOfDirectory(atPath: (locked as NSString).deletingLastPathComponent), ["plan-slices"], "with nothing half made beside it")
    expectEqual((try? manager.subpathsOfDirectory(atPath: late.at("ai-memory")))?.sorted(), ["work", "work/mine.md"], "someone's own note stays when Graphitree's copies go")
    expectEqual(try ProcessRunner.run("/usr/bin/chflags", ["-h", "nouchg", locked]).status, 0, "once the link isn't locked any more")
    let solved = try DataMove.run(from: late.old, root: late.root, index: late.index(), now: anOldDate).report
    check(!solved.unfinished.contains { $0.contains("still points at the old folder") } && solved.relinked == ["work/shop"], "the next launch puts it right, and no longer names it")

    // The Mac went off halfway, and then the move ran again.
    let cut = try fresh("cut")
    let partial = cut.root.appendingPathComponent("graphitree-data.partial")
    try manager.createDirectory(at: partial, withIntermediateDirectories: true)
    try "{\"half".write(to: partial.appendingPathComponent("playbook.json"), atomically: true, encoding: .utf8)
    try DataFolder.mark(partial)
    expectEqual(try move(cut).lost.count, 1, "a move that was cut off starts again")
    check(PlaybookFile.load(from: cut.new).libraries.count == 1 && !manager.fileExists(atPath: partial.path), "from the old files, not the half-copied ones")
    let mine = try fresh("mine")
    let notOurs = mine.root.appendingPathComponent("graphitree-data.partial")
    try manager.createDirectory(at: notOurs, withIntermediateDirectories: true)
    try "mine".write(to: notOurs.appendingPathComponent("mine.txt"), atomically: true, encoding: .utf8)
    check(problem { try move(mine) } != nil && everything(in: notOurs).count == 1, "someone's own folder with the half-made name isn't cleared away")

    // Something changed while it was copied.
    let busy = try fresh("busy")
    let changed = problem {
        try DataMove.run(from: busy.old, root: busy.root, index: busy.index(), now: anOldDate) { step in
            if step == .checking { try "{}".write(to: busy.old.appendingPathComponent("folders.json"), atomically: true, encoding: .utf8) }
        }
    }
    expectEqual(changed, "folders.json changed while it was being copied, so nothing was moved. Try again.", "a file that changes while it's copied stops the move")
    check(!manager.fileExists(atPath: busy.new.path), "with no new folder")

    // The old graph is gone or broken.
    let broken = try fresh("broken")
    try "{".write(to: broken.old.appendingPathComponent("graph.json"), atomically: true, encoding: .utf8)
    let unread = try move(broken)
    expectEqual(unread.lost.count, 2, "with a broken graph.json, hidden items can't be matched and are named")
    check(unread.problems.contains { $0.hasPrefix("graph.json can't be read") } && unread.moved.contains("playbook.json"), "with the reason, and everything else still moves")
    let noGraph = try fresh("no-graph")
    try manager.removeItem(at: noGraph.old.appendingPathComponent("graph.json"))
    expectEqual(try move(noGraph).lost.count, 2, "the same without one")

    // The whole folder was moved by hand, so graphify's note of where it is leads nowhere.
    let elsewhere = try fresh("elsewhere")
    let index = try elsewhere.index()
    // 0.11 wrote a line for each worktree, which would be its main folder's once the worktree is gone.
    let fix = elsewhere.root.appendingPathComponent("work/shop-fix", isDirectory: true), ignored = elsewhere.root.appendingPathComponent(".graphifyignore")
    try manager.createDirectory(at: fix, withIntermediateDirectories: true)
    try "gitdir: \(elsewhere.root.path)/work/shop/.git/worktrees/shop-fix\n".write(to: fix.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    try (String(contentsOf: ignored, encoding: .utf8) + "\n/work/shop-fix/\n").write(to: ignored, atomically: true, encoding: .utf8)
    try "/made-up/old/place\n".write(to: elsewhere.old.appendingPathComponent(".graphify_root"), atomically: true, encoding: .utf8)
    let stale = try DataMove.run(from: elsewhere.old, root: elsewhere.root, index: index, now: anOldDate)
    expectEqual(stale.report.leftOut, 2, "what's left out is carried from beside the folder, wherever graphify thinks it is")
    expectEqual([stale.report.problems.count, stale.report.unfinished.count], [1, 1], "with the same things to look at")
    let staleLines = try LeftOut.now(for: GraphSource(outDirectory: stale.folder)).lines
    check(staleLines.allSatisfy { $0.project != "work/shop-fix" }, "but no line for a worktree, which is left out anyway")

    // One that was gone before the move looks the same as a project that was deleted.
    let gone = try fresh("gone-worktree")
    let goneList = gone.root.appendingPathComponent(".graphifyignore")
    try (String(contentsOf: goneList, encoding: .utf8) + "\n/work/shop-fix/\n/away/acme/\n").write(to: goneList, atomically: true, encoding: .utf8)
    let without = try DataMove.run(from: gone.old, root: gone.root, index: gone.index(), now: anOldDate)
    let goneLines = try LeftOut.now(for: GraphSource(outDirectory: without.folder)).lines.map(\.project)
    check(!goneLines.contains("work/shop-fix"), "a line for a folder that isn't there any more isn't carried")
    check(without.report.problems.contains("work/shop-fix isn't there any more, so it isn't on the list of what's left out."), "and is named")

    // Something was left out in Graphitree before the folder moved.
    let listed = try fresh("listed")
    _ = try LeftOut.change(in: GraphSource(outDirectory: listed.old), adding: [.init(project: "home/notes", pattern: "/drafts/")])
    let whole = LeftOut.load(from: listed.old)
    let withList = try move(listed)
    expectEqual(LeftOut.load(from: listed.new), whole, "a list that's Graphitree's own already comes along as it is")
    check(reportText(withList).contains("What you left out: left-out.json") && !reportText(withList).contains(".graphifyignore"), "and the report doesn't say it came from graphify's")

    // Separate graphs, with two folders of one label, one of them switched off.
    let split = try fresh("split")
    func labels(isOn: Bool) -> FolderMap { FolderMap(folders: [FolderLabel(path: "work", purpose: .work), FolderLabel(path: "jobs", purpose: .work), FolderLabel(path: "home", purpose: .personal), FolderLabel(path: "attic", purpose: .work, isIncluded: isOn)]) }
    try FolderFile.save(labels(isOn: false), to: split.old)
    try saveOldGraphs([GraphPlan(id: "h", name: "Home", areaIDs: ["home"], isHome: true), GraphPlan(id: "w", name: "Work", areaIDs: ["work"])], to: split.old)
    _ = try move(split)
    expectEqual(GraphPlans.load(from: split.new)?.map(\.areaIDs), [["home"], ["work", "jobs"]], "separate graphs list every folder that's in them after the move")
    try FolderFile.save(labels(isOn: true), to: split.new)
    expectEqual(GraphPlans.load(from: split.new)?.map(\.areaIDs), [["home"], ["work", "jobs"]], "so a folder that's switched on later isn't put in one by its label")

    // The Playbook is a link to somewhere else.
    let linked = try fresh("linked")
    let real = linked.root.deletingLastPathComponent().appendingPathComponent("dotfiles-playbook.json")
    try manager.moveItem(at: linked.old.appendingPathComponent("playbook.json"), to: real)
    try manager.createSymbolicLink(at: linked.old.appendingPathComponent("playbook.json"), withDestinationURL: real)
    _ = try move(linked)
    expectEqual(PlaybookFile.load(from: linked.new).libraries.count, 1, "a Playbook that was a link is copied, not lost")
    check((try? manager.destinationOfSymbolicLink(atPath: linked.new.path + "/playbook.json")) == nil, "as a file")

    // A repo with a map of its own, where git follows the old folder.
    let repo = base.appendingPathComponent("depot", isDirectory: true)
    let old = repo.appendingPathComponent("graphify-out", isDirectory: true)
    try manager.createDirectory(at: old, withIntermediateDirectories: true)
    try "{}".write(to: old.appendingPathComponent("playbook.json"), atomically: true, encoding: .utf8)
    try "vendor/\n".write(to: repo.appendingPathComponent(".graphifyignore"), atomically: true, encoding: .utf8)
    try madeUpGit(repo, "init", "-q")
    func moveRepo() throws -> URL { try DataMove.run(from: old, root: repo, index: GraphIndex.openCombined(source: GraphSource(outDirectory: old), cacheDirectory: base), now: anOldDate).folder }
    let hidden = try moveRepo()
    expectEqual(try madeUpGit(repo, "status", "--porcelain"), "?? .graphifyignore\n?? graphify-out/\n", "in a single repo the new folder is hidden from git")
    try manager.removeItem(at: hidden)
    try manager.removeItem(at: repo.appendingPathComponent(".git/info/exclude"))
    try madeUpGit(repo, "add", "-A")
    try madeUpGit(repo, "commit", "-q", "-m", "Start")
    let followed = try moveRepo()
    expectEqual(try madeUpGit(repo, "status", "--porcelain"), "?? graphitree-data/\n", "unless git follows the old one")
    expectEqual(LeftOut.load(from: followed).patterns(for: "depot"), ["**/vendor/", "/graphitree-data/"], "and then it's left out of the index, so it's never read as code")
}

func toolChangeChecks() throws {
    let base = try checkFolder("tool-changes")
    defer { try? FileManager.default.removeItem(at: base) }
    let manager = FileManager.default
    let home = base.path + "/home", root = base.path + "/repos", bin = base.appendingPathComponent("trash", isDirectory: true)
    let folder = URL(fileURLWithPath: root + "/graphitree-data", isDirectory: true)
    func write(_ text: String, _ path: String) throws {
        try manager.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
    func text(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
    func exists(_ path: String) -> Bool { WorkflowServing.exists(path) }
    func toTrash(_ url: URL) throws {
        try manager.createDirectory(at: bin, withIntermediateDirectories: true)
        try manager.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent))
    }
    func pending(_ customFiles: [String] = []) -> [ToolChange] { ToolChange.pending(home: home, folder: folder, root: root, customFiles: customFiles) }
    func apply(_ change: ToolChange?) -> String? { problem { try change?.apply(now: now, trash: toTrash) } }
    let now = anOldDate.addingTimeInterval(3 * 86_400)
    let oldGuide = root + "/graphify-out/AGENT_GUIDE.md", newGuide = root + "/graphitree-data/AGENT_GUIDE.md"
    /// Graphitree 0.11's lines.
    func oldBlock(_ guide: String) -> String { "\(AgentSetup.startMarker)\n## Code knowledge base\nA knowledge graph of the code. Read `\(guide)` and follow its steps.\n\(AgentSetup.endMarker)" }

    let claudeMd = home + "/.claude/CLAUDE.md", codexMd = home + "/.codex/AGENTS.md"
    try write("# Mine\nmy own line\n\n\(oldBlock(oldGuide))\n\n# graphify\n- **graphify** (`~/.claude/skills/graphify/SKILL.md`)\nmy last line\n", claudeMd)
    try write("my own line\n", codexMd)
    let desktop = home + "/Library/Application Support/Claude/claude_desktop_config.json"
    let desktopBefore = "{\n  \"zoom\": 2,\n  \"mcpServers\": {\n    \"graphitree\": {\"command\": \"/App/graphitree-cli\", \"args\": [\"mcp\", \"--graph\", \"\(root)/graphify-out\"]},\n    \"files\": {\"command\": \"files\", \"args\": [\"\(root)\"]}\n  },\n  \"account\": \"me\"\n}\n"
    try write(desktopBefore, desktop)
    let skill = home + "/.claude/skills/graphify", notGraphifys = home + "/.codex/skills/graphify"
    try write("---\nname: graphify\ndescription: A graph of anything.\n---\nRun it.\n", skill + "/SKILL.md")
    try write("More.\n", skill + "/references/more.md")
    try write("---\nname: my-graphs\ndescription: Mine.\n---\nMine.\n", notGraphifys + "/SKILL.md")

    // MARK: What's found

    let found = pending()
    expectEqual(found.map { $0.kind }, [.pointer, .chatApp, .graphifySkill, .yours], "each place in AI tools' settings is found")
    expectEqual(found.map { $0.tool }, ["Claude Code", "Claude Desktop", "Claude Code", "Claude Code"], "with the tool it's for")
    check(!found.contains { $0.file == notGraphifys }, "a skill of another name there is never offered")
    let yours = found.last
    check(yours?.after == nil && yours?.before == "# graphify\n- **graphify** (`~/.claude/skills/graphify/SKILL.md`)", "what you wrote about graphify yourself is only shown")
    expectEqual(found.first?.before, oldBlock(oldGuide), "a change shows what's there now")
    expectEqual(found.first?.after, AgentSetup.block(guidePath: newGuide, root: root), "and what it becomes")

    // MARK: Applying them

    expectEqual(apply(found.first), nil, "the pointer can be changed")
    expectEqual(text(claudeMd), "# Mine\nmy own line\n\n\(AgentSetup.block(guidePath: newGuide, root: root))\n\n# graphify\n- **graphify** (`~/.claude/skills/graphify/SKILL.md`)\nmy last line\n", "only Graphitree's marked lines change")
    check(text(claudeMd + ".graphitree-backup-2026-12-17").contains("graphify-out"), "and the file is copied aside first")
    expectEqual(apply(found[1]), nil, "so can a chat app's setting")
    expectEqual(text(desktop), desktopBefore.replacingOccurrences(of: "graphify-out", with: "graphitree-data"), "where only the folder changes, not the order or anyone's other settings")
    check(exists(desktop + ".graphitree-backup-2026-12-17"), "with a copy as well")
    expectEqual(apply(found[2]), nil, "graphify's skill can go")
    check(!exists(skill) && exists(bin.path + "/graphify/references/more.md"), "to the Trash, whole")
    let before = text(claudeMd)
    expectEqual(apply(yours), nil, "applying what's only shown")
    expectEqual(text(claudeMd), before, "changes nothing")
    expectEqual(pending().map { $0.kind }, [.yours], "afterwards only what's yours is left")

    // MARK: Files that changed since they were shown

    try write(oldBlock(oldGuide) + "\n", codexMd)
    let shown = pending().first { $0.kind == .pointer }
    try write("my own line\n", codexMd)
    check(apply(shown)?.contains("changed since") == true, "a file that changed since it was shown isn't changed")
    expectEqual(text(codexMd), "my own line\n", "and lines someone took out don't come back")
    try write("---\nname: graphify\n---\n", skill + "/SKILL.md")
    let offered = pending().first { $0.kind == .graphifySkill }
    try write("---\nname: mine-now\n---\n", skill + "/SKILL.md")
    check(apply(offered)?.contains("changed since") == true && exists(skill), "nor does a skill that's become someone's own go")

    // MARK: Other places

    try write(oldBlock(base.path + "/other/graphify-out/AGENT_GUIDE.md"), codexMd)
    check(!pending().contains { $0.kind == .pointer }, "a pointer to another folder's guide isn't this one's to change")
    try write(oldBlock("~/made-up/graphify-out/AGENT_GUIDE.md"), codexMd)
    let atHome = NSHomeDirectory() + "/made-up"
    expectEqual(ToolChange.pending(home: home, folder: URL(fileURLWithPath: atHome + "/graphitree-data"), root: atHome).first?.file, codexMd, "a pointer that starts with ~ is found")
    let custom = base.path + "/tool/AGENTS.md"
    try write(oldBlock(oldGuide), custom)
    expectEqual(pending([base.path + "/tool"]).first?.file, custom, "a file you added yourself is looked at too")
    try write("{\"servers\":{\"graphitree\":{\"type\":\"stdio\",\"command\":\"c\",\"args\":[\"mcp\",\"--graph\",\"\((root + "/graphify-out/").replacingOccurrences(of: "/", with: "\\/"))\"]}}}", home + "/Library/Application Support/Code/User/mcp.json")
    let code = pending().first { $0.kind == .chatApp }
    expectEqual(apply(code), nil, "settings that escape their slashes can be changed")
    check(text(home + "/Library/Application Support/Code/User/mcp.json").contains("graphitree-data") && !pending().contains { $0.kind == .chatApp }, "to the new folder")
    try write("{\"mcpServers\":{\"graphify\":{\"command\":\"python\",\"args\":[\"-m\",\"graphify.serve\",\"\(root)/graphify-out/graph.json\"]}}}", home + "/.cursor/mcp.json")
    expectEqual(pending().first { $0.file.hasSuffix(".cursor/mcp.json") }.map { [$0.before ?? "", $0.after ?? "none"] }, ["graphify: python -m graphify.serve \(root)/graphify-out/graph.json", "none"], "graphify's own server is shown")
    try write("// mine\n{\"mcpServers\": {\"graphitree\": {\"args\": [\"mcp\", \"--graph\", \"\(root)/graphify-out\"]}}}", home + "/.lmstudio/mcp.json")
    expectEqual(pending().first { $0.file.hasSuffix(".lmstudio/mcp.json") }?.kind, .yours, "settings that can't be read are shown, not changed")
    try write("export const plugin = 'graphify'\n", home + "/.config/opencode/plugins/graphify.js")
    expectEqual(pending().filter { $0.kind == .graphifySkill }.map { $0.tool }, ["OpenCode"], "graphify's OpenCode plugin goes with its skill")
    try write("---\nname: graphify\n---\n", home + "/.agents/skills/graphify/SKILL.md")
    expectEqual(pending().filter { $0.kind == .graphifySkill }.map { $0.tool }, ["Other AI tools", "OpenCode"], "and the one in the folder tools share is found")

    // MARK: Settings that are links, as with a dotfiles folder

    let real = base.path + "/dotfiles/CLAUDE.md"
    try write("my own line\n\(oldBlock(oldGuide))\n", real)
    try manager.removeItem(atPath: claudeMd)
    try manager.removeItem(atPath: claudeMd + ".graphitree-backup-2026-12-17")
    try manager.createSymbolicLink(atPath: claudeMd, withDestinationPath: "../../dotfiles/CLAUDE.md")
    try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: real)
    expectEqual(apply(pending().first { $0.kind == .pointer }), nil, "a settings file that's a link can be changed")
    expectEqual(try? manager.destinationOfSymbolicLink(atPath: claudeMd), "../../dotfiles/CLAUDE.md", "it stays a link")
    check(text(real).contains("graphitree-data"), "the file it leads to is what changes")
    check(text(claudeMd + ".graphitree-backup-2026-12-17").contains("graphify-out"), "and the copy has the old text, not a link to the new one")
    expectEqual((try manager.attributesOfItem(atPath: real)[.posixPermissions] as? NSNumber)?.intValue, 0o600, "with who may read it as it was")
}
