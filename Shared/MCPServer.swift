import Foundation

// What Graphitree answers for AI tools, through the `graphitree` command line or its MCP server: the
// owner's picks by job, the stack, how they work, and questions about their code.

struct GraphitreeTools {
    var source: GraphSource
    /// Where the tool was started. Inside a project, questions are about that project.
    let cwd: String
    /// Looked up for each question, because an MCP server can be running while it's installed.
    var program: () -> CodegraphProgram? = { CodegraphSetup.installed() }
    var cacheDirectory = AppSupport.indexes
    var locks = AppSupport.locks
    /// `cli` or `mcp`, for the usage log.
    var via = "cli"
    /// Where questions are logged, or nil to log nothing. Insights read it.
    var usageLog: URL?
    /// Whether someone is there to answer. Claude Code says 0 for `claude -p` and scripts, where a
    /// question would end the run with its task undone. Its docs don't name this, so if it ever goes
    /// away, as in other tools, every session counts as attended.
    var isAttended = ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ATTENDED"] != "0"
    /// What changes the notes kept in a folder of Graphitree's.
    var mover: (URL) -> NotesMover = { .live($0) }

    var playbook: Playbook { PlaybookFile.load(from: source.outDirectory) }

    func log(_ tool: String, _ query: String, found: Int) {
        guard let usageLog else { return }
        UsageLog.record(UsageEvent(date: .now, via: via, tool: tool, query: query, found: found, cwd: cwd), to: usageLog)
    }

    func pick(_ job: String) -> String {
        let book = playbook
        log("pick", job, found: PlaybookPicks.find(job, in: book).count)
        return PlaybookPicks.answer(job, in: book)
    }

    /// The labelled main folder this runs in, for folder-specific stack answers.
    var folder: String? {
        let root = URL(fileURLWithPath: source.rootPath).standardizedFileURL.path + "/"
        let here = URL(fileURLWithPath: cwd).standardizedFileURL.path + "/"
        guard here.hasPrefix(root), here != root else { return nil }
        return here.dropFirst(root.count).split(separator: "/").first.map(String.init)
    }

    func stack(folder chosen: String? = nil) -> String {
        log("stack", chosen ?? "", found: 1)
        return PlaybookPicks.stackText(playbook, folder: chosen ?? folder)
    }

    func habits() -> String {
        log("how", "", found: 1)
        return PlaybookPicks.habitsText(playbook)
    }

    /// The owner's workflow. Inside a repo it's served to, it also says which of the repo's own
    /// skills to use where, and lists only Graphitree's skills that are linked in.
    func workflow() -> String {
        let book = playbook
        let workflow = book.workflow ?? .standard
        let served = WorkflowServing.load(from: source.outDirectory).repo(containing: cwd)
        log("workflow", "", found: workflow.stations.count)
        guard let served else { return WorkflowServing.text(workflow, playbook: book) }
        let linked = Set(served.repo.links.map { ($0 as NSString).lastPathComponent })
        // A repo can have its own skill with the lead's name, which Graphitree then doesn't link.
        let own = workflow.team.leadSkill == nil ? [] : Set(WorkflowServing.ownSkills(in: served.path, store: WorkflowServing.storeURL(source.outDirectory)).map(\.name))
        return WorkflowServing.text(workflow, playbook: book, covers: served.repo.covers, linked: linked, own: own, team: served.repo.team,
                                    needsSetup: isAttended && !WorkflowSetup.isSetUp(served.repo, repo: served.path, from: cwd))
    }

    /// The prompt for setting up the served repo this runs in, together with the owner.
    func workflowSetup() -> String {
        let workflow = playbook.workflow ?? .standard
        guard let served = WorkflowServing.load(from: source.outDirectory).repo(containing: cwd) else { return WorkflowSetup.notServed + "\n" }
        log("workflow", "setup", found: 1)
        let facts = WorkflowSetup.facts(of: served.path, store: WorkflowServing.storeURL(source.outDirectory),
                                        copies: WorkflowSetup.starterCopies(of: served.repo.project, outDirectory: source.outDirectory))
        // Whose it is isn't asked of git here, so a repo it isn't known for is treated as shared.
        let isShared = served.repo.purpose?.isShared ?? true
        return WorkflowSetup.prompt(WorkflowSetup.brief(for: served.path, record: served.repo, workflow: workflow, isShared: isShared, facts: facts, outDirectory: source.outDirectory)) + "\n"
    }

    func playbookText() -> String {
        let url = source.outDirectory.appendingPathComponent(PlaybookFile.markdownName)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? "The owner hasn't written a playbook yet."
    }

