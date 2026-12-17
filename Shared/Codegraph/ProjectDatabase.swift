import Foundation
import GRDB

/// The index codegraph keeps in one project, read and never written.
///
/// codegraph itself looks in the folders above when a project has no index it can read. In a
/// worktree that's the main checkout, so its exit code says nothing about this folder. This only
/// ever opens the folder it's given.
final class ProjectDatabase {
    enum Problem: LocalizedError, Equatable {
        case missing
        case damaged
        /// Indexing was stopped halfway, is still going, or has the file locked.
        case unfinished
        case otherLayout(Int)

        var errorDescription: String? {
            switch self {
            case .missing: "It has no index."
            case .damaged: "Its index can't be read."
            case .unfinished: "Its index isn't finished."
            case .otherLayout(let layout): "codegraph wrote its index in layout \(layout), which this version of Graphitree can't read."
            }
        }
    }

    /// In place of codegraph's own `.codegraph`.
    static let folderName = ".graphitree"
    /// The database layout of the pinned codegraph. It isn't a published format, so another one
    /// isn't guessed at.
    static let layout = 17

    static func url(in folder: URL) -> URL {
        folder.appendingPathComponent(folderName, isDirectory: true).appendingPathComponent("codegraph.db")
    }

    private let queue: DatabaseQueue

    init(folder: URL) throws {
        let url = Self.url(in: folder)
        guard FileManager.default.fileExists(atPath: url.path) else { throw Problem.missing }
        queue = try Self.open(url)
        let found = try read { db in
            (layout: try Int.fetchOne(db, sql: "SELECT MAX(version) FROM schema_versions"),
             state: try String.fetchOne(db, sql: "SELECT value FROM project_metadata WHERE key = 'index_state'"))
        }
        guard let layout = found.layout else { throw Problem.damaged }
        guard layout == Self.layout else { throw Problem.otherLayout(layout) }
        guard found.state == "complete" else { throw Problem.unfinished }
    }

    /// The files codegraph read, from the project's folder.
    func files() throws -> [String] {
        try read { try String.fetchAll($0, sql: "SELECT path FROM files ORDER BY path") }
    }

    /// The only way in: GRDB refuses a write inside a read.
    func read<T>(_ value: (Database) throws -> T) throws -> T {
        do { return try queue.read(value) } catch let error as DatabaseError { throw Self.problem(error) }
    }

    /// A damaged index gets deleted, so only what can't come right by itself is called that. A full
    /// disk or a drive that gives an error isn't.
    private static func problem(_ error: DatabaseError) -> Problem {
        [.SQLITE_NOTADB, .SQLITE_CORRUPT, .SQLITE_ERROR].contains(error.resultCode) ? .damaged : .unfinished
    }

    /// Opens a database for reading, even in a folder that can't be written. The combined index uses it too.
    static func open(_ url: URL) throws -> DatabaseQueue {
        func opened(_ path: String, _ configuration: Configuration) throws -> DatabaseQueue {
            let queue = try DatabaseQueue(path: path, configuration: configuration)
            try queue.read { _ = try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM sqlite_master") }
            return queue
        }
        // codegraph's database needs two small files beside it to be read while something else
        // writes, and codegraph takes them away when it ends. A read-only connection can't make
        // them, so this isn't one. Nothing is written through it (see `read`).
        var sharing = Configuration()
        sharing.busyMode = .timeout(2)
        do {
            return try opened(url.path, sharing)
        } catch let error as DatabaseError where [.SQLITE_CANTOPEN, .SQLITE_READONLY].contains(error.resultCode) {
            // A tool in a sandbox may not make them either. Nothing here can write then, so with no
            // changes waiting beside it, the file can be read as it stands.
            let waiting = (try? FileManager.default.attributesOfItem(atPath: url.path + "-wal"))?[.size] as? Int ?? 0
            guard waiting == 0 else { throw Problem.unfinished }
            var alone = Configuration()
            alone.readonly = true
            do { return try opened(url.absoluteString + "?immutable=1", alone) } catch let error as DatabaseError { throw problem(error) }
        } catch let error as DatabaseError {
            throw problem(error)
        }
    }
}

// MARK: - What's in it

/// A thing in a project, and everything that uses it.
struct Use: Equatable, Sendable {
    /// The place that uses it, and what does.
    struct User: Equatable, Sendable {
        var id: String
        var label: String
        var file: String
        var line: Int
        /// codegraph's word for it, such as `calls` or `imports`.
        var relation: String
    }

    var item: ProjectItems.Item
    /// `Cart::add`, or a file's path.
    var fullName: String
    var users: [User]
}

extension ProjectDatabase {
    /// Changes whenever the files do. Take it before the items: if a refresh comes in between, the
    /// stamp is the older of the two, and the project is copied once too often, not once too few.
    func stamp() throws -> String {
        try read { db in
            let files = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM files") ?? 0
            let newest = try Int64.fetchOne(db, sql: "SELECT MAX(indexed_at) FROM files") ?? 0
            return "\(files) files, newest \(newest)"
        }
    }

    /// The codegraph that made the index, or nil when there was no code to read.
    func codegraphVersion() throws -> String? {
        try read { try String.fetchOne($0, sql: "SELECT value FROM project_metadata WHERE key = 'indexed_with_version'") }
    }

