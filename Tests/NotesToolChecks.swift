import Foundation

// Checks for what the command line and the MCP tools answer about notes: which ones a session may see
// from where it runs, which fit its words, and what a tool can save. Called from main.swift.

/// A made-up home with notes kept in Graphitree for some projects, in two separate graphs.
final class KeptNotes {
    let made: MadeUpNotes
    var trashed: [String: String] = [:]

    init() throws {
        made = try MadeUpNotes()
        for project in ["work/shop", "work/till", "jobs/acme", "home/blog", "home/garden", "lab"] { try made.project(project) }
        try label([("work", .work), ("jobs", .client), ("home", .personal)])
        try graphs([("w", ["work", "jobs"]), ("h", ["home"])])
        try keep("work/shop", [("crash-after-deploy", "The app crashes after a deploy until it's opened again", "The service worker is stale."), ("rounding", "Round the total once", "Never each line. A deploy doesn't change it.")])
        try keep("work/till", [("till-deploy", "Deploy the till at night", "The till's own words.")])
        try keep("jobs/acme", [("acme-deploy", "Deploy with the client's key", "The client's own words.")])
        try keep("home/blog", [("blog-deploy", "Deploy the blog by hand", "The blog's own words.")])
        try keep("home/garden", [("garden-deploy", "Deploy the garden on Sundays", "The garden's own words.")])
        try keep("lab", [("lab-deploy", "Deploy the lab", "The lab's own words.")])
        try keep("", [("general-deploy", "Deploy from the laptop", "The general words.")])
    }

    func label(_ folders: [(String, FolderPurpose)]) throws {
        try FolderFile.save(FolderMap(folders: folders.map { FolderLabel(path: $0.0, purpose: $0.1, holdsProjects: true) }), to: made.data)
    }

    func graphs(_ graphs: [(String, [String])]) throws {
        try GraphPlans.save(graphs.enumerated().map { GraphPlan(id: $1.0, name: $1.0, areaIDs: $1.1, isHome: $0 == 0) }, to: made.data)
    }

    func folder(_ project: String) -> URL { NotesPlaces.folder(NotesPlaces.load(from: made.data).folder(of: project)!, in: made.data) }

    func keep(_ project: String, _ notes: [(name: String, about: String, text: String)]) throws {
        var places = NotesPlaces.load(from: made.data)
        places.places[places.newFolder(for: project, root: "/nowhere")] = .init(project: project)
        try places.save(to: made.data)
        var index = NotesIndex(text: "")
        for note in notes {
            let file = folder(project).appendingPathComponent(note.name + ".md")
            try made.write("---\nname: \(note.name)\ndescription: \(note.about)\nmetadata:\n  type: project\n---\n\n\(note.text)\n", to: file)
            index.add(Note.read(file))
        }
        try made.write(index.text, to: folder(project).appendingPathComponent(NotesIndex.fileName))
    }

    var mover: NotesMover {
        NotesMover(data: made.data, root: made.root, home: made.home, copies: made.copies, locks: made.base.appendingPathComponent("locks"),
                   trash: { self.trashed[$0.lastPathComponent] = self.made.text($0); try FileManager.default.removeItem(at: $0) }, now: { .now })
    }

    func tools(_ cwd: String) -> GraphitreeTools {
        let mover = mover
        return GraphitreeTools(source: GraphSource(outDirectory: made.data), cwd: cwd.hasPrefix("/") ? cwd : made.root + "/" + cwd, program: { nil }, locks: mover.locks, mover: { _ in mover })
    }

    func notes(_ words: String? = nil, in cwd: String, all: Bool = false) throws -> String { try tools(cwd).notes(words, all: all) }
}

