import Foundation
import GRDB

// Graphitree's own index over every project, which the map, search and questions across projects
// read. Each project is copied into it from the index codegraph keeps in that project.

/// How a project's last refresh went.
enum ProjectState: String, Sendable {
    case ready
    case failed
    /// It has nothing codegraph can read, which isn't a failure.
    case noCode = "no code"
}

struct ProjectStatus: Equatable, Sendable {
    /// From the graph's root, such as `work/shop`.
    var project: String
    var state: ProjectState
    /// When its index was last known to match its files. After a failed refresh, that's the age of
    /// what's shown. Nil when it has never worked.
    var indexedAt: Date?
    var codegraphVersion: String?
    /// `ProjectDatabase.stamp()` of the copy that's here.
    var stamp: String?
    /// What went wrong, when the last refresh failed.
    var problem: String?

    /// Whether there's anything of it to show.
    var isOnMap: Bool { state != .noCode && indexedAt != nil }
}

extension GraphIndex {
    /// Opens the combined index, empty the first time. It reads no project: `store` copies those in.
    static func openCombined(source: GraphSource, cacheDirectory: URL) throws -> GraphIndex {
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        // Named after the root, which stays the same when Graphitree's own folder moves, and after
        // the schema. An AI tool keeps its server from before an update running for days, and that
        // one must find its own index, not empty the new one.
        let root = URL(fileURLWithPath: source.rootPath).resolvingSymlinksInPath().path
        let url = cacheDirectory.appendingPathComponent("combined-\(shortHash(root))-\(schemaVersion).sqlite")
        let queue: DatabaseQueue
        do {
            queue = try openOrCreate(url)
        } catch let error as DatabaseError where [.SQLITE_NOTADB, .SQLITE_CORRUPT].contains(error.resultCode) {
            // Everything in it can be copied again from the projects.
            for side in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + side) }
            queue = try openOrCreate(url)
        } catch let error as DatabaseError where [.SQLITE_CANTOPEN, .SQLITE_READONLY].contains(error.resultCode) {
            // An AI tool in a sandbox can't write here. It can still read the last copy.
            guard let reading = try? ProjectDatabase.open(url), try reading.read(isMade) else { throw error }
            queue = reading
        }
        return GraphIndex(source: source, queue: queue)
    }

    /// Removes index files of older layouts, which can be hundreds of megabytes. An AI tool's server
    /// from before an update still uses its own, so a file stays for 30 days after its last known use.
    /// macOS doesn't note every read, so one that's only read can look unused sooner than it is.
    static func removeOutdated(in cacheDirectory: URL, now: Date = .now) {
        // Before 0.12, they were named after the graph alone.
        let name = #/(?:[0-9a-f]{16}|combined-[0-9a-f]{16}-(?<version>\d+))\.sqlite(?:-wal|-shm)?/#
        let dates: Set<URLResourceKey> = [.contentModificationDateKey, .contentAccessDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: Array(dates))) ?? []
        let outdated = files.filter { file in
            guard let match = file.lastPathComponent.wholeMatch(of: name) else { return false }
            return match.version.flatMap { Int($0) }.map { $0 < schemaVersion } ?? true
        }
        // An index and the two files SQLite keeps beside it stay or go together.
        for index in Dictionary(grouping: outdated, by: { $0.lastPathComponent.components(separatedBy: ".sqlite")[0] }).values {
            let used = index.compactMap { try? $0.resourceValues(forKeys: dates) }.flatMap { [$0.contentModificationDate, $0.contentAccessDate] }.compactMap { $0 }
            guard let last = used.max(), now.timeIntervalSince(last) >= 30 * 86400 else { continue }
            for file in index { try? FileManager.default.removeItem(at: file) }
        }
    }

    private static func openOrCreate(_ url: URL) throws -> DatabaseQueue {
        var configuration = Configuration()
        // The app, the command and AI tools all copy projects in. Each waits for the one before it.
        configuration.busyMode = .timeout(5)
        let queue = try DatabaseQueue(path: url.path, configuration: configuration)
        guard try !queue.read(isMade) else { return queue }
        try turnOnWAL(queue)
        try queue.write { db in
            // Another process may have made it since.
            guard try !isMade(db) else { return }
            try createTables(db)
            try createIndexes(db)
        }
        return queue
    }

    /// With WAL, a copy and someone reading the map never wait for each other. The file keeps the
    /// setting. SQLite waits its turn to write but not to change this, so when several processes
    /// make the index at once, all but one are refused and have to ask again.
    private static func turnOnWAL(_ queue: DatabaseQueue) throws {
        let deadline = Date.now.addingTimeInterval(5)
        while true {
            do {
                return try queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA journal_mode = WAL") }
            } catch let error as DatabaseError where error.resultCode == .SQLITE_BUSY && Date.now < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }

    /// The tables are all made at once, so one of them stands for the rest.
    private static func isMade(_ db: Database) throws -> Bool {
        try Bool.fetchOne(db, sql: "SELECT COUNT(*) FROM sqlite_master WHERE name = 'meta'") == true
    }

    /// Copies a project in, in place of what was there, with the cleanup rules applied. Other
    /// projects aren't touched, and if it fails, neither is this one.
    ///
    /// `codegraphVersion` is the one that made the project's index. Left out, it's kept as unknown.
    func store(_ items: ProjectItems, stamp: String, at date: Date, rules: RuleSet, codegraphVersion: String? = nil) throws {
        // Everything that can be worked out beforehand is, so others wait as little as possible.
        let rows = Rows(items, isWholeMap: source.scheme.singleRepoName == items.project)
        try queue.write { db in
            try Self.removeItems(of: items.project, db)
            let insertNode = try db.makeStatement(sql: """
                INSERT OR REPLACE INTO nodes(
                    id, label, label_key, kind, source_file, source_location,
                    project, folder, noise_kind, noise_group, degree
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """)
            for node in rows.nodes { try insertNode.execute(arguments: node) }
            let insertFile = try db.makeStatement(sql: "INSERT OR REPLACE INTO files(path, project, node_count) VALUES (?, ?, ?)")
            for file in rows.files { try insertFile.execute(arguments: file) }
            let insertEdge = try db.makeStatement(sql: "INSERT INTO edges(source, target, relation) VALUES (?, ?, ?)")
            for edge in rows.edges { try insertEdge.execute(arguments: edge) }
            try db.execute(sql: "INSERT INTO nodes_fts(id, label, path) SELECT id, label, source_file FROM nodes WHERE project = ?", arguments: [items.project])
            try db.execute(
                sql: "INSERT OR REPLACE INTO projects(path, state, indexed_at, codegraph_version, stamp) VALUES (?, ?, ?, ?, ?)",
                arguments: [items.project, ProjectState.ready.rawValue, date, codegraphVersion, stamp]
            )
            try Self.apply(rules, to: items.project, db)
        }
    }

    /// A project as rows of the combined index.
    private struct Rows {
        var nodes: [StatementArguments] = []
        var files: [StatementArguments] = []
        var edges: [StatementArguments] = []

        init(_ items: ProjectItems, isWholeMap: Bool) {
            // One line on the map for something called five times, as the screens expect.
            struct Line: Hashable { var source, target, relation: String }
            let lines = Set(items.links.map { Line(source: $0.source, target: $0.target, relation: $0.relation) })
            var degree: [String: Int] = [:]
            for line in lines {
                degree[line.source, default: 0] += 1
                degree[line.target, default: 0] += 1
            }
            edges = lines.sorted { ($0.source, $0.target, $0.relation) < ($1.source, $1.target, $1.relation) }.map { [$0.source, $0.target, $0.relation] }

            struct File { var path, folder: String; var noiseKind, noiseGroup: String?; var count = 0 }
            // A map of a single repo has paths from the repo, with no project in front.
            let prefix = isWholeMap ? "" : items.project + "/"
            var byPath: [String: File] = [:]
            func file(_ name: String, isGenerated: Bool) -> File {
                let path = prefix + name
                return byPath[name] ?? File(
                    path: path,
                    folder: GraphIndex.folderArea(of: items.project + "/" + name, project: items.project),
                    noiseKind: (SourcePath.noiseKind(of: path) ?? (isGenerated ? .generated : nil))?.rawValue,
                    noiseGroup: SourcePath.noiseGroup(of: path) ?? (isGenerated ? path : nil)
                )
            }
            for item in items.items.sorted(by: { $0.id < $1.id }) {
                var file = file(item.file, isGenerated: item.isGenerated)
                file.count += 1
                byPath[item.file] = file
                nodes.append([
                    item.id, item.label, item.label.lowercased(), item.kind, file.path, "L\(item.line)",
                    items.project, file.folder, file.noiseKind, file.noiseGroup,
                    degree[item.id] ?? 0,
                ])
            }
            for name in items.files where byPath[name] == nil { byPath[name] = file(name, isGenerated: false) }
            files = byPath.values.map { [$0.path, items.project, $0.count] }
        }
    }

    /// Records how a refresh went when there's nothing to copy: it failed, the project has no code,
    /// or its files hadn't changed. `problem` is what went wrong.
    func mark(_ project: String, _ state: ProjectState, at date: Date, problem: String? = nil) throws {
        try queue.write { db in
            switch state {
            case .ready:
                try db.execute(sql: """
                    INSERT INTO projects(path, state, indexed_at) VALUES (?, ?, ?)
                    ON CONFLICT(path) DO UPDATE SET state = excluded.state, indexed_at = excluded.indexed_at, problem = NULL
                    """, arguments: [project, state.rawValue, date])
            case .failed:
                // The last copy still answers, so it keeps its date.
                try db.execute(sql: """
                    INSERT INTO projects(path, state, problem) VALUES (?, ?, ?)
                    ON CONFLICT(path) DO UPDATE SET state = excluded.state, problem = excluded.problem
                    """, arguments: [project, state.rawValue, problem])
            case .noCode:
                // Without a stamp, it's copied again as soon as there's code.
                try Self.removeItems(of: project, db)
                try db.execute(sql: "INSERT OR REPLACE INTO projects(path, state, indexed_at) VALUES (?, ?, ?)", arguments: [project, state.rawValue, date])
            }
        }
    }

    /// Takes out every project but these: ones that are gone, or that you left out.
    func keepOnly(_ projects: Set<String>) throws {
        // One at a time, so someone copying a project in doesn't wait for all of them.
        for project in try projectStatuses().map(\.project) where !projects.contains(project) {
            try queue.write { db in
                try Self.removeItems(of: project, db)
                try db.execute(sql: "DELETE FROM projects WHERE path = ?", arguments: [project])
            }
        }
    }

    /// Records that every project was read by a round that began then, or with nil, that one still
    /// has to be. A decision that matches nothing is only called that when it's older.
    func markAllRead(since date: Date?) throws {
        try queue.write { db in
            if let date {
                try db.execute(sql: "INSERT OR REPLACE INTO meta(key, value) VALUES ('all_read', ?)", arguments: [String(date.timeIntervalSince1970)])
            } else {
                try db.execute(sql: "DELETE FROM meta WHERE key = 'all_read'")
            }
        }
    }

    func projectStatuses() throws -> [ProjectStatus] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT path, state, indexed_at, codegraph_version, stamp, problem FROM projects ORDER BY path").map { row in
                ProjectStatus(project: row[0], state: ProjectState(rawValue: row[1]) ?? .failed, indexedAt: row[2], codegraphVersion: row[3], stamp: row[4], problem: row[5])
            }
        }
    }

    /// Tells whether something else has written to the index, without reading what's in it.
    struct Version: Equatable {
        /// SQLite's own count of what other connections wrote.
        fileprivate var writes: Int
        /// Each project with the stamp of its copy. A refresh that found nothing new leaves it be.
        var contents: [String: String]
    }

    func version() throws -> Version {
        try queue.read { db in
            let stamps = try Row.fetchAll(db, sql: "SELECT path, stamp FROM projects").map { (($0[0] as String), ($0[1] as String?) ?? "") }
            return Version(writes: try Int.fetchOne(db, sql: "PRAGMA data_version") ?? 0, contents: Dictionary(uniqueKeysWithValues: stamps))
        }
    }

    /// What a question's words are found in, best first: in an item's name, then in its path. What
    /// you've hidden isn't listed.
    func searchItems(_ question: String, in projects: [String], limit: Int = 40) throws -> [AnswerItem] {
        let words = Self.words(of: question)
        guard !words.isEmpty else { return [] }
        // Lists go in as JSON, because SQLite takes only so many separate values.
        func list(_ values: [String]) throws -> String { String(decoding: try JSONEncoder().encode(values), as: UTF8.self) }
        return try queue.read { db in
            try Row.fetchAll(db, sql: """
                WITH words AS (SELECT value AS word FROM json_each(:words)),
                found AS (
                    SELECT id, label, kind, source_file, source_location, project, noise_kind IS NOT NULL AS is_noise, degree,
                        (SELECT COUNT(*) FROM words WHERE instr(label_key, word) > 0) AS in_label,
                        (SELECT COUNT(*) FROM words WHERE instr(label_key, word) = 0 AND instr(lower(source_file), word) > 0) AS in_path
                    FROM nodes WHERE hidden = 0 AND project IN (SELECT value FROM json_each(:projects))
                )
                SELECT id, label, kind, source_file, source_location, project, is_noise FROM found WHERE in_label + in_path > 0
                ORDER BY in_label DESC, in_path DESC, is_noise, length(label), degree DESC, id LIMIT :limit
                """, arguments: ["words": try list(words), "projects": try list(projects), "limit": limit]).map { row in
                AnswerItem(id: row[0], label: row[1], kind: row[2], path: row[3], location: row[4] ?? "", project: row[5],
                           isGenerated: row[6])
            }
        }
    }

    /// Which of these items your cleanup hides.
    func hiddenItems(among ids: Set<String>) throws -> Set<String> {
        let list = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
        return try queue.read { try String.fetchSet($0, sql: "SELECT id FROM nodes WHERE hidden = 1 AND id IN (SELECT value FROM json_each(?))", arguments: [list]) }
    }

    /// The words worth looking for: three letters or more, each once, without the ones any question has.
    static func words(of question: String) -> [String] {
        let words = question.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return Set(words.filter { $0.count >= 3 && !commonWords.contains($0) }).sorted()
    }

    private static let commonWords: Set<String> = [
        "about", "all", "and", "any", "are", "been", "being", "but", "can", "could", "did", "does", "doing", "for", "from",
        "had", "has", "have", "how", "into", "its", "not", "our", "should", "that", "the", "their", "them", "then", "there",
        "these", "they", "this", "those", "use", "used", "uses", "using", "was", "were", "what", "when", "where", "which",
        "who", "why", "will", "with", "would", "you", "your",
    ]

    private static func removeItems(of project: String, _ db: Database) throws {
        for sql in [
            "DELETE FROM edges WHERE source IN (SELECT id FROM nodes WHERE project = ?)",
            "DELETE FROM nodes_fts WHERE id IN (SELECT id FROM nodes WHERE project = ?)",
            "DELETE FROM nodes WHERE project = ?",
            "DELETE FROM files WHERE project = ?",
        ] { try db.execute(sql: sql, arguments: [project]) }
    }
}