    /// Everything in the project, in Graphitree's terms. `project` is its path from the graph's root.
    func items(project: String) throws -> ProjectItems {
        try read { db in
            let contents = try Contents(db, project: project)
            var links: [ProjectItems.Link] = []
            try contents.eachLink(db) { source, target, relation, line in
                links.append(ProjectItems.Link(source: contents.items[source].id, target: contents.items[target].id, relation: relation, line: line))
            }
            return ProjectItems(
                project: project,
                files: try String.fetchAll(db, sql: "SELECT path FROM files ORDER BY path"),
                items: contents.items,
                links: links
            )
        }
    }

    /// Each thing with that label, full name, path or file name, and what uses it. `Cart.add` is
    /// read as codegraph's own `Cart::add`, or as one further in, such as `Shop::Cart::add`. One
    /// that nothing uses is listed too, so it isn't taken for a name that doesn't exist.
    func usersOf(_ name: String, project: String) throws -> [Use] {
        try read { db in
            let contents = try Contents(db, project: project)
            // The map and searches show paths from the graph's root.
            let fullName = name.hasPrefix(project + "/") ? String(name.dropFirst(project.count + 1)) : name
            var found = contents.items.indices.filter { contents.items[$0].label == name || contents.fullNames[$0] == fullName }
            if found.isEmpty {
                let ownName = fullName.replacingOccurrences(of: ".", with: "::")
                found = contents.items.indices.filter { contents.fullNames[$0] == ownName }
                if found.isEmpty { found = contents.items.indices.filter { contents.fullNames[$0].hasSuffix("::" + ownName) } }
            }
            guard !found.isEmpty else { return [] }

            var users = Dictionary(uniqueKeysWithValues: found.map { ($0, [Use.User]()) })
            try contents.eachLink(db) { source, target, relation, line in
                guard relation != "contains" else { return }
                let item = contents.items[source]
                let user = Use.User(id: item.id, label: item.label, file: item.file, line: line ?? item.line, relation: relation)
                users[target]?.append(user)
                // Importing one thing from a file is importing the file.
                if relation == "imports", let file = contents.itemByFile[contents.items[target].file] {
                    users[file]?.append(user)
                }
            }
            return found.map { index in
                let sorted = (users[index] ?? []).sorted { ($0.file, $0.line, $0.label, $0.relation, $0.id) < ($1.file, $1.line, $1.label, $1.relation, $1.id) }
                // Two calls on one line are one place to look, and so is importing two things.
                let places = sorted.enumerated().filter { $0.offset == 0 || sorted[$0.offset - 1] != $0.element }.map(\.element)
                return Use(item: contents.items[index], fullName: contents.fullNames[index], users: places)
            }
        }
    }

    /// A project's items, by their place in the list, and how codegraph's own ids lead to them.
    private struct Contents {
        private(set) var items: [ProjectItems.Item] = []
        private(set) var fullNames: [String] = []
        private(set) var itemByFile: [String: Int] = [:]
        private var itemByOwnID: [String: Int] = [:]
        private var fileByImportLine: [String: String] = [:]

        init(_ db: Database, project: String) throws {
            // In the order of the code, so items that share a name are numbered by line.
            let rows = try Row.fetchCursor(db, sql: """
                SELECT n.id, n.kind, n.name, n.qualified_name, n.file_path, n.start_line, COALESCE(f.generated, 0)
                FROM nodes n LEFT JOIN files f ON f.path = n.file_path
                ORDER BY n.file_path, n.start_line, n.start_column, n.id
                """)
            while let row = try rows.next() {
                let ownID: String = row[0]
                let kind: String = row[1]
                let file: String = row[4]
                // codegraph lists each import line. It isn't a thing in the code.
                guard kind != "import" else {
                    fileByImportLine[ownID] = file
                    continue
                }
                let isFile = kind == "file"
                let fullName: String = isFile ? file : row[3]
                if isFile { itemByFile[file] = items.count }
                itemByOwnID[ownID] = items.count
                fullNames.append(fullName)
                items.append(ProjectItems.Item(
                    id: ProjectItems.id(project: project, file: file, kind: kind, name: fullName),
                    label: isFile ? (file as NSString).lastPathComponent : row[2],
                    kind: kind,
                    file: file,
                    line: row[5],
                    isGenerated: row[6]
                ))
            }
            let count = Dictionary(items.map { ($0.id, 1) }, uniquingKeysWith: +)
            var copies: [String: Int] = [:]
            for place in items.indices {
                let item = items[place]
                guard let count = count[item.id], count > 1 else { continue }
                copies[item.id, default: 0] += 1
                items[place].id = ProjectItems.id(project: project, file: item.file, kind: item.kind, name: fullNames[place], copy: copies[item.id] ?? 1, of: count)
            }
        }

        /// Goes through the links between items. What an import line leads to, its file uses. A link
        /// to an import line is left out: it says only that the file has that line.
        func eachLink(_ db: Database, _ body: (_ source: Int, _ target: Int, _ relation: String, _ line: Int?) -> Void) throws {
            let rows = try Row.fetchCursor(db, sql: "SELECT source, target, kind, line FROM edges ORDER BY id")
            while let row = try rows.next() {
                let source: String = row[0]
                guard let target = itemByOwnID[row[1]],
                      let user = itemByOwnID[source] ?? fileByImportLine[source].flatMap({ itemByFile[$0] }) else { continue }
                body(user, target, row[2], row[3])
            }
        }
    }
}
