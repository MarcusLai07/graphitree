import CryptoKit
import Foundation
import GRDB

/// Graphitree's own index over every project, which the screens read. `openCombined` opens it, and
/// each project is copied into it from codegraph.
final class GraphIndex {
    /// Bump when the schema or the classification rules change, so old indexes are made again.
    static let schemaVersion = 8

    let source: GraphSource
    let queue: DatabaseQueue

    init(source: GraphSource, queue: DatabaseQueue) {
        self.source = source
        self.queue = queue
    }

    /// Names an index after a folder's path.
    static func shortHash(_ path: String) -> String {
        SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func createTables(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE nodes (
                id TEXT PRIMARY KEY,
                label TEXT NOT NULL,
                label_key TEXT NOT NULL,
                kind TEXT NOT NULL,
                source_file TEXT NOT NULL,
                source_location TEXT,
                project TEXT NOT NULL,
                folder TEXT NOT NULL,
                noise_kind TEXT,
                noise_group TEXT,
                degree INTEGER NOT NULL,
                hidden INTEGER NOT NULL DEFAULT 0
            ) WITHOUT ROWID;
            CREATE TABLE edges (
                source TEXT NOT NULL,
                target TEXT NOT NULL,
                relation TEXT NOT NULL,
                removed INTEGER NOT NULL DEFAULT 0
            );
            CREATE VIRTUAL TABLE nodes_fts USING fts5(id UNINDEXED, label, path, tokenize = 'trigram');
            CREATE TABLE files (
                path TEXT PRIMARY KEY,
                project TEXT NOT NULL,
                node_count INTEGER NOT NULL
            ) WITHOUT ROWID;
            CREATE TABLE projects (
                path TEXT PRIMARY KEY,
                state TEXT NOT NULL,
                indexed_at DATETIME,
                codegraph_version TEXT,
                stamp TEXT,
                problem TEXT
            ) WITHOUT ROWID;
            """)
    }

    static func createIndexes(_ db: Database) throws {
        try db.execute(sql: """
            CREATE INDEX nodes_project_folder ON nodes(project, folder);
            CREATE INDEX nodes_source_file ON nodes(source_file);
            CREATE INDEX edges_source ON edges(source);
            CREATE INDEX edges_target ON edges(target);
            """)
    }

    // MARK: - Rules

    struct RuleEffect: Equatable, Sendable {
        var nodes = 0
        var edges = 0
    }

    /// Marks what the rules remove and reports how much each rule accounts for. When two rules
    /// could claim the same node, the first match gets the count.
    @discardableResult
    func apply(_ rules: RuleSet) throws -> [String: RuleEffect] {
        try queue.write { db in
            try db.execute(sql: "UPDATE nodes SET hidden = 0 WHERE hidden != 0")
            try db.execute(sql: "UPDATE edges SET removed = 0 WHERE removed != 0")
            return try Self.apply(rules, db)
        }
    }

    /// Marks what the rules remove where nothing is marked yet: everywhere, or in one project.
    @discardableResult
    static func apply(_ rules: RuleSet, to project: String? = nil, _ db: Database) throws -> [String: RuleEffect] {
        let inProject = StatementArguments(project.map { [$0] } ?? [])
        var effects: [String: RuleEffect] = [:]
        var hidden = Set<String>()
        let nodeRows = try Row.fetchCursor(
            db,
            sql: "SELECT id, source_file FROM nodes" + (project == nil ? "" : " WHERE project = ?"),
            arguments: inProject
        )
        while let row = try nodeRows.next() {
            let id: String = row[0]
            if let rule = rules.hidingRule(node: id, path: row[1]) {
                hidden.insert(id)
                effects[rule, default: RuleEffect()].nodes += 1
            }
        }

        var removedEdges: [(rowid: Int64, reason: Int)] = []
        let edgeRows = try Row.fetchCursor(
            db,
            sql: "SELECT rowid, source, target, relation FROM edges" + (project == nil ? "" : " WHERE source IN (SELECT id FROM nodes WHERE project = ?)"),
            arguments: inProject
        )
        while let row = try edgeRows.next() {
            let source: String = row[1]
            let target: String = row[2]
            if let rule = rules.rejectingRule(source: source, target: target, relation: row[3]) {
                removedEdges.append((row[0], 1))
                effects[rule, default: RuleEffect()].edges += 1
            } else if hidden.contains(source) || hidden.contains(target) {
                removedEdges.append((row[0], 2))
            }
        }

        let hide = try db.makeStatement(sql: "UPDATE nodes SET hidden = 1 WHERE id = ?")
        for id in hidden { try hide.execute(arguments: [id]) }
        let remove = try db.makeStatement(sql: "UPDATE edges SET removed = ? WHERE rowid = ?")
        for edge in removedEdges { try remove.execute(arguments: [edge.reason, edge.rowid]) }
        return effects
    }

    /// The decisions about something that isn't there any more. None is, until every project has
    /// been read since it was made: Build offers to remove these.
    func orphanedRules(_ rules: RuleSet) throws -> Set<String> {
        try queue.read { db in
            guard let allRead = try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key = 'all_read'").flatMap(Double.init) else { return [] }
            let dates = ISO8601DateFormatter()
            let nodes = Set(try String.fetchAll(db, sql: "SELECT id FROM nodes"))
            let paths = try String.fetchAll(db, sql: "SELECT path FROM files")
            let pathSet = Set(paths)
            let groups = Set(try String.fetchAll(db, sql: "SELECT DISTINCT noise_group FROM nodes WHERE noise_group IS NOT NULL"))
            let projects = Set(try String.fetchAll(db, sql: "SELECT DISTINCT project FROM nodes"))

            func keepTargetExists(_ finding: String) -> Bool {
                guard let colon = finding.firstIndex(of: ":") else { return true }
                let anchor = String(finding[finding.index(after: colon)...])
                switch String(finding[..<colon]) {
                case "generated": return groups.contains(anchor)
                case "duplicate": return projects.contains(anchor)
                default: return true
                }
            }

            var orphaned = Set<String>()
            for entry in rules.active {
                guard let made = dates.date(from: entry.at), made.timeIntervalSince1970 < allRead else { continue }
                let isLive: Bool
                switch entry.op {
                case CurationEntry.Op.hidePath:
                    let glob = PathGlob(entry.glob ?? "")
                    isLive = glob.isExactPath ? pathSet.contains(entry.glob ?? "") : paths.contains(where: glob.matches)
                case CurationEntry.Op.hideNode:
                    isLive = nodes.contains(entry.node ?? "")
                case CurationEntry.Op.rejectEdge:
                    isLive = nodes.contains(entry.source ?? "") && nodes.contains(entry.target ?? "")
                case CurationEntry.Op.keep:
                    isLive = keepTargetExists(entry.finding ?? "")
                default:
                    isLive = true
                }
                if !isLive { orphaned.insert(entry.id) }
            }
            return orphaned
        }
    }

    // MARK: - Counts

    func overview() throws -> OverviewData {
        try queue.read { db in
            func count(_ table: String, _ condition: String = "1") throws -> Int { try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table) WHERE \(condition)") ?? 0 }
            return OverviewData(
                nodes: try count("nodes"),
                edges: try count("edges"),
                hiddenNodes: try count("nodes", "hidden != 0"),
                removedEdges: try count("edges", "removed != 0"),
                noiseNodes: try count("nodes", "hidden = 0 AND noise_kind IS NOT NULL")
            )
        }
    }

    /// Every project with its item count, largest first.
    func projectSizes() throws -> [(project: String, nodes: Int)] {
        try queue.read { db in
            try Row.fetchAll(db, sql: "SELECT project, COUNT(*) FROM nodes GROUP BY project ORDER BY COUNT(*) DESC, project").map { (project: $0[0], nodes: $0[1]) }
        }
    }

    func nodeCount(inProject project: String) throws -> Int {
        try queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM nodes WHERE project = ?", arguments: [project]) ?? 0
        }
    }
}

struct OverviewData: Sendable, Equatable {
    let nodes: Int
    let edges: Int
    let hiddenNodes: Int
    let removedEdges: Int
    /// Generated and third-party items that aren't hidden.
    let noiseNodes: Int

    var visibleNodes: Int { nodes - hiddenNodes }
    var visibleEdges: Int { edges - removedEdges }
    var noiseShare: Double { visibleNodes == 0 ? 0 : Double(noiseNodes) / Double(visibleNodes) }
}
