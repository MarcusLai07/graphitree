import Foundation

// `Scripts/test.sh --made-up <folder>` makes a home folder with made-up repos in it, mapped and
// indexed without codegraph. `Scripts/shot.sh` draws every picture from one, so that none shows
// real projects.

enum MadeUpFolder {
    /// A part of a project: its folder, and what its types and functions are named after.
    private typealias Part = (folder: String, types: [String], actions: [String])

    private static let projects: [(path: String, language: String, parts: [Part])] = [
        ("work/shop", "ts", [
            ("cart", ["Cart", "CartLine", "Discount", "Basket"], ["add", "remove", "total", "clear"]),
            ("pay", ["Checkout", "Refund", "Receipt"], ["submit", "confirm", "cancel"]),
            ("products", ["Product", "Category", "Search", "Price"], ["list", "filter", "sort", "open"]),
            ("accounts", ["Customer", "Address", "SignIn"], ["load", "save", "check"]),
        ]),
        ("work/till", "swift", [
            ("Drawer", ["CashDrawer", "Float", "Count"], ["open", "close", "record"]),
            ("Sale", ["Sale", "SaleLine", "Barcode", "Receipt"], ["scan", "add", "finish"]),
            ("Print", ["Printer", "Label"], ["connect", "print"]),
        ]),
        ("work/stock", "ts", [
            ("levels", ["StockLevel", "Reorder", "Shelf"], ["take", "put", "recount"]),
            ("suppliers", ["Supplier", "Order", "Delivery"], ["send", "receive", "chase"]),
        ]),
        ("work/prices", "ts", [("rules", ["PriceRule", "Season"], ["apply", "expire"])]),
        ("home/notes", "swift", [
            ("Editor", ["Note", "Draft", "Outline"], ["edit", "save", "undo"]),
            ("Sync", ["Folder", "Change"], ["read", "write", "merge"]),
        ]),
        ("home/garden", "ts", [
            ("beds", ["Bed", "Plant", "Season"], ["plant", "water", "harvest"]),
            ("weather", ["Forecast", "Frost"], ["fetch", "warn"]),
        ]),
        ("home/letters", "", []),
    ]

    private static func code(_ language: String, _ parts: [Part]) -> MadeUpCode {
        var code = MadeUpCode(files: [], items: [], links: [])
        var previous: (file: String, type: String)?
        for part in parts {
            for type in part.types {
                let file = "src/\(part.folder)/\(language == "swift" ? type : type.lowercased()).\(language)"
                code.files.append(file)
                code.items.append(("class", type, file, 3))
                for (index, action) in part.actions.enumerated() {
                    code.items.append(("method", "\(type)::\(action)", file, 5 + index * 4))
                    if index > 0 { code.links.append(("calls", "\(type)::\(action)", "\(type)::\(part.actions[0])", 6 + index * 4)) }
                }
                code.items.append(("function", "make\(type)", file, 5 + part.actions.count * 4))
                code.links.append(("calls", "make\(type)", type, 6 + part.actions.count * 4))
                if let previous {
                    code.links.append(("imports", file, previous.file, 1))
                    code.links.append(("calls", "\(type)::\(part.actions[0])", "make\(previous.type)", 6))
                }
                previous = (file, type)
            }
        }
        guard language == "ts" else { return code }
        // The same small helper in every web project, and what a tool wrote.
        code.files += ["src/shared/format.ts", "src/generated/api.ts"]
        code.generated = ["src/generated/api.ts"]
        for (index, name) in ["formatPrice", "formatDate"].enumerated() { code.items.append(("function", name, "src/shared/format.ts", 1 + index * 4)) }
        for index in 1...12 { code.items.append(("interface", "ApiType\(index)", "src/generated/api.ts", index * 3)) }
        if let previous {
            code.links.append(("calls", "make\(previous.type)", "formatPrice", 8))
            code.links.append(("imports", previous.file, "src/generated/api.ts", 2))
        }
        return code
    }

