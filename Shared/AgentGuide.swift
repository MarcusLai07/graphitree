import Foundation
import GRDB

/// What the guide says about one project: its size, what it is, and where to start reading.
struct GuideProject: Equatable, Sendable {
    struct EntryFile: Equatable, Sendable {
        let path: String
        let symbols: [String]
    }

    let name: String
    let nodes: Int
    var purpose: String?
    let entryFiles: [EntryFile]
}

/// What the guide says about one labelled main folder.
struct GuideFolder: Equatable, Sendable {
    let path: String
    let purpose: FolderPurpose
    let note: String
    let holdsProjects: Bool
    let isIncluded: Bool
}

/// One of the owner's separate graphs, for the guide.
struct GuideGraph: Equatable, Sendable {
    let name: String
    let projects: [String]
}

/// `AGENT_GUIDE.md`: one file that tells any model how to ask about the owner's code.
enum AgentGuide {
    static let fileName = "AGENT_GUIDE.md"
    static let projectLimit = 32
    static let filesPerProject = 3
    static let symbolsPerFile = 3

    struct Inputs: Sendable {
        let root: String
        let projects: [GuideProject]
        let otherProjects: Int
        /// How many functions, classes and files there are, less what's hidden.
        let visibleItems: Int
        /// Generated folders, and other things not to be misled by.
        let traps: [String]
        let generatedAt: Date
        /// `PLAYBOOK.md`, when the person has written one.
        var playbookPath: String?
        /// The playbook's picks, from `PlaybookFile.guideSummary`.
        var playbookSummary: [String] = []
        /// The person's labels for the main folders, when they've saved some.
        var folders: [GuideFolder] = []
        /// The owner's separate graphs, when there's more than one.
        var graphs: [GuideGraph] = []
        /// Whether the owner keeps notes on their projects in Graphitree.
        var hasNotes = false
        /// How to run Graphitree's command from a shell, or nil when it can't be.
        var command: String?
    }