    func folders() -> String {
        let places = ProjectPlaces(source: source, leftOut: (try? LeftOut.now(for: source)) ?? LeftOut(lines: []))
        var unlabelled = places.projects()
        guard let map = FolderFile.load(from: source.outDirectory), !map.folders.isEmpty else {
            return "The folders under \(AgentGuide.abbreviate(source.rootPath)) aren't labelled yet. Projects: \(unlabelled.joined(separator: ", "))."
        }
        var text = map.folders.filter { source.existingPath(for: $0.path) != nil }.map { label in
            let inside = unlabelled.filter { $0.hasPrefix(label.path + "/") }
            unlabelled.removeAll { $0 == label.path || inside.contains($0) }
            var line = "- \(label.path)/ (\(label.purpose.title))"
            if !label.note.isEmpty { line += ": \(label.note)" }
            if !line.hasSuffix(".") { line += "." }
            if !label.isIncluded { line += " Left out of the index." }
            if !inside.isEmpty { line += " Projects: \(inside.map { $0.dropFirst(label.path.count + 1) }.joined(separator: ", "))." }
            return line
        }.joined(separator: "\n")
        for project in unlabelled { text += "\n- \(project)/: not labelled yet." }
        let graphs = places.graphs
        if !graphs.isEmpty {
            text += "\n\nThe owner keeps \(graphs.count) separate graphs. A question asked inside a project is about that project, and \"everywhere\" stays in its graph:"
            for graph in graphs { text += "\n- \(graph.name): \(graph.projects.joined(separator: ", "))" }
        }
        return text
    }

    private var answers: Answers { Answers(source: source, cwd: cwd, program: program(), cacheDirectory: cacheDirectory, locks: locks) }

    func ask(_ question: String, _ options: AskOptions) throws -> String {
        let answer = try answers.ask(question, options)
        log("ask", question, found: answer.found)
        return answer.text + notesThatMayHelp(question, options)
    }

    func affected(_ name: String, _ options: AskOptions) throws -> String {
        let answer = try answers.affected(name, options)
        log("affected", name, found: answer.found)
        return answer.text
    }

    /// What a question asked here would be about.
    func about(_ options: AskOptions) throws -> String {
        switch try ProjectPlaces(source: source, leftOut: LeftOut.now(for: source)).scope(from: cwd, options) {
        case .one(let project, _, let isWorktree):
            return "A question here is about \(isWorktree ? "this worktree of " : "")\(project), and the answer comes with its code."
        case .many(let projects):
            return "A question here looks across \(projects.count) project\(projects.count == 1 ? "" : "s"), for names and places: \(projects.joined(separator: ", "))."
        }
    }
}

// MARK: - MCP

