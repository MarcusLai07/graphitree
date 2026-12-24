import Foundation

// Checks for what `graphitree ask` and `affected` answer, and the MCP tools with them: which
// projects a question is about, then the answers themselves. A stand-in answers for codegraph, so
// none is needed. Called from main.swift.

/// What something says when it can't be done, or nil when it can.
func problem<T>(_ work: () throws -> T) -> String? {
    do {
        _ = try work()
        return nil
    } catch { return error.localizedDescription }
}

extension GraphCopies {
    /// What 0.11 wrote beside the projects for graphify to read.
    static let madeUp = [
        "ai-memory/work/shop/cart.md": "<!-- Copied by Graphitree from Claude Code's memory: ~/.claude/projects/-made-up/memory/cart.md. Edit the original. Graphitree rewrites this copy. -->\nThe cart holds lines.\n",
        "playbook/PLAYBOOK.md": "<!-- A copy of graphify-out/PLAYBOOK.md that Graphitree keeps here so graphify adds it to the knowledge graph. -->\n\n# Playbook\n",
    ]
}

/// Two main folders, Work and Home, each a separate graph, with one project left out.
struct MadeUpRoot {
    let root: URL
    let out: URL

    init(_ root: URL) throws {
        self.root = root
        out = root.appendingPathComponent("graphitree-data", isDirectory: true)
        for project in ["work/shop", "work/till", "home/notes", "home/old"] { try repo(project) }
        for other in ["graphify-out", "graphify-out.before", ".hidden/thing"] { try folder(other) }
        for (file, text) in GraphCopies.madeUp { try text.write(to: folder((file as NSString).deletingLastPathComponent).appendingPathComponent((file as NSString).lastPathComponent), atomically: true, encoding: .utf8) }
        try FolderFile.save(FolderMap(folders: [
            FolderLabel(path: "work", purpose: .work, holdsProjects: true),
            FolderLabel(path: "home", purpose: .personal, holdsProjects: true),
        ]), to: out)
        try GraphPlans.save([
            GraphPlan(id: "w", name: "Work", areaIDs: ["work"]),
            GraphPlan(id: "h", name: "Home", areaIDs: ["home"], isHome: true),
        ], to: out)
    }

    let leftOut = LeftOut(lines: [.init(project: "home/old", pattern: "")])
    var source: GraphSource { GraphSource(outDirectory: out) }
    var places: ProjectPlaces { ProjectPlaces(source: source, leftOut: leftOut) }

    func at(_ path: String) -> String { path.hasPrefix("/") ? path : root.appendingPathComponent(path).path }