    static func text(_ inputs: Inputs) -> String {
        let date = DateFormatter()
        date.dateFormat = "yyyy-MM-dd"
        let root = abbreviate(inputs.root)
        var lines: [String] = []
        lines.append("<!-- Written by Graphitree on \(date.string(from: inputs.generatedAt)). Graphitree rewrites this file, so edits here won't last. -->")
        lines.append("# Code knowledge base")
        lines.append("")
        lines.append("Graphitree keeps an index of the code under `\(root)`: \(inputs.projects.count + inputs.otherProjects) projects, with \(inputs.visibleItems.formatted()) functions, classes and files. Use it to find the code that matters before you read any. A question in a project brings its index up to date first, and an answer from an older one says so. Across projects, one that was refreshed in the last 10 minutes isn't refreshed again.")
        lines.append("")
        lines.append("## Before you read or change code")
        lines.append("")
        if let command = inputs.command {
            lines.append("1. Ask about the task in your own words, from inside the project:")
            lines.append("   `\(command) ask \"<the task>\"`")
            lines.append("   The answer has the source of the code involved, with file and line, as it is on disk now.")
            lines.append("2. Read or search further only where it doesn't answer the task.")
            lines.append("3. Before changing a function, class or file, see what uses it:")
            lines.append("   `\(command) affected \"<name>\"`")
            lines.append("   A method can be written with its class, such as `Cart.add`.")
            lines.append("")
            let across = inputs.graphs.isEmpty ? "`--all` looks across every project" : "`--in <graph>` looks across the projects in one of the separate graphs below"
            lines.append("From elsewhere, name the project with `--project <name>`. To find something you don't know the project of, \(across), and `--folder <name>` across one main folder. Those answers are names with file and line, not code.")
            lines.append("")
            lines.append("In a git worktree, ask from inside it: it has an index of its own.")
            lines.append("")
        }
        lines.append("\(inputs.command == nil ? "Use" : "Without a shell, use") Graphitree's MCP tools if they're connected: `ask_graph` with the task and `what_depends_on` with a name. Add `\"project\"` when you aren't working inside the project, or `\"everywhere\": true` to look across projects. `find_pick`, `get_stack` and `how_owner_works` answer from the owner's playbook.")
        lines.append("")
        if inputs.hasNotes {
            lines.append("## Notes on each project")
            lines.append("")
            lines.append("What the owner and their AI tools have learned that the code doesn't show. Claude Code loads the list for a project by itself. Any other tool should read it when it starts there.")
            lines.append("")
            if let command = inputs.command {
                lines.append("- `\(command) notes` lists them, and `\(command) notes <words>` shows the ones that fit in full. With `--all` it also names those of projects that go with this one.")
                lines.append("- `\(command) notes save --name <name> --about <line> --kind <kind> --by <your name>` saves one, with its text on standard input. The kind is project, feedback (the owner corrected you), reference or user. Save what a later session needs and can't see in the code, and never a key or password.")
            }
            lines.append("- The MCP tool `get_notes` reads them. It can't save.")
            lines.append("")
        }
        if let playbook = inputs.playbookPath {
            lines.append("## Before you build something new")
            lines.append("")
            if inputs.playbookSummary.isEmpty {
                lines.append("Read `\(abbreviate(playbook))` before you add a dependency, write a component or start a project. It lists the libraries to use instead of writing your own, the default stack, and how the owner likes to work.")
            } else {
                lines.append("Use the owner's picks instead of writing your own or adding another library. Before you add a dependency, write a component or start a project, read `\(abbreviate(playbook))` for when to use each one, how to install it, and how the owner likes to work.")
                if let command = inputs.command {
                    lines.append("")
                    lines.append("To find the pick for one job, run `\(command) pick <job>`, such as `\(command) pick toasts` or `\(command) pick date picker`. It understands everyday words.")
                }
                lines.append("")
                lines.append(contentsOf: inputs.playbookSummary)
            }
            lines.append("")
        }
        if !inputs.folders.isEmpty {
            lines.append("## Folders")
            lines.append("")
            lines.append("What each main folder under `\(root)` is for, in the owner's words.")
            lines.append("")
            for folder in inputs.folders {
                var line = "- `\(folder.path)/` (\(folder.purpose.title))"
                var parts: [String] = []
                let note = folder.note.trimmingCharacters(in: .whitespacesAndNewlines)
                if !note.isEmpty { parts.append(note.hasSuffix(".") ? note : note + ".") }
                if let extra = folder.purpose.guideNote { parts.append(extra) }
                if folder.holdsProjects && folder.isIncluded { parts.append("Each subfolder is a project.") }
                if !folder.isIncluded { parts.append("Left out of the index.") }
                if !parts.isEmpty { line += ": " + parts.joined(separator: " ") }
                lines.append(line)
            }
            lines.append("")
        }
        if !inputs.graphs.isEmpty {
            lines.append("## Separate graphs")
            lines.append("")
            lines.append("The owner keeps \(inputs.graphs.count) graphs apart. Working in a project? Look only across its own graph, as `\"everywhere\"` does, and don't carry code or ideas from one into another.")
            lines.append("")
            for graph in inputs.graphs {
                let shown = graph.projects.prefix(8).map { "`\($0)`" }.joined(separator: ", ")
                lines.append("- **\(graph.name)**: \(shown)\(graph.projects.count > 8 ? " and \(graph.projects.count - 8) more" : "")")
            }
            lines.append("")
        }
        lines.append("## Projects")
        lines.append("")
        lines.append("Start with the files listed for the project you're working in. They're ranked by how much of the project's own code connects to them.")
        lines.append("")
        for project in inputs.projects {
            var heading = "- **\(project.name)** (\(project.nodes.formatted()) items)"
            if let purpose = project.purpose { heading += ": \(purpose)" }
            lines.append(heading)
            for file in project.entryFiles {
                let relative = file.path.hasPrefix(project.name + "/") ? String(file.path.dropFirst(project.name.count + 1)) : file.path
                let symbols = file.symbols.isEmpty ? "" : ": " + file.symbols.map { "`\($0)`" }.joined(separator: ", ")
                lines.append("  - `\(relative)`\(symbols)")
            }
        }
        if inputs.otherProjects > 0 {
            lines.append("- \(inputs.otherProjects) smaller \(inputs.otherProjects == 1 ? "project isn't" : "projects aren't") listed. You can ask about them all the same.")
        }
        if !inputs.traps.isEmpty {
            lines.append("")
            lines.append("## Known traps")
            lines.append("")
            for trap in inputs.traps { lines.append("- \(trap)") }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// The first real sentence of a README: no headings, badges, HTML or code.
    static func purpose(fromReadme text: String, limit: Int = 120) -> String? {
        var inCode = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true).prefix(80) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode || line.isEmpty { continue }
            if line.hasPrefix("#") || line.hasPrefix("!") || line.hasPrefix("[!") || line.hasPrefix("[![")
                || line.hasPrefix("<") || line.hasPrefix("|") || line.hasPrefix("-") || line.hasPrefix("*") || line.hasPrefix("---") {
                continue
            }
            if line.hasPrefix(">") { line = line.drop { $0 == ">" || $0 == " " }.description }
            line = plainText(line)
            if isAside(line) { continue }
            guard line.split(separator: " ").count >= 4 else { continue }
            if line.count <= limit { return line }
            let cut = line.prefix(limit)
            let end = cut.lastIndex(of: " ") ?? cut.endIndex
            return String(cut[..<end]) + "…"
        }
        return nil
    }