func notesReadChecks() throws {
    let kept = try KeptNotes(), made = kept.made

    // MARK: A project's own

    let list = try kept.notes(in: "work/shop")
    check(list.contains("work/shop") && list.contains(AgentGuide.abbreviate(kept.folder("work/shop").path)), "read: it says whose notes these are and where")
    check(list.contains("- [crash-after-deploy](crash-after-deploy.md) — The app crashes") && list.contains("- [rounding](rounding.md)"), "read: and lists each")
    check(!list.contains("service worker"), "read: a list isn't the notes themselves")
    try made.write("---\nname: unlisted\ndescription: Has no line\n---\nText", to: kept.folder("work/shop").appendingPathComponent("unlisted.md"))
    try check(kept.notes(in: "work/shop").contains("[unlisted](unlisted.md) — Has no line"), "read: one the index lost is listed too")
    try made.write("x", to: URL(fileURLWithPath: made.root + "/work/shop/src/a.txt"))
    try made.git(made.root + "/work/shop", "add", "-A")
    try made.git(made.root + "/work/shop", "commit", "-q", "-m", "first")
    let worktree = made.base.appendingPathComponent("shop-sale").path
    try made.git(made.root + "/work/shop", "worktree", "add", "-q", worktree)
    for cwd in ["work/shop/src", worktree, worktree + "/src"] { try check(kept.notes(in: cwd).contains("crash-after-deploy"), "read: the same from \((cwd as NSString).lastPathComponent)") }

    let found = try kept.notes("deploy crash", in: "work/shop")
    check(found.contains("The service worker is stale."), "read: words bring the note that fits, in full")
    check(found.range(of: "service worker")!.lowerBound < (found.range(of: "Never each line.")?.lowerBound ?? found.endIndex), "read: the best one first")
    try check(kept.notes("crashes", in: "work/shop").contains("service worker") && kept.notes("DEPLOYS", in: "work/shop").contains("service worker"), "read: in the singular or plural, in any case")
    check(!found.contains("till") && !found.contains("other projects"), "read: and nothing of another project")
    let none = try kept.notes("zebra", in: "work/shop")
    check(none.contains("zebra") && !none.contains("service worker"), "read: with no match it says so")
    try check(kept.notes("the and", in: "work/shop").contains("[rounding]"), "read: with only words any question has, it's the list")

    // MARK: Other projects

    func others(_ cwd: String, _ words: String? = "deploy") throws -> [String] {
        let text = try kept.notes(words, in: cwd, all: true)
        return ["work/shop", "work/till", "jobs/acme", "home/blog", "home/garden", "lab"].filter { project in !cwd.hasPrefix(project) && text.contains(project) }
            + (text.contains("general-deploy") ? ["general"] : [])
    }
    let across = try kept.notes("deploy", in: "work/shop", all: true)
    check(across.contains("till-deploy") && across.contains("Deploy the till at night"), "read: everywhere names another project's note and what it's about")
    check(!across.contains("The till's own words"), "read: but not what's in it")
    expectEqual(try others("work/shop"), ["work/till"], "read: in a work folder, that folder's")
    expectEqual(try others("work/shop", nil), ["work/till"], "read: also without words")
    expectEqual(try others("jobs/acme"), [], "read: a client's folder has none of the work folder's, though they share a graph")
    expectEqual(try others("home/blog"), ["home/garden"], "read: at home, only what's in that graph")
    expectEqual(try others("lab"), [], "read: a folder nobody labelled sees no other, and no other sees it")
    try check(kept.notes("deploy", in: "lab", all: true).contains("The lab's own words"), "read: its own it does")
    try kept.graphs([("one", ["work", "jobs", "home"])])
    expectEqual(try others("home/blog"), ["home/garden"], "read: with one graph for everything, work stays in the work folder")
    expectEqual(try others("work/shop"), ["work/till", "home/blog", "home/garden"], "read: and what isn't work or a client's can be seen from there")
    expectEqual(try others("lab"), [], "read: a folder nobody labelled still sees none")
    var map = FolderFile.load(from: made.data)!
    map.placement["home/garden"] = .area("work")
    try FolderFile.save(map, to: made.data)
    expectEqual(try others("home/blog"), [], "read: a project you put with work is work")
    map.placement["home/garden"] = .leftOut(reason: "Old", from: "home")
    try FolderFile.save(map, to: made.data)
    expectEqual(try others("home/blog"), [], "read: one that's left out is seen from nowhere else")
    try check(kept.notes(in: "home/garden").contains("garden-deploy"), "read: and still has its own")

    // MARK: General ones, and none

    for cwd in [made.home, made.root] {
        try check(kept.notes("deploy", in: cwd).contains("The general words.") && others(cwd).isEmpty == false, "read: general notes are for the home and the projects folder")
        expectEqual(try others(cwd), ["general"], "read: and nothing else is seen from there")
    }
    for cwd in ["work", "graphitree-data", "/usr"] {
        let text = try kept.notes("deploy", in: cwd, all: true)
        check(text.contains("isn't one") && !text.contains("deploy-") && !text.contains("words."), "read: from \(cwd), which is no project, there's nothing")
    }
    try made.project("home/new")
    let still = try kept.notes(in: "home/new")
    check(still.contains("aren't kept in Graphitree") && still.contains("Notes page"), "read: where they're still with Claude it says who can move them")

    // MARK: The MCP tool, and ask

    let server = MCPServer(tools: kept.tools("work/till"))
    check(server.call("get_notes", [:]).0.contains("till-deploy"), "read: the MCP tool lists them")
    check(server.call("get_notes", ["words": "deploy"]).0.contains("The till's own words."), "read: finds them")
    check(server.call("get_notes", ["words": "deploy", "everywhere": true]).0.contains("crash-after-deploy"), "read: and looks across")
    for file in [GraphPlans.fileName, FolderFile.fileName] {
        let url = made.data.appendingPathComponent(file), was = try Data(contentsOf: url)
        try "{".write(to: url, atomically: true, encoding: .utf8)
        check(server.call("get_notes", ["everywhere": true]).1, "read: with \(file) damaged, nobody can say whose they are")
        try was.write(to: url)
    }
    try "{".write(to: NotesPlaces.url(made.data), atomically: true, encoding: .utf8)
    check(server.call("get_notes", [:]).1, "read: a record that can't be read is an error, not no notes")
    try notesInAnswersChecks()
    try notesVisibleRandomChecks()
}