    @discardableResult
    func folder(_ path: String) throws -> URL {
        let url = URL(fileURLWithPath: at(path), isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func repo(_ path: String) throws {
        try folder(path + "/src")
        try folder(path + "/.git")
    }

    /// A git worktree of a repo, by the two files that say so.
    @discardableResult
    func worktree(_ path: String, of repo: String) throws -> URL {
        let url = try folder(path)
        try folder(path + "/src")
        let own = "\(at(repo))/.git/worktrees/\(url.lastPathComponent)"
        try "gitdir: \(own)\n".write(to: url.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        // Its repo can be one that's gone.
        if FileManager.default.fileExists(atPath: at(repo)) { try "../..\n".write(to: folder(own).appendingPathComponent("commondir"), atomically: true, encoding: .utf8) }
        return url
    }
}

func projectPlacesChecks() throws {
    let manager = FileManager.default
    let base = try checkFolder("places")
    defer { try? manager.removeItem(at: base) }
    let made = try MadeUpRoot(base.appendingPathComponent("repos", isDirectory: true))
    func scope(_ cwd: String, _ options: AskOptions = .init()) -> ProjectPlaces.Scope? { try? made.places.scope(from: made.at(cwd), options) }
    func refusal(_ cwd: String, _ options: AskOptions = .init()) -> String? { problem { try made.places.scope(from: made.at(cwd), options) } }
    func one(_ project: String, in folder: String? = nil) -> ProjectPlaces.Scope {
        .one(project: project, folder: URL(fileURLWithPath: made.at(folder ?? project), isDirectory: true), isWorktree: folder != nil)
    }

    // MARK: The projects

    expectEqual(made.places.projects(), ["home/notes", "work/shop", "work/till"], "the projects are the ones in each main folder, less what's left out, Graphitree's own folders and graphify's")
    expectEqual(ProjectPlaces.projects(root: made.root.path, map: FolderFile.load(from: made.out), leftOut: made.leftOut), ["home/notes", "work/shop", "work/till"], "starters and skills in other repos go by the same list")
    expectEqual(FolderScan.scan(root: made.root.path).folders.map(\.path), ["home", "work"], "and so do the main folders to label")
    let named = try MadeUpRoot(base.appendingPathComponent("named", isDirectory: true))
    // A repo of someone's own, though the copy is in it.
    try named.repo("playbook")
    try manager.removeItem(at: named.root.appendingPathComponent("ai-memory"))
    try named.folder("ai-memory")
    expectEqual(named.places.projects(), ["ai-memory", "home/notes", "playbook", "work/shop", "work/till"], "a project that only shares a name with one of Graphitree's copies is a project")
    expectEqual(made.places.graph(of: "work/shop"), "Work", "a project is in a separate graph")
    expectEqual(made.places.graph(of: "home/notes"), "Home", "as you arranged them")

    // MARK: Where it's asked

    expectEqual(scope("work/shop/src"), one("work/shop"), "inside a project, that project")
    expectEqual(scope("work"), .many(["work/shop", "work/till"]), "in a labelled folder, that folder")
    expectEqual(scope("."), .many(["home/notes", "work/shop", "work/till"]), "at the top, every project")
    expectEqual(scope("/"), .many(["home/notes", "work/shop", "work/till"]), "and so anywhere else, as a chat app asks")
    expectEqual(scope("graphitree-data"), .many(["home/notes", "work/shop", "work/till"]), "and in Graphitree's own folder")
    expectEqual(refusal("home/old"), "home/old is left out of the index in Graphitree, so there's nothing to ask.", "a left-out project says so")

    let outside = try made.worktree(base.appendingPathComponent("elsewhere/shop-fix").path, of: "work/shop").path
    expectEqual(scope(outside + "/src"), one("work/shop", in: outside), "in a worktree, the worktree, wherever it is")
    try made.worktree("work/shop/.claude/worktrees/fix", of: "work/shop")
    expectEqual(scope("work/shop/.claude/worktrees/fix/src"), one("work/shop", in: "work/shop/.claude/worktrees/fix"), "inside its main checkout too")
    try made.worktree("work/till-fix", of: "work/till")
    expectEqual(scope("work/till-fix"), one("work/till", in: "work/till-fix"), "and beside it")
    expectEqual(scope("work"), .many(["work/shop", "work/till"]), "but a worktree is never one of the projects")
    try made.worktree("home/old-fix", of: "home/old")
    check(refusal("home/old-fix")?.hasPrefix("home/old is left out") == true, "a worktree of a left-out project is left out with it")
    try made.worktree("home/old/.claude/worktrees/fix", of: "home/old")
    check(refusal("home/old/.claude/worktrees/fix")?.hasPrefix("home/old is left out") == true, "and so is one inside it")
    try made.worktree("work/visitor", of: "/nowhere/visitor")
    expectEqual(scope("work/visitor"), one("work/visitor", in: "work/visitor"), "a worktree of a repo that isn't here is asked by itself")
    // Arrange leaves every worktree out, and the list then names it.
    let listed = ProjectPlaces(source: made.source, leftOut: LeftOut(lines: made.leftOut.lines + [.init(project: "work/visitor", pattern: "")]))
    expectEqual(try? listed.scope(from: made.at("work/visitor"), .init()), one("work/visitor", in: "work/visitor"), "also when the list of what's left out names it")

    // A project can be a link to a folder somewhere else. A tool working there reports the true path.
    let linkedRoot = try MadeUpRoot(base.appendingPathComponent("with-a-link", isDirectory: true))
    let kite = base.appendingPathComponent("elsewhere/kite", isDirectory: true)
    try linkedRoot.repo(kite.path)
    try manager.createSymbolicLink(at: linkedRoot.root.appendingPathComponent("home/kite"), withDestinationURL: kite)
    expectEqual(try linkedRoot.places.scope(from: kite.path + "/src", .init()), .one(project: "home/kite", folder: linkedRoot.root.appendingPathComponent("home/kite", isDirectory: true), isWorktree: false), "in a project that's a linked folder, that project")
    expectEqual(try linkedRoot.places.scope(from: kite.path, .init(everywhere: true)), .many(["home/kite", "home/notes"]), "and everywhere is its own graph")

    // MARK: Saying what to ask

    expectEqual(scope("home/notes", .init(everywhere: true)), .many(["home/notes"]), "everywhere stays in the project's own graph")
    expectEqual(scope(outside, .init(everywhere: true)), .many(["work/shop", "work/till"]), "from a worktree, in its project's")
    expectEqual(scope("work", .init(everywhere: true)), .many(["work/shop", "work/till"]), "from a main folder, in the graphs its projects are in")
    expectEqual(scope("/", .init(everywhere: true)), .many(["home/notes", "work/shop", "work/till"]), "and from elsewhere it's every project")
    expectEqual(scope("home/notes", .init(all: true)), .many(["home/notes", "work/shop", "work/till"]), "only the command's --all crosses graphs")
    expectEqual(scope("home/notes", .init(graph: "Work")), .many(["work/shop", "work/till"]), "a named graph wins over where it's asked")
    expectEqual(scope("home/notes", .init(graph: "work", all: true)), .many(["work/shop", "work/till"]), "however it's written, and over --all")
    expectEqual(refusal("work/shop", .init(graph: "Play")), "There's no graph called Play. The graphs are Work, Home.", "a wrong graph names the right ones")
    try GraphPlans.save([GraphPlan(id: "w", name: "Day Job", areaIDs: ["work"]), GraphPlan(id: "h", name: "Home", areaIDs: ["home"], isHome: true)], to: made.out)
    expectEqual(scope("home/notes", .init(graph: "day-job")), .many(["work/shop", "work/till"]), "a graph's name can be written without spaces")
    try GraphPlans.save([GraphPlan(id: "w", name: "Work", areaIDs: ["work"]), GraphPlan(id: "h", name: "Home", areaIDs: ["home"], isHome: true)], to: made.out)

    expectEqual(scope("/", .init(project: "shop")), one("work/shop"), "a project can be named by its last part")
    expectEqual(scope("home/notes", .init(project: "work/shop/", folder: "home")), one("work/shop"), "or in full, and it wins over a folder")
    expectEqual(scope(outside, .init(project: "shop")), one("work/shop", in: outside), "naming the project of the worktree you're in is asking the worktree")
    expectEqual(scope(outside, .init(project: "till")), one("work/till"), "and naming another isn't")
    expectEqual(scope("/", .init(project: "till-fix")), one("work/till", in: "work/till-fix"), "a worktree beside the projects can be named too")
    expectEqual(refusal("/", .init(project: "x")), "There's no project called x. list_folders shows the folders.", "a wrong name says so")
    expectEqual(refusal("/", .init(project: "old")), "home/old is left out of the index in Graphitree, so there's nothing to ask.", "and so does a left-out one")
    try made.repo("home/shop")
    expectEqual(refusal("/", .init(project: "shop")), "There's more than one project called shop: home/shop, work/shop. Name one in full.", "two with one name are told apart")

    expectEqual(scope("home/notes", .init(folder: "Work/")), .many(["work/shop", "work/till"]), "a folder can be named, however it's written")
    expectEqual(scope("/", .init(folder: "work/till")), one("work/till"), "one that is a project is that project")
    expectEqual(refusal("/", .init(folder: "play")), "There's no folder called play. list_folders shows the folders.", "a wrong folder says so")

    // MARK: Other ways of arranging them

    var map = FolderMap(folders: [
        FolderLabel(path: "work", purpose: .work, holdsProjects: true),
        FolderLabel(path: "home", purpose: .personal, holdsProjects: true, isIncluded: false),
    ])
    try FolderFile.save(map, to: made.out)
    expectEqual(made.places.projects(), ["work/shop", "work/till"], "a main folder that's switched off leaves out what's in it")
    check(refusal("/", .init(folder: "home")) == "home is left out of the index in Graphitree, so there's nothing to ask.", "and says so")
    (map.folders[0].isIncluded, map.folders[1].isIncluded) = (false, true)
    try FolderFile.save(map, to: made.out)
    expectEqual(made.places.leftOutProjects().filter { $0.hasPrefix("work/") }, ["work/shop", "work/till"], "the ones that are left out are projects too, so a worktree isn't one of them")
    map.folders[0].isIncluded = true
    map.placement["work/till"] = .leftOut(reason: "Reference")
    try FolderFile.save(map, to: made.out)
    expectEqual(made.places.projects(), ["home/notes", "home/shop", "work/shop"], "so does leaving out one project in Arrange")
    map.placement = [:]
    try FolderFile.save(map, to: made.out)

    // A folder that came after the labels were saved goes in the first graph, as in Arrange.
    try made.repo("lab")
    expectEqual(made.places.graph(of: "lab"), "Work", "a new folder without a label is in the graph Arrange shows it in")
    expectEqual(scope("lab"), one("lab"), "and can be asked")
    try made.repo("archive")
    expectEqual(made.places.graph(of: "archive"), "Work", "also one whose name sounds like old work, because it's indexed until you leave it out")
    try FileManager.default.removeItem(atPath: made.at("archive"))

    try GraphPlans.save([GraphPlan(id: "w", name: "Machine-wide", areaIDs: ["work", "home"])], to: made.out)
    check(made.places.graph(of: "work/shop") == nil, "with one graph, a project isn't in a separate one")
    expectEqual(scope("home/notes", .init(everywhere: true)), .many(["home/notes", "home/shop", "lab", "work/shop", "work/till"]), "so everywhere is everything")
    expectEqual(refusal("/", .init(graph: "Work")), "There's only one graph here.", "and there's no other to name")

    // A map of a single repo.
    let alone = base.appendingPathComponent("alone", isDirectory: true)
    try FileManager.default.createDirectory(at: alone.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: alone.appendingPathComponent("src/deep"), withIntermediateDirectories: true)
    let single = ProjectPlaces(source: GraphSource(outDirectory: alone.appendingPathComponent("graphitree-data")), leftOut: LeftOut(lines: []))
    expectEqual(single.projects(), ["alone"], "a map of a single repo has one project, the repo")
    let fix = base.appendingPathComponent("alone-fix", isDirectory: true), ofWorktree = fix.appendingPathComponent(DataFolder.name)
    try FileManager.default.createDirectory(at: ofWorktree, withIntermediateDirectories: true)
    try "gitdir: /repos/alone/.git/worktrees/alone-fix\n".write(to: fix.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    expectEqual(ProjectPlaces(source: GraphSource(outDirectory: ofWorktree), leftOut: LeftOut(lines: [])).projects(), ["alone-fix"], "also when that's a worktree with a map of its own")
    expectEqual(try single.scope(from: alone.path + "/src/deep", .init()), .one(project: "alone", folder: alone, isWorktree: false), "which is what's asked inside it")
    expectEqual(try single.scope(from: "/", .init(everywhere: true)), .one(project: "alone", folder: alone, isWorktree: false), "and from anywhere else")
}

func leftOutNowChecks() throws {
    let base = try checkFolder("left-out-now")
    defer { try? FileManager.default.removeItem(at: base) }
    let made = try MadeUpRoot(base.appendingPathComponent("repos", isDirectory: true))
    func now() throws -> [LeftOut.Line] { try LeftOut.now(for: made.source).lines }
    func write(_ text: String, _ url: URL) throws { try text.write(to: url, atomically: true, encoding: .utf8) }

    expectEqual(try now(), [], "with no list, nothing is left out")
    try write("# mine\n/home/old/\n/work/shop/legacy/\n", made.root.appendingPathComponent(".graphifyignore"))
    expectEqual(try now(), [.init(project: "home/old", pattern: ""), .init(project: "work/shop", pattern: "/legacy/")], "before Graphitree has a list of its own, graphify's counts")
    let own = LeftOut(lines: [.init(project: "work/till", pattern: "")])
    try own.save(to: made.out)
    expectEqual(try now(), own.lines, "once it has, only that one does")
    try write("not a list", made.out.appendingPathComponent(LeftOut.fileName))
    expectEqual(problem(now), "left-out.json can't be read, so nothing is indexed until it's put right.", "a list that can't be read isn't taken for an empty one")

    let alone = base.appendingPathComponent("alone", isDirectory: true)
    try FileManager.default.createDirectory(at: alone.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try write("/legacy/\nsrc/old.ts\n*.min.js\n", alone.appendingPathComponent(".graphifyignore"))
    expectEqual(try LeftOut.now(for: GraphSource(outDirectory: alone.appendingPathComponent("graphitree-data"))).patterns(for: "alone"),
                ["/legacy/", "/src/old.ts", "*.min.js"], "in a map of a single repo, the paths are from the repo")
}

/// The made-up projects with code in them, and a stand-in to ask about it.
struct AnswerBench {
    let made: MadeUpRoot
    let standIn = StandIn()
    let cache: URL, locks: URL

    init(_ base: URL) throws {
        made = try MadeUpRoot(base.appendingPathComponent("repos", isDirectory: true))
        cache = base.appendingPathComponent("cache", isDirectory: true)
        locks = base.appendingPathComponent("locks", isDirectory: true)
        try made.leftOut.save(to: made.out)
        standIn.code[made.at("work/shop")] = Self.shop
        standIn.code[made.at("work/till")] = MadeUpCode(files: ["src/drawer.ts"], items: [("function", "openDrawer", "src/drawer.ts", 4), ("function", "sumCart", "src/drawer.ts", 9)], links: [("calls", "openDrawer", "sumCart", 5)])
    }

    static let shop = MadeUpCode(
        files: ["src/cart/cart.ts", "src/pay/checkout.ts"],
        items: [("class", "Cart", "src/cart/cart.ts", 8), ("method", "Cart::add", "src/cart/cart.ts", 12), ("function", "submitOrder", "src/pay/checkout.ts", 38)],
        links: [("imports", "src/pay/checkout.ts", "Cart::add", 3), ("calls", "submitOrder", "Cart::add", 40)]
    )

    func answers(in cwd: String, isInstalled: Bool = true) -> Answers {
        Answers(source: made.source, cwd: made.at(cwd), program: isInstalled ? standIn.program : nil, cacheDirectory: cache, locks: locks)
    }
    func index(_ project: String) -> ProjectIndex { ProjectIndex(folder: URL(fileURLWithPath: made.at(project), isDirectory: true), program: standIn.program, locks: locks) }
    func combined(in other: URL? = nil) throws -> GraphIndex { try GraphIndex.openCombined(source: made.source, cacheDirectory: other ?? cache) }

    /// Says a project's last refresh was then.
    func date(_ project: String, _ date: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: made.at(project) + "/.graphitree/refreshed")
    }
}

/// 14 December 2026, 09:20, where this Mac is.
let anOldDate = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 9, minute: 20))!

func askChecks() throws {
    let base = try checkFolder("ask")
    defer { try? FileManager.default.removeItem(at: base) }
    let bench = try AnswerBench(base)
    let standIn = bench.standIn
    func ask(_ question: String, in cwd: String = "work/shop", _ options: AskOptions = .init()) throws -> Answers.Answer { try bench.answers(in: cwd).ask(question, options) }
    func text(_ question: String, in cwd: String = "work/shop", _ options: AskOptions = .init()) -> String { (try? ask(question, in: cwd, options).text) ?? "" }

    // MARK: Inside a project

    _ = try ask("cart")
    standIn.forget()
    expectEqual(text("--where is the cart", in: "work/shop/src"), "made-up answer", "codegraph's answer comes back as it is")
    expectEqual(standIn.calls.map(\.arguments), [["sync", "."], ["explore", "--", "--where is the cart"]], "it refreshes, then asks, whatever the question starts with")
    expectEqual(Set(standIn.calls.map(\.project)), [bench.made.at("work/shop")], "in the project's own folder")
    expectEqual(try bench.combined().projectStatuses().map(\.project), ["work/shop"], "and the project is in the combined index from then on")

    standIn.answer = { _ in "Found 5 symbols across 3 files.\n" }
    expectEqual(try ask("cart").found, 5, "how much was found is read from the answer")
    standIn.answer = { _ in "No relevant code found for \"cart\"\n" }
    expectEqual(try ask("cart").found, 0, "and so is that nothing was")
    standIn.answer = { _ in "made-up answer" }
    expectEqual(try ask("cart").found, 1, "an answer that doesn't say counts as one")

    standIn.answer = { _ in "first line\nsecond line\n" + String(repeating: "x", count: 100) }
    expectEqual(text("cart", .init(budget: 10)), "first line\nsecond line\n[Cut to fit the budget.]", "a budget cuts the answer after a whole line, four characters to a token")
    expectEqual(text("cart", .init(budget: 1)), "firs\n[Cut to fit the budget.]", "or in one, when not even the first fits")
    standIn.answer = { _ in "one\nfour\nmore lines" }
    expectEqual(text("cart", .init(budget: 2)), "one\nfour\n[Cut to fit the budget.]", "a line that just fits stays whole")
    standIn.answer = { _ in "first line\nsecond line\n" + String(repeating: "x", count: 100) }
    expectEqual(text("cart", .init(budget: -5)), "\n[Cut to fit the budget.]", "a budget below nothing is nothing")
    check(text("cart").hasSuffix("xxx"), "without a budget, all of it comes back")
    expectEqual(text("cart", .init(budget: 40)), text("cart"), "and within one too")
    standIn.answer = { _ in "made-up answer" }

    // MARK: In the app

    standIn.forget()
    let searched = try bench.answers(in: "work/shop").search("cart drawer")
    expectEqual(Set(searched.items.map(\.project)), ["work/shop", "work/till"], "the app's own search looks in every project, wherever it's asked")
    expectEqual(searched.notes, [], "and has nothing to add when all of them are up to date")
    check(standIn.calls.contains { $0.project == bench.made.at("work/till") }, "because it brings them up to date first")
    for project in ["work/shop", "work/till"] { try bench.date(project, anOldDate) }
    standIn.forget()
    let atOnce = try bench.answers(in: "work/shop").searchNow("cart drawer")
    expectEqual(atOnce, searched, "what the last refresh left is there at once")
    expectEqual(standIn.calls.count, 0, "without asking codegraph anything, however old it is")
    expectEqual(Set(try bench.answers(in: "work/shop").searchNow("cart drawer", in: "work/till").items.map(\.project)), ["work/till"], "asked in one project, only that one is looked in")
    expectEqual(Set(try bench.answers(in: "work/shop").search("cart drawer", in: "work/till").items.map(\.project)), ["work/till"], "then too when it's brought up to date first")
    expectEqual(Set(standIn.calls.map(\.project)), [bench.made.at("work/till")], "which leaves the others for later")
    for search in [{ try bench.answers(in: "work/shop").searchNow("cart", in: "work/gone") }, { try bench.answers(in: "work/shop").search("cart", in: "work/gone") }] {
        check(problem { try search() }?.contains("work/gone") == true, "a project that isn't there or was left out is said to be, not searched for nothing")
    }
    standIn.fails[bench.made.at("work/till")] = "disk is full"
    try bench.date("work/till", anOldDate)
    expectEqual(try bench.answers(in: "work/shop").search("drawer").notes, ["Couldn't be refreshed, so these may be behind: work/till."], "it names one that may be behind")
    standIn.fails = [:]
    try FileManager.default.removeItem(atPath: bench.made.at("work/till") + "/.graphitree")

    // MARK: In a worktree

    let worktree = try bench.made.worktree(base.appendingPathComponent("elsewhere/shop-fix").path, of: "work/shop")
    standIn.code[worktree.path] = MadeUpCode(files: ["src/basket.ts"], items: [("function", "newBasket", "src/basket.ts", 1)], links: [])
    standIn.forget()
    expectEqual(text("cart", in: worktree.path + "/src"), "made-up answer", "a worktree answers too")
    expectEqual(Set(standIn.calls.map(\.project)), [worktree.path], "from its own index")
    expectEqual(try bench.combined().searchItems("basket cart", in: ["work/shop"]).map(\.label).sorted(), ["Cart", "add", "cart.ts"], "which never joins the combined one")
    standIn.fails[worktree.path] = "disk is full"
    try Data("not a database".utf8).write(to: ProjectDatabase.url(in: worktree))
    expectEqual(problem { try ask("cart", in: worktree.path) }, "work/shop couldn't be indexed: Failed to sync: disk is full", "one that can't be read says so, and its main checkout isn't asked instead")

    // MARK: When the index isn't current

    standIn.fails[bench.made.at("work/shop")] = "disk is full"
    try bench.date("work/shop", anOldDate)
    expectEqual(text("cart"), "This is from the index of 14 Dec 2026, 09:20. It couldn't be brought up to date: codegraph said “Failed to sync: disk is full”.\n\nmade-up answer", "an old index says how old it is")
    standIn.answer = { _ in String(repeating: "x", count: 100) }
    check(text("cart", .init(budget: 1)).hasPrefix("This is from the index of 14 Dec 2026"), "and a budget doesn't cut that off")
    standIn.answer = { _ in "made-up answer" }
    standIn.fails = [:]

    expectEqual(problem { try bench.answers(in: "work/shop", isInstalled: false).ask("cart", .init()) }, "codegraph 1.6.7 isn't installed. Open Graphitree to install it. If Graphitree was just updated, start your AI tool again.", "without codegraph it says what to do")
    standIn.slow[bench.made.at("work/till")] = 600
    expectEqual(problem { try ask("cart", in: "work/till") }, "work/till is being indexed for the first time. Ask again in a minute.", "a long first index says so")
    standIn.slow = [:]
    expectEqual(problem { try ask("cart", in: "home/notes") }, "home/notes has no code codegraph can read.", "so does a project with no code")
    expectEqual(problem { try ask("cart", in: "home/old") }, "home/old is left out of the index in Graphitree, so there's nothing to ask.", "and one that's left out")
    check(!FileManager.default.fileExists(atPath: bench.made.at("home/old/.graphitree")), "which isn't indexed")

    // codegraph refreshes the project, then can't answer.
    let mute = CodegraphProgram { arguments, folder, timeout in
        guard arguments.first == "explore" else { return try standIn.program.run(arguments, folder, timeout) }
        return CodegraphRun(status: arguments.last == "slow" ? 0 : 1, output: "", errors: "a warning\n✗ Something broke\n", timedOut: arguments.last == "slow", isStillRunning: false)
    }
    let muted = Answers(source: bench.made.source, cwd: bench.made.at("work/shop"), program: mute, cacheDirectory: bench.cache, locks: bench.locks)
    expectEqual(problem { try muted.ask("cart", .init()) }, "codegraph couldn't answer: Something broke", "when codegraph can't answer, it says why")
    expectEqual(problem { try muted.ask("slow", .init()) }, "codegraph took too long to answer, so it was stopped.", "or that it took too long")

    // An AI tool in a sandbox may write neither the project nor Graphitree's own folder.
    let noCache = base.appendingPathComponent("a-file")
    try Data().write(to: noCache)
    let boxed = Answers(source: bench.made.source, cwd: bench.made.at("work/shop"), program: standIn.program, cacheDirectory: noCache, locks: noCache)
    expectEqual(try? boxed.ask("cart", .init()).text, "made-up answer", "a project answers where Graphitree's own folder can't be written")
    check(problem { try boxed.ask("cart", .init(everywhere: true)) }?.hasSuffix("Ask inside a project, or name one.") == true, "a question across projects can't be answered there, and says what can")

    // MARK: Across projects

    standIn.forget()
    expectEqual(text("cart", in: "work"), """
        work/shop
          src/cart/cart.ts:8  class  Cart
          src/cart/cart.ts:1  file  cart.ts
          src/cart/cart.ts:12  method  add

        work/till
          src/drawer.ts:9  function  sumCart

        For the code itself, ask inside a project or name one.
        """, "across projects it lists items with file and line, by project")
    expectEqual(try ask("cart", in: "work").found, 4, "and counts them")
    check(!standIn.calls.contains { $0.arguments.first == "explore" }, "codegraph itself isn't asked")
    standIn.forget()
    _ = try ask("cart", in: "work")
    check(standIn.calls.isEmpty, "and a project refreshed in the last ten minutes isn't refreshed again")
    expectEqual(text("zebra", in: "work"), "Nothing in 2 projects has a name or a path like that.\n\nFor the code itself, ask inside a project or name one.", "when nothing is found it says so")
    expectEqual(try ask("zebra", in: "work").found, 0, "and counts none")

    var log = try CurationLog(url: bench.made.out.appendingPathComponent("curation.jsonl"))
    try log.append([CurationEntry(id: "r1", at: "", op: CurationEntry.Op.hideNode, node: "work/till|src/drawer.ts|function|sumCart")])
    standIn.code[bench.made.at("work/till")]?.files.append("src/new.ts")
    try bench.date("work/till", anOldDate)
    check(!text("cart", in: "work").contains("sumCart"), "a hidden item isn't listed")

    // What it didn't get to.
    for project in ["work/shop", "work/till"] { try bench.date(project, anOldDate) }
    standIn.slow[bench.made.at("work/till")] = 600
    standIn.fails[bench.made.at("work/shop")] = "disk is full"
    check(text("cart", in: "work").hasSuffix("""

        Not brought up to date in time, so these may be behind: work/till.
        Couldn't be refreshed, so these may be behind: work/shop.
        For the code itself, ask inside a project or name one.
        """), "it says what it couldn't bring up to date")
    try bench.made.repo("work/fresh")
    try bench.made.repo("work/broken")
    standIn.code[bench.made.at("work/fresh")] = AnswerBench.shop
    standIn.code[bench.made.at("work/broken")] = AnswerBench.shop
    standIn.slow[bench.made.at("work/fresh")] = 600
    standIn.fails[bench.made.at("work/broken")] = "disk is full"
    check(text("cart", in: "work").contains("\nNo index to read, so not searched: work/broken, work/fresh.\n"), "and what has no index at all")
    standIn.slow = [:]
    standIn.fails = [:]

    // An AI tool in a sandbox can update a project, and read the combined index without writing it.
    _ = try ask("cart", in: "work")
    standIn.code[bench.made.at("work/shop")]?.items.append(("function", "cartTotal", "src/pay/checkout.ts", 70))
    try bench.date("work/shop", anOldDate)
    func protect(_ isProtected: Bool) throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: bench.cache.path).map { bench.cache.appendingPathComponent($0).path }
        for file in files { try FileManager.default.setAttributes([.posixPermissions: isProtected ? 0o444 : 0o644], ofItemAtPath: file) }
        try FileManager.default.setAttributes([.posixPermissions: isProtected ? 0o555 : 0o755], ofItemAtPath: bench.cache.path)
    }
    try protect(true)
    let uncopied = [text("cart", in: "work"), text("cart", in: "work")]
    try protect(false)
    for answer in uncopied { check(answer.contains("\nNot brought up to date in time, so these may be behind: work/shop.\n") && !answer.contains("cartTotal"), "a project that was updated but couldn't be copied is named: \(answer)") }
    check(text("cart", in: "work").contains("cartTotal"), "and it's copied once it can be")
    check(problem { try ask("cart", in: "home/notes", .init(everywhere: true)) } == nil, "a graph with no code at all still answers")
    expectEqual(text("cart", in: "/", .init(budget: 10)).components(separatedBy: "\n").first, "work/broken", "from anywhere else, every project is asked")
    check(text("cart", in: "work", .init(budget: 10)).hasSuffix("[Cut to fit the budget.]\n\nFor the code itself, ask inside a project or name one."), "a budget cuts the list, not what's said about it")
}