    /// A "Note:" or "Branch note:" line is housekeeping, not what the project is.
    private static func isAside(_ line: String) -> Bool {
        guard let colon = line.firstIndex(of: ":") else { return false }
        let lead = line[..<colon].lowercased()
        guard lead.split(separator: " ").count <= 3 else { return false }
        return ["note", "warning", "important", "status", "branch", "todo", "tip", "caution", "deprecated", "update"].contains { lead.contains($0) }
    }

    /// Markdown links become their text, and emphasis and code marks are dropped.
    private static func plainText(_ line: String) -> String {
        var text = line.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        for mark in ["**", "__", "`"] { text = text.replacingOccurrences(of: mark, with: "") }
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func abbreviate(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

extension GraphIndex {
    /// Projects by size, each with the files most of its own code connects to.
    /// Generated code and names shared by many repos are left out.
    func guideProjects(limit: Int = AgentGuide.projectLimit) throws -> (projects: [GuideProject], others: Int) {
        try queue.read { db in
            let sizes = try Row.fetchAll(db, sql: """
                SELECT project, COUNT(*) FROM nodes WHERE hidden = 0 GROUP BY project ORDER BY 2 DESC, 1
                """)
            // A name defined in many repos, such as `main()`, says nothing about any one of them.
            let common = Set(try String.fetchAll(db, sql: """
                SELECT label_key FROM nodes WHERE hidden = 0 GROUP BY label_key HAVING COUNT(DISTINCT project) >= 4
                """))
            var projects: [GuideProject] = []
            for row in sizes.prefix(limit) {
                let project: String = row[0]
                let candidates = try Row.fetchAll(db, sql: """
                    SELECT id, source_file, label, label_key, degree FROM nodes
                    WHERE project = ? AND hidden = 0 AND noise_kind IS NULL ORDER BY degree DESC LIMIT 600
                    """, arguments: [project])
                var scoreByFile: [String: Int] = [:]
                var symbolsByFile: [String: [String]] = [:]
                for candidate in candidates {
                    let path: String = candidate[1]
                    let label: String = candidate[2]
                    let key: String = candidate[3]
                    let degree: Int = candidate[4]
                    guard !common.contains(key) else { continue }
                    scoreByFile[path, default: 0] += degree
                    // A file's own item has the file's name.
                    let isFileNode = path.hasSuffix(label) || label.hasSuffix((path as NSString).lastPathComponent)
                    let bare = label.replacingOccurrences(of: "()", with: "")
                    if !isFileNode, bare.count > 2, (symbolsByFile[path]?.count ?? 0) < AgentGuide.symbolsPerFile {
                        symbolsByFile[path, default: []].append(label)
                    }
                }
                let files = scoreByFile
                    .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                    .prefix(AgentGuide.filesPerProject)
                    .map { GuideProject.EntryFile(path: $0.key, symbols: symbolsByFile[$0.key] ?? []) }
                projects.append(GuideProject(name: project, nodes: row[1], purpose: nil, entryFiles: files))
            }
            return (projects, max(0, sizes.count - projects.count))
        }
    }
}
