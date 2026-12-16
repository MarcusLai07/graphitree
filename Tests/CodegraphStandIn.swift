import Foundation
import GRDB

// A stand-in for the codegraph program, and the databases it writes. It copies what codegraph 1.6.7
// did when it was tried on made-up repos, the awkward parts included. `Scripts/test.sh --codegraph`
// runs the real one, because a stand-in can't notice that a new version behaves differently.

/// A made-up project: its files, what's in them by full name, and the links between those. A file
/// is named by its path, so it can be a link's end too.
struct MadeUpCode {
    var files: [String]
    var items: [(kind: String, name: String, file: String, line: Int)]
    var links: [(kind: String, from: String, to: String, line: Int)]
    /// Files codegraph would mark as made by a tool.
    var generated: Set<String> = []
}

/// Writes the part of codegraph's database Graphitree reads, with codegraph's own table layout.
func writeMadeUpDatabase(_ code: MadeUpCode, in project: URL, layout: Int = 17, state: String = "complete", at date: Date = .now) throws {
    let url = ProjectDatabase.url(in: project)
    let folder = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try "*\n".write(to: folder.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
    for side in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + side) }

    let now = Int(date.timeIntervalSince1970 * 1000)
    func language(_ file: String) -> String { file.hasSuffix(".swift") ? "swift" : "typescript" }
    // codegraph's ids hold the line, so they change when code moves.
    func id(_ kind: String, _ name: String, _ file: String, _ line: Int) -> String { "\(kind):\(file)@\(name)@\(line)" }

    let queue = try DatabaseQueue(path: url.path)
    try queue.writeWithoutTransaction { db in try db.execute(sql: "PRAGMA journal_mode = WAL") }
    try queue.write { db in
        try db.execute(sql: """
            CREATE TABLE schema_versions (version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL, description TEXT);
            CREATE TABLE nodes (
                id TEXT PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, qualified_name TEXT NOT NULL,
                file_path TEXT NOT NULL, language TEXT NOT NULL, start_line INTEGER NOT NULL, end_line INTEGER NOT NULL,
                start_column INTEGER NOT NULL, end_column INTEGER NOT NULL, docstring TEXT, signature TEXT, visibility TEXT,
                is_exported INTEGER DEFAULT 0, is_async INTEGER DEFAULT 0, is_static INTEGER DEFAULT 0, is_abstract INTEGER DEFAULT 0,
                decorators TEXT, type_parameters TEXT, return_type TEXT, updated_at INTEGER NOT NULL
            );
            CREATE TABLE edges (
                id INTEGER PRIMARY KEY AUTOINCREMENT, source TEXT NOT NULL, target TEXT NOT NULL, kind TEXT NOT NULL,
                metadata TEXT, line INTEGER, col INTEGER, provenance TEXT DEFAULT NULL,
                FOREIGN KEY (source) REFERENCES nodes(id) ON DELETE CASCADE,
                FOREIGN KEY (target) REFERENCES nodes(id) ON DELETE CASCADE
            );
            CREATE TABLE files (
                path TEXT PRIMARY KEY, content_hash TEXT NOT NULL, language TEXT NOT NULL, size INTEGER NOT NULL,
                modified_at INTEGER NOT NULL, indexed_at INTEGER NOT NULL, node_count INTEGER DEFAULT 0, errors TEXT,
                generated INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE project_metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at INTEGER NOT NULL);
            """)
        for version in [1, layout] { try db.execute(sql: "INSERT OR REPLACE INTO schema_versions VALUES (?, ?, '')", arguments: [version, now]) }
        try db.execute(sql: "INSERT INTO project_metadata VALUES ('index_state', ?, ?)", arguments: [state, now])
        // A project with no code never gets this line.
        if !code.files.isEmpty { try db.execute(sql: "INSERT INTO project_metadata VALUES ('indexed_with_version', '1.6.7', ?)", arguments: [now]) }

        var ids: [String: String] = [:]
        func add(_ kind: String, _ name: String, _ file: String, _ line: Int, label: String) throws {
            let nodeID = id(kind, name, file, line)
            if ids[name] == nil { ids[name] = nodeID }
            try db.execute(sql: """
                INSERT INTO nodes (id, kind, name, qualified_name, file_path, language, start_line, end_line, start_column, end_column, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, 0, ?)
                """, arguments: [nodeID, kind, label, name, file, language(file), line, line, now])
        }
        func link(_ kind: String, _ source: String, _ target: String, _ line: Int?) throws {
            try db.execute(sql: "INSERT INTO edges (source, target, kind, line) VALUES (?, ?, ?, ?)", arguments: [source, target, kind, line])
        }
        for file in code.files {
            try db.execute(sql: "INSERT INTO files (path, content_hash, language, size, modified_at, indexed_at, generated) VALUES (?, 'x', ?, 1, ?, ?, ?)",
                           arguments: [file, language(file), now, now, code.generated.contains(file)])
            try add("file", file, file, 1, label: (file as NSString).lastPathComponent)
        }
        for item in code.items { try add(item.kind, item.name, item.file, item.line, label: item.name.components(separatedBy: "::").last ?? item.name) }
        // What holds an item: the type its full name starts with, or else its file.
        for item in code.items {
            let parent = item.name.components(separatedBy: "::").dropLast().joined(separator: "::")
            guard let holder = ids[parent] ?? ids[item.file] else { continue }
            try link("contains", holder, id(item.kind, item.name, item.file, item.line), nil)
        }
        for made in code.links {
            guard let source = ids[made.from], let target = ids[made.to] else {
                throw PlaybookError(message: "The made-up link \(made.from) to \(made.to) has an end that isn't there.")
            }
            try link(made.kind, source, target, made.line)
        }
    }
    // codegraph leaves the database on its own when it ends. Apple's SQLite keeps two files beside it.
    _ = try queue.writeWithoutTransaction { db in try Row.fetchOne(db, sql: "PRAGMA wal_checkpoint(TRUNCATE)") }
    try queue.close()
    for side in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + side) }
}