func affectedChecks() throws {
    let base = try checkFolder("affected")
    defer { try? FileManager.default.removeItem(at: base) }
    let bench = try AnswerBench(base)
    let standIn = bench.standIn
    func answer(_ name: String, in cwd: String = "work/shop", _ options: AskOptions = .init()) throws -> Answers.Answer { try bench.answers(in: cwd).affected(name, options) }
    func affected(_ name: String, in cwd: String = "work/shop", _ options: AskOptions = .init()) -> String {
        do { return try answer(name, in: cwd, options).text } catch { return "refused: \(error.localizedDescription)" }
    }

    // MARK: Inside a project

    let usersOfAdd = """
        work/shop: method Cart::add, src/cart/cart.ts:12
          src/pay/checkout.ts:3  checkout.ts  imports
          src/pay/checkout.ts:40  submitOrder  calls
        2 places.
        """
    expectEqual(affected("add"), usersOfAdd, "each use comes with its file and line")
    expectEqual(try answer("add").found, 2, "and they're counted")
    expectEqual(affected("Cart.add"), usersOfAdd, "Cart.add finds it")
    expectEqual(affected("Cart::add"), usersOfAdd, "and so does Cart::add")
    expectEqual(standIn.calls.map(\.arguments).prefix(2), [["init", "--local-only", "--yes", "."], ["sync", "."]], "the project is refreshed each time")
    expectEqual(affected("src/cart/cart.ts"), """
        work/shop: file src/cart/cart.ts
          src/pay/checkout.ts:3  checkout.ts  imports
        1 place.
        """, "a file lists the files that import it")
    expectEqual(affected("add()"), usersOfAdd, "a name can be written as it's called")
    for path in ["./src/cart/cart.ts", bench.made.at("work/shop/src/cart/cart.ts"), "work/shop/src/cart/cart.ts"] { expectEqual(affected(path), affected("src/cart/cart.ts"), "and a file in any of the usual ways (\(path.hasPrefix("/") ? "in full" : path))") }
    expectEqual(affected("submitOrder"), "work/shop: function submitOrder, src/pay/checkout.ts:38\nNothing uses it.", "something nothing uses says so")
    expectEqual(affected("nope"), "Nothing called nope in work/shop.", "an unknown name says so")
    expectEqual(try answer("nope").found, 0, "and counts as nothing found")

    let shop = bench.made.at("work/shop")
    standIn.code[shop]?.items.append(("function", "add", "src/pay/checkout.ts", 60))
    standIn.code[shop]?.files.append("src/pay/more.ts")
    let sameName = affected("add").components(separatedBy: "\n\n")
    expectEqual(sameName.map { $0.components(separatedBy: "\n")[0] }, ["work/shop: method Cart::add, src/cart/cart.ts:12", "work/shop: function add, src/pay/checkout.ts:60"], "two things with one name are listed apart")
    expectEqual(affected("Cart.add"), usersOfAdd, "and the full name tells them apart")
    standIn.code[shop]?.items.append(("method", "Shelf::Row::fill", "src/pay/checkout.ts", 80))
    expectEqual(affected("Row.fill"), "work/shop: method Shelf::Row::fill, src/pay/checkout.ts:80\nNothing uses it.", "a class inside another can be written without it")
    expectEqual(affected("ow.fill"), "Nothing called ow.fill in work/shop.", "but not with half its name")
    expectEqual(affected("add", .init(budget: 15)).components(separatedBy: "\n").last, "[Cut to fit the budget.]", "a budget cuts this too")

    // MARK: Swift, and what's hidden

    try bench.made.repo("home/kite")
    let kite = bench.made.at("home/kite")
    standIn.code[kite] = MadeUpCode(
        files: ["Sources/Store.swift", "Sources/App.swift"],
        items: [("protocol", "Store", "Sources/Store.swift", 2), ("struct", "FileStore", "Sources/Store.swift", 8), ("method", "FileStore::save", "Sources/Store.swift", 9),
                ("function", "main", "Sources/App.swift", 3), ("function", "hiddenCaller", "Sources/App.swift", 20)],
        links: [("implements", "FileStore", "Store", 8), ("calls", "main", "FileStore::save", 5), ("calls", "hiddenCaller", "FileStore::save", 21)]
    )
    check(affected("Store", in: "home/kite").contains("  Sources/Store.swift:8  FileStore  implements\n"), "a type lists what conforms to it")
    let swiftNote = "In Swift, some calls can be missed. Search for the name before you change it."
    expectEqual(affected("FileStore.save", in: "home/kite"), """
        home/kite: method FileStore::save, Sources/Store.swift:9
          Sources/App.swift:5  main  calls
          Sources/App.swift:21  hiddenCaller  calls
        2 places.
        \(swiftNote)
        """, "Swift answers say what they can miss")
    check(!affected("add").contains("Swift"), "and others don't")

    var log = try CurationLog(url: bench.made.out.appendingPathComponent("curation.jsonl"))
    try log.append([CurationEntry(id: "r1", at: "", op: CurationEntry.Op.hideNode, node: "home/kite|Sources/App.swift|function|hiddenCaller")])
    standIn.code[kite]?.files.append("Sources/New.swift")
    let kiteLessHidden = """
        home/kite: method FileStore::save, Sources/Store.swift:9
          Sources/App.swift:5  main  calls
        1 place. 1 more is hidden by your cleanup.
        \(swiftNote)
        """
    expectEqual(affected("save", in: "home/kite"), kiteLessHidden, "a hidden caller is counted, not named")
    expectEqual(try answer("save", in: "home/kite").found, 1, "and not in the number found")
    standIn.code[kite]?.links.append(("calls", "hiddenCaller", "main", 22))
    standIn.code[kite]?.files.append("Sources/Newer.swift")
    check(affected("main", in: "home/kite").contains(":3\n1 place, hidden by your cleanup.\n"), "when every caller is hidden, that isn't the same as having none")
    let worktree = try bench.made.worktree(base.appendingPathComponent("kite-fix").path, of: "home/kite")
    standIn.code[worktree.path] = standIn.code[kite]
    expectEqual(affected("save", in: worktree.path), kiteLessHidden, "so it is in a worktree")
    expectEqual(affected("save", in: "home"), kiteLessHidden, "and across projects")

    // MARK: What's left out inside a project

    let real = bench.made.at("work/real"), realFix = base.appendingPathComponent("real-fix").path
    try bench.made.folder("work/real")
    for arguments in [["init", "-q"], ["-c", "user.name=Check", "-c", "user.email=check@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "Start"], ["worktree", "add", "-q", realFix, "-b", "fix"]] {
        let result = try ProcessRunner.run("/usr/bin/git", ["-C", real] + arguments)
        check(result.status == 0, "git \(arguments.last ?? "") \(result.errors)")
    }
    var leftOut = bench.made.leftOut
    leftOut.lines.append(.init(project: "work/real", pattern: "/src/pay/"))
    try leftOut.save(to: bench.made.out)
    let lessPay = "work/real: method Cart::add, src/cart/cart.ts:12\nNothing uses it."
    for place in [real, realFix] {
        standIn.code[place] = AnswerBench.shop
        expectEqual(affected("add", in: place), lessPay, "what's left out of a project uses nothing")
        expectEqual(try ProjectDatabase(folder: URL(fileURLWithPath: place)).files(), ["src/cart/cart.ts"], "because codegraph is told, in a worktree as well")
        try FileManager.default.removeItem(atPath: place + "/codegraph.json")
        try "{}".write(toFile: place + "/codegraph.json", atomically: true, encoding: .utf8)
        standIn.code[place]?.files.append("src/new.ts")
        expectEqual(affected("add", in: place), lessPay, "and also where the repo's own settings mean it can't be")
        expectEqual(affected("submitOrder", in: place), "Nothing called submitOrder in work/real.", "nor is it there to ask about")
        expectEqual(try ProjectDatabase(folder: URL(fileURLWithPath: place)).files().contains("src/pay/checkout.ts"), true, "though it's in the index then")
    }
    try bench.made.leftOut.save(to: bench.made.out)
    try FileManager.default.removeItem(atPath: real)

    // MARK: Across projects, and when the index isn't current

    standIn.code[bench.made.at("work/till")]?.items.append(("function", "add", "src/drawer.ts", 30))
    let across = affected("add", in: "work")
    expectEqual(across.components(separatedBy: "\n\n").map { $0.components(separatedBy: ":")[0] }, ["work/shop", "work/shop", "work/till"], "across projects, each that has one lists it")
    expectEqual(affected("nope", in: "work"), "Nothing called nope in 2 projects.", "or none does")
    expectEqual(affected("add", in: "home", .init(project: "till")), "work/till: function add, src/drawer.ts:30\nNothing uses it.", "one can be named")

    try bench.date("work/shop", anOldDate)
    standIn.fails[shop] = "disk is full"
    check(affected("add").hasPrefix("This is from the index of 14 Dec 2026, 09:20. It couldn't be brought up to date: codegraph said “Failed to sync: disk is full”.\n\nwork/shop: method Cart::add"), "an old index says how old it is here too")
    check(affected("add", in: "work").hasSuffix("\n\nCouldn't be refreshed, so these may be behind: work/shop."), "also across projects")
    check(affected("nope", in: "work").hasSuffix("2 projects.\n\nCouldn't be refreshed, so these may be behind: work/shop."), "above all when nothing was found")
    // The combined index still has it, but its own, which this reads, is gone.
    try FileManager.default.removeItem(atPath: shop + "/.graphitree")
    check(affected("add", in: "work").hasSuffix("\n\nNo index to read, so not searched: work/shop."), "and one with no index of its own to read isn't called behind")
    expectEqual(affected("add", in: "home/notes"), "refused: home/notes has no code codegraph can read.", "what can't be asked says why")
}

func answerToolChecks() throws {
    let base = try checkFolder("tools")
    defer { try? FileManager.default.removeItem(at: base) }
    let bench = try AnswerBench(base)
    var isInstalled = true
    func tools(_ cwd: String) -> GraphitreeTools {
        GraphitreeTools(source: bench.made.source, cwd: bench.made.at(cwd), program: { isInstalled ? bench.standIn.program : nil }, cacheDirectory: bench.cache, locks: bench.locks)
    }
    func result(_ name: String, _ arguments: [String: Any], in cwd: String = "work/shop") -> (text: String, isError: Bool) {
        let reply = MCPServer(tools: tools(cwd)).handle(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": name, "arguments": arguments]])
        let result = reply?["result"] as? [String: Any]
        return ((result?["content"] as? [[String: Any]])?.first?["text"] as? String ?? "", result?["isError"] as? Bool ?? true)
    }

    // MARK: The MCP tools

    expectEqual(MCPServer.toolList.compactMap { $0["name"] as? String }, ["find_pick", "get_stack", "how_owner_works", "get_workflow", "read_playbook", "ask_graph", "what_depends_on", "list_folders", "get_notes"], "the tools keep their names")
    func options(_ name: String) -> [String] {
        let tool = MCPServer.toolList.first { $0["name"] as? String == name }
        return ((tool?["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?.keys.sorted() ?? []
    }
    expectEqual(options("ask_graph"), ["budget", "everywhere", "folder", "graph", "project", "question"], "ask_graph gains a project, everywhere and a budget")
    expectEqual(options("what_depends_on"), ["everywhere", "graph", "name", "project"], "and what_depends_on the first two")

    expectEqual(result("ask_graph", ["question": "where is the cart"]).text, "made-up answer", "ask_graph inside a project asks that project")
    expectEqual(bench.standIn.calls.last?.arguments, ["explore", "--", "where is the cart"], "in the words it was given")
    check(result("ask_graph", ["question": "cart", "everywhere": true]).text.contains("work/till\n  src/drawer.ts:9  function  sumCart"), "everywhere looks across its graph")
    check(result("ask_graph", ["question": "cart", "everywhere": false]).text == "made-up answer", "unless it's false")
    expectEqual(result("ask_graph", ["question": "cart", "project": "till"], in: "/").text, "made-up answer", "a chat app can name a project")
    check(result("ask_graph", ["question": "cart", "graph": "Work"], in: "/").text.hasPrefix("work/shop\n"), "or a separate graph")
    check(result("ask_graph", ["question": "cart", "folder": "work"], in: "home/notes").text.hasPrefix("work/shop\n"), "or a folder")
    expectEqual(result("ask_graph", ["question": "cart", "budget": 1]).text, "made\n[Cut to fit the budget.]", "and how much to answer")
    for odd in [1e300, -1e300, 2.5] { check(!result("ask_graph", ["question": "cart", "budget": odd]).text.isEmpty, "an odd budget, \(odd), does no harm") }
    check(result("what_depends_on", ["name": "Cart.add"]).text.hasSuffix("\n2 places."), "what_depends_on inside a project is about that project")
    check(result("what_depends_on", ["name": "sumCart", "everywhere": true]).text.hasPrefix("work/till: function sumCart"), "and can look across its graph")
    check(result("what_depends_on", ["name": "sumCart", "project": "till"], in: "/").text.hasPrefix("work/till: function sumCart"), "or in a project you name")
    expectEqual(result("ask_graph", ["question": "cart", "project": "nope"]).isError, true, "what can't be asked is a tool error")
    expectEqual(result("ask_graph", [:]).text, "Ask a question.", "and so is asking nothing")

    let everything = ["find_pick", "get_stack", "how_owner_works", "get_workflow", "read_playbook", "list_folders"]
    let before = everything.map { result($0, ["job": "toasts"]).text }
    isInstalled = false
    expectEqual(everything.map { result($0, ["job": "toasts"]).text }, before, "picks, stack, habits, workflow, playbook and folders don't need codegraph")
    expectEqual(result("ask_graph", ["question": "cart"]).text, CodegraphSetup.notInstalled, "a question does")
    isInstalled = true
    expectEqual(result("ask_graph", ["question": "cart"]).isError, false, "and works as soon as it's there, with the server still running")

    expectEqual(tools("/").folders(), """
        - work/ (Work). Projects: shop, till.
        - home/ (Personal). Projects: notes.

        The owner keeps 2 separate graphs. A question asked inside a project is about that project, and "everywhere" stays in its graph:
        - Work: work/shop, work/till
        - Home: home/notes
        """, "list_folders names the projects, so one can be asked by name")
    try FolderFile.save(FolderMap(folders: [FolderLabel(path: "work", purpose: .work, note: "Client work for a shop", holdsProjects: true), FolderLabel(path: "home", purpose: .personal, holdsProjects: true, isIncluded: false)]), to: bench.made.out)
    try bench.made.repo("lab")
    try GraphPlans.save([], to: bench.made.out)
    expectEqual(tools("/").folders(), """
        - work/ (Work): Client work for a shop. Projects: shop, till.
        - home/ (Personal). Left out of the index.
        - lab/: not labelled yet.
        """, "and says what's left out, or has no label")

    expectEqual(try tools("work/shop/src").about(.init()), "A question here is about work/shop, and the answer comes with its code.", "`graphitree where` says what a question would be about")
    let worktree = try bench.made.worktree(base.appendingPathComponent("shop-fix").path, of: "work/shop")
    expectEqual(try tools(worktree.path).about(.init()), "A question here is about this worktree of work/shop, and the answer comes with its code.", "in a worktree too")
    expectEqual(try tools("work").about(.init()), "A question here looks across 2 projects, for names and places: work/shop, work/till.", "and across projects")
    expectEqual(try tools("work").about(.init(project: "lab")), "A question here is about lab, and the answer comes with its code.", "with options as well")

    // MARK: The log

    let log = base.appendingPathComponent("usage.jsonl")
    var logging = tools("work/shop")
    logging.usageLog = log
    _ = try logging.ask("cart", .init())
    _ = try logging.ask("zebra", .init(all: true))
    _ = try logging.affected("Cart.add", .init())
    _ = try? logging.ask("cart", .init(project: "nope"))
    expectEqual(UsageLog.load(since: .distantPast, from: log).map { "\($0.tool) \($0.query) \($0.found)" }.sorted(), ["affected Cart.add 2", "ask cart 1", "ask zebra 0"], "questions that were answered are logged, with how much was found")
    for empty in ["No relevant code found for \"cart\"", "Nothing called nope in work/shop.", "Nothing in 2 projects has a name or a path like that.\n\nFor the code itself, ask inside a project or name one."] {
        expectEqual(SessionReader.foundCount(in: empty), 0, "Insights reads an empty answer in an AI tool's session too: \(empty.prefix(20))")
        expectEqual(SessionReader.foundCount(in: "This is from the index of 14 Dec 2026, 09:20. It couldn't be brought up to date: codegraph took too long.\n\n" + empty), 0, "also after the line on how old it is")
    }
    expectEqual(SessionReader.foundCount(in: "Found 2 symbols across 1 file.\n\nreturn \"Nothing matched\" // 0 nodes found"), 1, "an answer whose code has such words isn't empty")

    // MARK: A server that runs for days

    // Every program it runs opens two pipes, which stay open until the pool they're in is emptied.
    let script = base.appendingPathComponent("codegraph")
    try "#!/bin/sh\necho made-up answer\n".write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let real = CodegraphProgram.at(script.path), standIn = bench.standIn.program
    let server = MCPServer(tools: GraphitreeTools(source: bench.made.source, cwd: bench.made.at("work/shop"), program: {
        CodegraphProgram { arguments, folder, timeout in try (arguments.first == "explore" ? real : standIn).run(arguments, folder, timeout) }
    }, cacheDirectory: bench.cache, locks: bench.locks))
    func openFiles() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0 }
    let line = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"ask_graph","arguments":{"question":"cart"}}}"#
    check(server.handle(line: line)?.contains("made-up answer") == true, "a server asks a real program")
    let opened = openFiles()
    for _ in 0..<50 { _ = server.handle(line: line) }
    check(openFiles() - opened < 10, "50 questions leave no files open: \(openFiles() - opened)")

    // It was started with the old folder, and the files have moved since.
    let moving = try OldFolder(base.appendingPathComponent("moving", isDirectory: true))
    func book(_ name: String, in folder: URL) throws { try PlaybookFile.save(Playbook(libraries: [PlaybookLibrary(name: name, task: "Toasts")]), to: folder) }
    try book("Before", in: moving.old)
    let longRunning = MCPServer(tools: GraphitreeTools(source: GraphSource(outDirectory: moving.old), cwd: moving.root.path, program: { nil }, cacheDirectory: bench.cache, locks: bench.locks))
    check(longRunning.call("find_pick", ["job": "toasts"]).0.contains("Before"), "a server reads the old folder until the files have moved")
    try DataFolder.create(in: moving.root)
    try book("After", in: moving.new)
    check(longRunning.call("find_pick", ["job": "toasts"]).0.contains("After"), "and the new one as soon as they have, without being started again")
    try FolderFile.save(FolderMap(folders: [FolderLabel(path: "home", purpose: .personal, note: "New label", holdsProjects: true)]), to: moving.new)
    check(longRunning.call("list_folders", [:]).0.contains("New label"), "with the labels as they are now")

    // MARK: What AI tools are told

    var inputs = AgentGuide.Inputs(root: "/r", projects: [], otherProjects: 3, visibleItems: 1200, traps: [], generatedAt: anOldDate, command: "graphitree")
    let guide = AgentGuide.text(inputs)
    check(!guide.lowercased().contains("graphify") && !guide.contains("saves") && !guide.contains("token"), "the guide names no graphify, and claims no saving")
    check(guide.contains("`graphitree ask \"<the task>\"`") && guide.contains("`graphitree affected \"<name>\"`") && guide.contains("\"everywhere\""), "it says how to ask here, and across projects")
    check(guide.contains("`ask_graph`") && guide.contains("`what_depends_on`") && guide.contains("\"project\""), "by command or by MCP tool")
    check(!guide.contains("graphitree notes") && !guide.contains("get_notes"), "with no notes kept, there's nothing about them")
    var withNotes = inputs
    withNotes.hasNotes = true
    let noted = AgentGuide.text(withNotes)
    check(noted.contains("`graphitree notes`") && noted.contains("`graphitree notes save --name <name> --about <line> --kind <kind> --by <your name>`") && noted.contains("`get_notes`"), "with some, it says how to read and save them")
    check(guide.contains("`--all`") && !guide.contains("--in"), "with one graph, across is every project")
    inputs.graphs = [GuideGraph(name: "Work", projects: ["work/shop", "work/till"]), GuideGraph(name: "Home", projects: ["home/notes"])]
    check(AgentGuide.text(inputs).contains("`--in <graph>`") && !AgentGuide.text(inputs).contains("--all"), "with separate ones, it's one graph")
    check(AgentGuide.text(inputs).contains("- **Work**: `work/shop`, `work/till`"), "and the guide lists them")
    inputs.command = nil
    check(!AgentGuide.text(inputs).contains("graphitree ask") && AgentGuide.text(inputs).contains("`ask_graph`"), "without the command, only the MCP tools are offered")
    inputs.command = "\"/Applications/Graphitree.app/Contents/MacOS/graphitree-cli\""
    check(AgentGuide.text(inputs).contains("`\"/Applications/Graphitree.app/Contents/MacOS/graphitree-cli\" ask \"<the task>\"`"), "or the one inside the app, by its path")

    let block = AgentSetup.block(guidePath: "/g", root: "/r")
    check(!block.contains("saves most") && !block.contains("token") && block.contains("read `/g`"), "the block in AI tools' settings claims no saving either")
    let pointer = RepoPointer.block(playbook: Playbook(), folder: nil, hasCommand: true, graph: "Work")
    check(pointer.contains("`graphitree ask \"<task>\"` finds the code involved in a task") && pointer.contains("a graph of its own, Work"), "nor does the pointer in a repo")
}