/// `ask` names the notes that fit, under the code.
private func notesInAnswersChecks() throws {
    let base = try checkFolder("notes-ask")
    defer { try? FileManager.default.removeItem(at: base) }
    let bench = try AnswerBench(base), data = bench.made.out
    try DataFolder.mark(data)
    func tools(_ cwd: String) -> GraphitreeTools {
        GraphitreeTools(source: bench.made.source, cwd: bench.made.at(cwd), program: { bench.standIn.program }, cacheDirectory: bench.cache, locks: bench.locks)
    }
    let without = try tools("work/shop").ask("where is the cart", .init())
    expectEqual(without, "made-up answer", "ask: with no notes, an answer is what it was")
    var places = NotesPlaces()
    for (project, name) in [("work/shop", "stale-cart"), ("work/till", "till-cart"), ("home/notes", "home-cart")] {
        let folder = places.newFolder(for: project, root: "/nowhere")
        places.places[folder] = .init(project: project)
        let url = NotesPlaces.folder(folder, in: data)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (file, about) in [(name, "The cart keeps old prices"), (name + "-2", "Another thing to know about it, which takes more words to say"), ("rounding", "Round once")] {
            try "---\nname: \(file)\ndescription: \(about)\n---\nThe whole text.".write(to: url.appendingPathComponent(file + ".md"), atomically: true, encoding: .utf8)
        }
    }
    try places.save(to: data)
    expectEqual(try tools("work/shop").ask("where is the cart", .init()), "made-up answer\n\nNotes that may help, which `graphitree notes <words>` shows in full:\n- stale-cart: The cart keeps old prices\n- stale-cart-2: Another thing to know about it, which takes more words to say", "ask: the notes that fit are named under the code")
    expectEqual(try tools("work/shop").ask("zebra crossing", .init()), "made-up answer", "ask: and none when none do")
    let many = try tools("work/shop").ask("cart", .init(everywhere: true))
    check(many.contains("- stale-cart: ") && many.contains("- till-cart (work/till): ") && !many.contains("home-cart"), "ask: across projects, each says whose it is")
    try check(!tools("home/notes").ask("cart", .init(project: "work/shop")).contains("stale-cart"), "ask: naming a project of another graph brings its code, not its notes")
    try check(!tools("home/notes").ask("cart", .init(all: true)).contains("stale-cart"), "ask: nor does asking everywhere")
    let budgeted = try tools("work/shop").ask("where is the cart", .init(budget: 1))
    check(budgeted.hasPrefix("made\n[Cut to fit the budget.]") && budgeted.contains("stale-cart"), "ask: they aren't cut with the code")
    try "{".write(to: NotesPlaces.url(data), atomically: true, encoding: .utf8)
    expectEqual(try tools("work/shop").ask("where is the cart", .init()), "made-up answer", "ask: notes that can't be read never stop an answer")
}