/// A Model Context Protocol server over stdio: one JSON-RPC message per line in, one per line out.
final class MCPServer {
    static let supportedVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]
    static let version = "0.1.0"
    static let instructions = "Graphitree knows the owner's code knowledge base and playbook. Before adding a dependency or writing a component, call find_pick with the job, such as toasts, forms or a date picker, and use what it returns. Before reading code, call ask_graph: inside a project it answers with the code involved, and \"everywhere\" looks across projects. Before changing something, call what_depends_on."

    let tools: GraphitreeTools

    init(tools: GraphitreeTools) { self.tools = tools }

    static let toolList: [[String: Any]] = [
        tool("find_pick", "Which library the owner uses for a job, such as toasts, forms, a drawer or a command menu. Call it before adding a dependency or writing a component. Matches everyday words, so \"notifications\" finds the toast library.",
             ["job": ("string", "The job, in plain words, such as \"toast notifications\" or \"date picker\".")], required: ["job"]),
        tool("get_stack", "The owner's default stack for new work: platforms, languages, framework, UI components, styling, back end, data, sign-in, hosting, testing and AI. Some folders have their own answers.",
             ["folder": ("string", "Optional: the main folder the work is in, such as \"work\", for its own answers.")], required: []),
        tool("how_owner_works", "How the owner likes to work: what they build, who uses it, what to always and never do, design taste, and how they work with AI.", [:], required: []),
        tool("get_workflow", "The owner's workflow: the stations work moves through from an idea to production, what each is for, when work may leave it, its steps, and the skill to use there, plus whether work runs as one session or as a team, ways work gets on, paths back and which stations a task of each size goes through. In a repo that follows it, call it once before starting anything bigger than a question or a quick fix, and before any plan or review.",
             ["setup": ("boolean", "Optional: true for how to set this repo up for the workflow together with the owner, once they've said yes to that.")], required: []),
        tool("read_playbook", "The owner's whole playbook as markdown: rules for AI tools, every library with when to use it, the stack and working notes.", [:], required: []),
        tool("ask_graph", "Find the code involved in a question. Inside one project the answer comes with the source, file and line, as it is on disk now. Across projects it lists names and places.",
             ["question": ("string", "The task or question in your own words."),
              "project": ("string", "Optional: a project by name, such as \"shop\", when you aren't working inside it. list_folders names them."),
              "everywhere": ("boolean", "Optional: true to look across projects, in the same separate graph as the one you're in."),
              "folder": ("string", "Optional: a main folder, such as \"work\", to look across the projects in it."),
              "graph": ("string", "Optional: one of the owner's separate graphs by name, to look across its projects. list_folders names them."),
              "budget": ("integer", "Optional: about how many tokens to answer in.")], required: ["question"]),
        tool("what_depends_on", "Where a function, class or file is used, with file and line. Call it before you change one.",
             ["name": ("string", "The function, class or file. A method can be written with its class, such as \"Cart.add\"."),
              "project": ("string", "Optional: a project by name, when you aren't working inside it."),
              "everywhere": ("boolean", "Optional: true to look in every project in the same separate graph. Each is its own answer: nothing is followed from one to another."),
              "graph": ("string", "Optional: one of the owner's separate graphs by name.")], required: ["name"]),
        tool("list_folders", "What each main folder is for, in the owner's words, the projects in it, and what's left out.", [:], required: []),
        tool("get_notes", "What the owner and their AI tools have learned about the project you're in: why something is the way it is, what went wrong before, and how the owner wants things done here. Without words it lists the notes. With words it gives the best three in full.",
             ["words": ("string", "Optional: what the task is about, such as \"deploy crash\"."),
              "everywhere": ("boolean", "Optional: true to also name notes on other projects that go with this one.")], required: []),
    ]

    private static func tool(_ name: String, _ description: String, _ properties: [String: (String, String)], required: [String]) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": [
                "type": "object",
                "properties": properties.mapValues { ["type": $0.0, "description": $0.1] },
                "required": required,
            ] as [String: Any],
        ]
    }

    /// Answers one line. Notifications get no answer.
    ///
    /// Each has a pool of its own. Every program that's run leaves its pipes open until the pool is
    /// emptied, and a server's own never is.
    func handle(line: String) -> String? {
        autoreleasepool { answer(line) }
    }

    private func answer(_ line: String) -> String? {
        guard let data = line.data(using: .utf8), let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return Self.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        return handle(message).map(Self.encode)
    }

    func handle(_ message: [String: Any]) -> [String: Any]? {
        guard let method = message["method"] as? String else { return nil }
        guard let id = message["id"] else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        func reply(_ result: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "result": result] }
        func failure(_ code: Int, _ text: String) -> [String: Any] { ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": text]] }

        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            return reply([
                "protocolVersion": Self.supportedVersions.contains(asked) ? asked : Self.supportedVersions[0],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "graphitree", "version": Self.version],
                "instructions": Self.instructions,
            ])
        case "ping":
            return reply([:])
        case "tools/list":
            return reply(["tools": Self.toolList])
        case "tools/call":
            guard let name = params["name"] as? String else { return failure(-32602, "Missing tool name") }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let (text, isError) = call(name, arguments)
            return reply(["content": [["type": "text", "text": text]], "isError": isError])
        default:
            return failure(-32601, "Method not found: \(method)")
        }
    }

    func call(_ name: String, _ arguments: [String: Any]) -> (String, Bool) {
        func text(_ key: String) -> String? {
            let value = (arguments[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        /// What a question is about. Any number will do as a budget, so it's kept to one that counts.
        func options() -> AskOptions {
            let budget = (arguments["budget"] as? NSNumber).map { Int(min(max($0.doubleValue, 0), 1_000_000)) }
            return AskOptions(project: text("project"), folder: text("folder"), graph: text("graph"), everywhere: arguments["everywhere"] as? Bool == true, budget: budget)
        }
        // Looked up for each call, because a server runs for days.
        var tools = tools
        tools.source = tools.source.current
        do {
            switch name {
            case "find_pick":
                guard let job = text("job") else { return ("Say which job, such as \"toasts\".", true) }
                return (tools.pick(job), false)
            case "get_stack": return (tools.stack(folder: text("folder")), false)
            case "how_owner_works": return (tools.habits(), false)
            case "read_playbook": return (tools.playbookText(), false)
            case "get_workflow": return (arguments["setup"] as? Bool == true ? tools.workflowSetup() : tools.workflow(), false)
            case "list_folders": return (tools.folders(), false)
            case "get_notes": return (try tools.notes(text("words"), all: arguments["everywhere"] as? Bool == true), false)
            case "ask_graph":
                guard let question = text("question") else { return ("Ask a question.", true) }
                return (try tools.ask(question, options()), false)
            case "what_depends_on":
                guard let target = text("name") else { return ("Name a function, class or file.", true) }
                return (try tools.affected(target, options()), false)
            default:
                return ("Graphitree has no tool called \(name).", true)
            }
        } catch {
            return (error.localizedDescription, true)
        }
    }

    static func encode(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Serves until stdin closes.
    func run() {
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let response = handle(line: line) {
                FileHandle.standardOutput.write(Data((response + "\n").utf8))
            }
        }
    }
}