/// Answers Graphitree's calls to codegraph without the program. Safe to call from several threads.
final class StandIn: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [(arguments: [String], project: String)] = []
    /// What was last written for each project, to tell whether anything changed.
    private var written: [String: String] = [:]

    /// What each project holds, by its true path (`truePath`). A path that isn't here has no code.
    var code: [String: MadeUpCode] = [:]
    /// Projects whose `init` and `sync` stop with this on stderr.
    var fails: [String: String] = [:]
    /// How long `init` and `sync` would take in a project. Nothing really waits: a run longer than
    /// its time limit comes back as one that was cut off.
    var slow: [String: TimeInterval] = [:]
    var answer: (String) -> String = { _ in "made-up answer" }
    /// Runs at the start of each call, before anything is written.
    var onCall: (([String], URL) -> Void)?

    var calls: [(arguments: [String], project: String)] { lock.withLock { recorded } }
    func forget() { lock.withLock { recorded = [] } }

    var program: CodegraphProgram {
        CodegraphProgram { arguments, project, timeout in try self.run(arguments, project, timeout) }
    }

    private func run(_ arguments: [String], _ project: URL, _ timeout: TimeInterval) throws -> CodegraphRun {
        let here = URL(fileURLWithPath: truePath(project), isDirectory: true)
        lock.withLock { recorded.append((arguments, here.path)) }
        onCall?(arguments, here)
        func ended(_ status: Int32, _ output: String = "", errors: String = "") -> CodegraphRun {
            CodegraphRun(status: status, output: output, errors: errors, timedOut: false, isStillRunning: false)
        }
        // codegraph uses the index here when it can read one, finished or not, and otherwise the
        // nearest above.
        let home = isIndexed(here) ? here : parents(of: here).first(where: isIndexed)

        switch arguments.first {
        case "init", "sync":
            if let message = fails[here.path] { return ended(1, errors: "✗ Failed to sync: \(message)\n") }
            if let time = slow[here.path], time > timeout {
                return CodegraphRun(status: 0, output: "", errors: "", timedOut: true, isStillRunning: arguments.first == "init")
            }
            if arguments.first == "init" {
                try write(here, isUpdate: false)
                return ended(0, "Done\n")
            }
            guard let home else { return ended(1, errors: "✗ CodeGraph not initialized in \(here.path)\n") }
            // It makes a lock file first, whether or not anything changed.
            guard FileManager.default.isWritableFile(atPath: ProjectDatabase.url(in: home).deletingLastPathComponent().path) else {
                return ended(1, errors: "✗ Failed to sync: Sync could not acquire the file lock\n")
            }
            try write(home, isUpdate: true)
            return ended(0, "Done\n")
        case "explore":
            guard let home else { return ended(1, errors: "✗ CodeGraph not initialized in \(here.path)\n") }
            guard home == here else { return ended(0, "An answer from another checkout.\n") }
            return ended(0, answer(arguments.last ?? ""))
        default:
            return ended(1, errors: "error: unknown command '\(arguments.first ?? "")'\n")
        }
    }

    private func isIndexed(_ folder: URL) -> Bool {
        do {
            _ = try ProjectDatabase(folder: folder)
            return true
        } catch { return error as? ProjectDatabase.Problem == .unfinished }
    }

    private func parents(of folder: URL) -> [URL] {
        var found: [URL] = []
        var parent = folder.deletingLastPathComponent()
        while parent.path != "/" {
            found.append(parent)
            parent = parent.deletingLastPathComponent()
        }
        return found
    }

    /// Reads the project again, less what its codegraph.json leaves out. An update that finds
    /// nothing changed writes nothing, so the dates in the index stay.
    private func write(_ project: URL, isUpdate: Bool) throws {
        var code = code[project.path] ?? MadeUpCode(files: [], items: [], links: [])
        let settings = project.appendingPathComponent("codegraph.json")
        if let data = try? Data(contentsOf: settings),
           let patterns = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["exclude"] as? [String] {
            // codegraph reads these as git does: brackets stand for one letter, unless a backslash
            // comes first. A pattern with bare ones matches no file made up here.
            let globs = patterns.filter { $0.range(of: #"(^|[^\\])\["#, options: .regularExpression) == nil }.map { PathGlob($0.replacingOccurrences(of: "\\", with: "")) }
            func isOut(_ file: String) -> Bool { globs.contains { $0.matches(file) } }
            code.files.removeAll(where: isOut)
            code.items.removeAll { isOut($0.file) }
            let names = Set(code.files + code.items.map(\.name))
            code.links.removeAll { !names.contains($0.from) || !names.contains($0.to) }
        }
        let now = String(describing: code)
        let isSame = lock.withLock {
            defer { written[project.path] = now }
            return written[project.path] == now
        }
        if isUpdate, isSame, (try? ProjectDatabase(folder: project)) != nil { return }
        try writeMadeUpDatabase(code, in: project)
    }
}