/// Who sees whose notes, for made-up arrangements, against the rule said simply: the same graph, both
/// known, and a work or client folder's notes only inside that folder.
private func notesVisibleRandomChecks() throws {
    let made = try MadeUpNotes(), mains = ["work", "jobs", "home", "side"]
    let projects = mains.flatMap { ["\($0)/a", "\($0)/b"] }
    for project in projects { try made.project(project) }
    var seen = 0, hidden = 0, faults: [String] = []
    for number in 0..<500 {
        var dice = Dice(state: UInt64(number) &+ 41)
        let said = MadeUpSay(mains: mains, projects: projects, &dice), plans = said.plans, purpose = said.purpose, graph = said.graph
        let (put, left, isOff) = (said.put, Set(said.left.keys), said.isOff)
        var record = NotesPlaces()
        for project in projects + [""] where dice.chance(75) { record.places[record.newFolder(for: project, root: "/nowhere")] = .init(project: project) }
        try said.save(to: made.data)
        try record.save(to: made.data)

        let reading = try NotesReading(source: GraphSource(outDirectory: made.data), home: made.home)
        func main(_ project: String) -> String { ProjectPlaces.mainFolder(of: project) }
        func isKnown(_ project: String) -> Bool {
            let place = put[project] ?? main(project)
            return !left.contains(project) && !isOff.contains(main(project)) && purpose[place] != nil && (plans.count < 2 || graph[place] != nil)
        }
        func maySee(_ other: String, from here: String) -> Bool {
            let (from, to) = (put[other] ?? main(other), put[here] ?? main(here))
            guard isKnown(here), isKnown(other), plans.count < 2 || graph[from] == graph[to] else { return false }
            if purpose[from]!.isShared, from != to { return false }
            // A folder nobody labelled can be anyone's.
            return !(purpose[main(other)]?.isShared ?? true) || main(other) == main(here)
        }
        for here in projects {
            // In a folder nobody labelled there are no projects to tell apart.
            let isLabelled = purpose[main(here)] != nil, own = isLabelled ? record.folder(of: here).map { [$0] } ?? [] : []
            let expected = Set(own + projects.filter { isLabelled && $0 != here && maySee($0, from: here) }.compactMap(record.folder(of:)))
            let all = reading.visible(at: made.root + "/" + here, all: true)
            seen += expected.count - own.count
            hidden += record.places.count - expected.count
            if Set(all) != expected || all.count != expected.count { faults.append("\(number) \(here): \(all.sorted()), not \(expected.sorted())") }
            if reading.visible(at: made.root + "/" + here, all: false) != own { faults.append("\(number) \(here) alone") }
        }
        let general = record.folder(of: "").map { [$0] } ?? []
        for here in [made.home, made.root] where reading.visible(at: here, all: true) != general { faults.append("\(number) general") }
    }
    check(faults.isEmpty, "read: 500 made-up arrangements, each project sees what the rule says: \(faults.prefix(3))")
    check(seen > 500 && hidden > 5000, "read: and they had both, \(seen) seen and \(hidden) hidden")
}