    /// Makes it, and gives Graphitree's folder in it.
    @discardableResult
    static func make(at folder: URL, now: Date = .now) throws -> URL {
        let files = FileManager.default
        guard (try? files.contentsOfDirectory(atPath: folder.path))?.isEmpty ?? true else {
            throw PlaybookError(message: "\(folder.path) isn't empty. Pick a folder that isn't there yet.")
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let home = URL(fileURLWithPath: truePath(folder), isDirectory: true)
        let root = home.appendingPathComponent("Code", isDirectory: true)
        let support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        func write(_ text: String, _ path: String, runs: Bool = false) throws {
            let url = home.appendingPathComponent(path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
            if runs { try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        }

        // MARK: The repos

        let standIn = StandIn()
        for (path, language, parts) in projects {
            let code = code(language, parts), project = root.appendingPathComponent(path, isDirectory: true)
            for file in code.files {
                var lines = [String](repeating: "", count: 60)
                for item in code.items where item.file == file { lines[item.line - 1] = "// \(item.kind) \(item.name.replacingOccurrences(of: "::", with: "."))" }
                try write(lines.joined(separator: "\n"), "Code/\(path)/\(file)")
            }
            try write("# \((path as NSString).lastPathComponent.capitalized)\n\nMade up for pictures.\n", "Code/\(path)/README.md")
            if language == "ts" { try write("{ \"dependencies\": { \"react\": \"19.0.0\", \"zod\": \"4.0.0\" } }\n", "Code/\(path)/package.json") }
            _ = try madeUpGit(project, "init", "-q")
            standIn.code[project.path] = code
        }
        try write("# Old\n", "Code/home/old/README.md")
        _ = try madeUpGit(root.appendingPathComponent("home/old"), "init", "-q")

        // MARK: Graphitree's folder

        let data = try DataFolder.create(in: root)
        try FolderFile.save(FolderMap(folders: [
            FolderLabel(path: "work", purpose: .work, note: "The shop's own apps", holdsProjects: true),
            FolderLabel(path: "home", purpose: .personal, holdsProjects: true),
        ]), to: data)
        try GraphPlans.save([
            GraphPlan(id: "work", name: "Work", areaIDs: ["work"], backup: BackupPlan(destination: .local, when: .daily)),
            GraphPlan(id: "home", name: "Home", areaIDs: ["home"], isHome: true),
        ], to: data)
        try LeftOut(lines: [.init(project: "home/old", pattern: ""), .init(project: LeftOut.everyProject, pattern: "**/*.snap"), .init(project: "work/shop", pattern: "src/legacy/**")]).save(to: data)
        var log = try CurationLog(url: data.appendingPathComponent("curation.jsonl"))
        try log.append(log.entries(for: [.hidePath(glob: "work/stock/src/generated/**", note: "Generated"), .hideNode(id: "shop_gone_oldthing", label: "oldThing()")]))
        var playbook = Playbook()
        for (name, job, why) in [("Sonner", "Toasts", "Small, and the default in shadcn/ui."), ("Zod", "Validation", "One schema for the form and the server."), ("GRDB", "SQLite in Swift", "Plain SQL with typed rows.")] {
            var library = PlaybookLibrary(name: name)
            library.task = job
            library.purpose = why
            library.verified = true
            playbook.libraries.append(library)
        }
        playbook.habits["always"] = "Explain changes in plain language."
        func skill(_ name: String, _ about: String, _ text: String, isDraft: Bool = false) -> PlaybookSkill { PlaybookSkill(name: name, description: about, body: text, drafted: isDraft) }
        playbook.skills = [
            skill("house-rules", "How to work in any repo. Load it at the start of every task.", "# House rules\n\nAsk before you open a window.\n\nSay what ran and what didn't."),
            skill("write-spec", "Writes the design before building. Use when a request leaves something open.", "# Write the spec\n\nAsk what it's for.\n\nWrite down what's decided, and why."),
            skill("plan-slices", "Cuts approved work into slices, each with its own check.", "# Plan in slices\n\nOne slice, one check."),
            skill("test-first", "Builds a slice from a failing test. Use when a plan is approved.", "# Test first\n\nWatch it fail before you write the code."),
            skill("review-pass", "Reviews a change before it merges.", "# Review\n\nRead the callers too."),
            skill("release-notes", "Writes release notes for the people who use the app.", "# Release notes\n\nSay what changed for them.", isDraft: true),
        ]
        var workflow = Workflow.standard
        for (station, names) in [("shape", ["write-spec"]), ("plan", ["plan-slices", "write-spec"]), ("build", ["test-first"]), ("review", ["review-pass", "test-first"])] {
            if let at = workflow.index(of: station) { workflow.stations[at].skills = names }
        }
        workflow.always = ["house-rules"]
        playbook.workflow = workflow
        try PlaybookFile.save(playbook, to: data, now: now)

        // MARK: The index

        let cache = support.appendingPathComponent("\(AppSupport.folderName)/Indexes", isDirectory: true)
        let locks = support.appendingPathComponent("\(AppSupport.folderName)/Locks", isDirectory: true)
        let round = RefreshRound(source: GraphSource(outDirectory: data), program: standIn.program, cacheDirectory: cache, locks: locks)
        try round.run()
        // One project's last refresh failed, so what's shown of it is older.
        let failing = root.appendingPathComponent("work/prices")
        try files.setAttributes([.modificationDate: now.addingTimeInterval(-3 * 86_400)], ofItemAtPath: failing.path + "/.graphitree/refreshed")
        standIn.fails[truePath(failing)] = "out of disk space"
        try round.run("work/prices")

        // MARK: The rest of the home folder

        // Nothing runs this: pictures only need codegraph to be there.
        let program = CodegraphSetup.programPath(support: support)
        try write("#!/bin/sh\nexit 1\n", String(program.dropFirst(home.path.count + 1)), runs: true)
        try write("#!/bin/sh\necho '{\"loggedIn\": true, \"authMethod\": \"claude.ai\", \"subscriptionType\": \"pro\"}'\n", ".local/bin/claude", runs: true)
        try write("[user]\n\tname = Sam Example\n\temail = sam@example.com\n", ".gitconfig")
        // What Claude Code has learned: one project's notes are kept in Graphitree, the rest are with Claude.
        let notes: [(ran: String, file: String, about: String, kind: String)] = [
            ("work/shop", "round-once", "Round the total once, never each line.", "project"),
            ("work/shop", "stale-cart", "The cart keeps yesterday's prices until it's opened again.", "project"),
            ("work/shop", "ask-before-prices", "Ask before changing a price rule.", "feedback"),
            ("work/till", "printer-wakes-slowly", "The printer needs two seconds after it wakes.", "project"),
            ("home/garden", "frost-source", "Frost warnings come from the weather office's feed.", "reference"),
            ("", "plain-words", "Explain changes in plain words.", "user"),
            ("old/letters", "stamps", "Letters go out on Tuesdays.", "project"),
        ]
        let sessions = ClaudeNotes.projectsFolder(home: home.path)
        for (ran, list) in Dictionary(grouping: notes, by: \.ran) {
            let folder = sessions.appendingPathComponent(ClaudeNotes.folderName(for: truePath(root) + (ran.isEmpty ? "" : "/" + ran)) + "/memory", isDirectory: true)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            var index = NotesIndex(text: "")
            for note in list {
                let file = folder.appendingPathComponent(note.file + ".md")
                try "---\nname: \(note.file)\ndescription: \(note.about)\nmetadata:\n  type: \(note.kind)\n---\n\n\(note.about)\n".write(to: file, atomically: true, encoding: .utf8)
                index.add(Note.read(file))
            }
            try index.text.write(to: folder.appendingPathComponent(NotesIndex.fileName), atomically: true, encoding: .utf8)
        }
        let mover = NotesMover(data: data, root: root.path, home: home.path, copies: support.appendingPathComponent("Graphitree/Settings Copies"),
                               locks: support.appendingPathComponent("Graphitree/Locks"), trash: { try files.removeItem(at: $0) }, now: { now })
        _ = try mover.move(ClaudeNotes.folders(root: root.path, home: home.path, map: nil).filter { $0.place == .project("work/shop") }, to: "work/shop")

        // What shot.sh's tool looks for before it draws anything.
        try write("Scripts/test.sh --made-up made this home folder, for pictures. Delete it whenever you like.\nindex \(GraphIndex.schemaVersion)\n", marker)
        return data
    }

    /// Also in Shots/main.swift, which has no test code in it.
    static let marker = "made-up-home.txt"
}

func madeUpFolderChecks() throws {
    let home = try checkFolder("made-up-home")
    defer { try? FileManager.default.removeItem(at: home) }
    let data = try MadeUpFolder.make(at: home)
    let support = home.appendingPathComponent("Library/Application Support")
    let index = try GraphIndex.openCombined(source: GraphSource(outDirectory: data), cacheDirectory: support.appendingPathComponent("Graphitree/Indexes"))
    let projects = try index.projectStatuses()
    expectEqual(projects.map(\.project), ["home/garden", "home/letters", "home/notes", "work/prices", "work/shop", "work/stock", "work/till"], "the made-up home for pictures has its projects indexed, less the one left out")
    expectEqual(projects.filter { $0.state != .ready }.map { "\($0.project) \($0.state.rawValue)" }, ["home/letters no code", "work/prices failed"], "with one of each state")
    check(CodegraphSetup.installed(support: support) != nil, "and codegraph looks installed")
    var refused = false
    do { try MadeUpFolder.make(at: home) } catch { refused = true }
    check(refused, "a folder with something in it is never written over")
}