func notesSaveChecks() throws {
    let kept = try KeptNotes(), made = kept.made, shop = kept.folder("work/shop")
    func save(_ name: String, about: String = "Refunds need a code", kind: String = "project", by: String? = "Codex", text: String = "Over 50, a manager types it.", replacing: Bool = false, in cwd: String = "work/shop") -> String {
        do { return try kept.tools(cwd).saveNote(name: name, about: about, kind: kind, by: by, text: text, replacing: replacing) } catch { return "refused: \(error.localizedDescription)" }
    }
    func index() -> String { made.text(shop.appendingPathComponent(NotesIndex.fileName)) ?? "" }
    let before = index()

    let answer = save("refund-code", about: "Refunds: \"over 50\" need a code", text: "\nOver 50, a manager types it.\n---\nAsk first.\n")
    check(!answer.hasPrefix("refused") && answer.contains("work/shop"), "save: it says where the note went: \(answer)")
    let file = shop.appendingPathComponent("refund-code.md"), note = Note.read(file)
    expectEqual(made.text(file), "---\nname: refund-code\ndescription: \"Refunds: \\\"over 50\\\" need a code\"\nmetadata:\n  type: project\n  savedBy: \"Codex\"\n---\n\nOver 50, a manager types it.\n---\nAsk first.\n", "save: it's written the way Claude writes one, with who saved it")
    check(note.about == "Refunds: \"over 50\" need a code" && note.kind == "project" && note.savedBy == "Codex" && note.text.hasSuffix("Ask first."), "save: and reads back the same")
    expectEqual(index(), before + "- [refund-code](refund-code.md) — Refunds: \"over 50\" need a code\n", "save: the index has its line, after the ones it had")
    try check(kept.notes("refund", in: "work/shop").contains("saved by Codex"), "save: and it's found")
    check(save("by-nobody", by: nil).hasPrefix("Saved") && Note.read(shop.appendingPathComponent("by-nobody.md")).savedBy == "another tool", "save: a tool that doesn't say who it is isn't taken for Claude")

    // A name that's used.
    let used = save("Rounding", text: "Another text.")
    check(used.hasPrefix("refused") && used.contains("Never each line.") && used.contains("--replace"), "save: a name that's used is refused, with the note that has it")
    check(made.text(shop.appendingPathComponent("rounding.md"))?.contains("Never each line.") == true, "save: which stays as it is")
    check(save("rounding", about: "Round at the end", text: "Once.", replacing: true).hasPrefix("Saved"), "save: it can be replaced on purpose")
    check(kept.trashed["rounding.md"]?.contains("Never each line.") == true && Note.read(shop.appendingPathComponent("rounding.md")).text == "Once.", "save: the old one goes to the Trash")
    expectEqual(NotesIndex(text: index()).lines[1], "- [rounding](rounding.md) — Round at the end", "save: its line is changed where it was")
    expectEqual(ClaudeNotes.files(in: shop).filter { !$0.hasSuffix(".md") }, [], "save: and nothing half-written is left")

    // What can't be saved.
    let count = Note.all(in: shop).count
    for name in ["../x", "MEMORY", "memory.md", "a/b", "", ".hidden", "a b\nc", String(repeating: "x", count: 100)] { check(save(name).hasPrefix("refused"), "save: \(name.prefix(12).debugDescription) isn't a name") }
    check(save("no-line", about: " ").hasPrefix("refused") && save("no-text", text: " \n").hasPrefix("refused") && save("no-kind", kind: "idea").contains("project, feedback, reference or user"), "save: it needs a line, a kind and a text")
    check(save("long", about: String(repeating: "word ", count: 80)).hasPrefix("refused") && save("long", text: String(repeating: "word ", count: 5000)).hasPrefix("refused"), "save: both of a sensible length")
    let key = "sk-" + "ant-api03-" + String(repeating: "aB3", count: 14)
    for refused in [save("key", text: "Use \(key) to deploy."), save("key", about: "The key is \(key)")] {
        check(refused.contains("looks like a key or password") && !refused.contains(key), "save: something that looks like a key is refused, and isn't said back")
    }
    expectEqual(Note.all(in: shop).count, count, "save: none of those left anything")

    // Where.
    try made.project("home/new")
    try made.keep(["old.md": "With Claude."], for: made.root + "/home/new")
    check(save("x", in: "home/new").contains("aren't kept in Graphitree") && NotesPlaces.load(from: made.data).folder(of: "home/new") == nil, "save: while a project's notes are with Claude, nothing is saved beside them")
    check(save("x", in: "work").hasPrefix("refused") && save("x", in: "/usr").hasPrefix("refused"), "save: nor where there's no project")
    check(save("in-general", in: made.root).hasPrefix("Saved") && Note.all(in: kept.folder("")).contains { $0.name == "in-general" }, "save: from the projects folder it's a general note")
    let worktree = made.base.appendingPathComponent("shop-fix").path
    try made.git(made.root + "/work/shop", "commit", "-q", "--allow-empty", "-m", "first")
    try made.git(made.root + "/work/shop", "worktree", "add", "-q", worktree)
    check(save("from-worktree", in: worktree).hasPrefix("Saved") && Note.all(in: shop).contains { $0.name == "from-worktree" }, "save: from a worktree it goes with its repo's")

    // Many at once, and a line that was lost.
    try made.write(before, to: shop.appendingPathComponent(NotesIndex.fileName))
    let tools = kept.tools("work/shop"), lock = NSLock()
    var problems: [String] = []
    DispatchQueue.concurrentPerform(iterations: 20) { number in
        do { _ = try tools.saveNote(name: "note-\(number)", about: "Number \(number)", kind: "reference", by: "Gemini", text: "Text \(number).", replacing: false) } catch { lock.withLock { problems.append(error.localizedDescription) } }
    }
    expectEqual(problems, [], "save: twenty at once all save")
    let listed = NotesIndex(text: index()).notes, all = Note.all(in: shop).map(\.file.lastPathComponent)
    expectEqual(all.filter { $0.hasPrefix("note-") }.count, 20, "save: twenty notes")
    expectEqual(listed.sorted(), all.sorted(), "save: each with one line, also the ones that had lost theirs")

    check(!MCPServer.toolList.contains { ($0["name"] as? String)?.contains("save") == true } && MCPServer(tools: tools).call("save_note", ["name": "x"]).1, "save: over MCP there's no way to save")
}

/// What an owner might have said about their folders, made up from a seed: the truth that the rules
/// about notes are held against, and the same as Graphitree saves it.
struct MadeUpSay {
    /// By main folder, or area made in Arrange.
    var purpose: [String: FolderPurpose] = [:], graph: [String: Int] = [:]
    var isOff = Set<String>()
    /// The projects put somewhere else, and the ones left out with where they were.
    var put: [String: String] = [:], left: [String: String] = [:]
    var map = FolderMap(), plans: [GraphPlan]

    init(mains: [String], projects: [String], _ dice: inout Dice) {
        plans = (0..<(1 + Int(dice.next() % 3))).map { GraphPlan(id: "g\($0)", name: "G\($0)", areaIDs: [], isHome: $0 == 0) }
        let purposes: [FolderPurpose] = [.work, .client, .personal]
        for main in mains where main == "home" || dice.chance(80) {
            purpose[main] = dice.pick(purposes)
            if dice.chance(12) { isOff.insert(main) }
            map.folders.append(FolderLabel(path: main, purpose: purpose[main]!, holdsProjects: true, isIncluded: !isOff.contains(main)))
        }
        if dice.chance(30) {
            purpose["area-1"] = dice.pick(purposes)
            map.arrangedAreas = [ArrangedArea(id: "area-1", name: "Area", purpose: purpose["area-1"]!)]
        }
        for folder in purpose.keys.sorted() where dice.chance(85) {
            graph[folder] = Int(dice.next() % UInt64(plans.count))
            plans[graph[folder]!].areaIDs.append(folder)
        }
        for project in projects where dice.chance(20) {
            let target = dice.pick(purpose.keys.sorted())
            if dice.chance(25) { left[project] = target } else { put[project] = target }
            map.placement[project] = left[project] == nil ? .area(target) : .leftOut(reason: "Old", from: target)
        }
        // A graph with nothing in it isn't kept.
        plans.removeAll { $0.areaIDs.isEmpty }
    }

    func save(to data: URL) throws {
        try FolderFile.save(map, to: data)
        try GraphPlans.save(plans, to: data)
    }
}
