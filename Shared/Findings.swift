import Foundation
import GRDB

enum Detector: String, CaseIterable, Identifiable, Hashable, Sendable {
    case generated, duplicates

    var id: String { rawValue }

    var title: String {
        switch self {
        case .generated: return "Generated Code"
        case .duplicates: return "Indexed Twice"
        }
    }

    var symbol: String {
        switch self {
        case .generated: return "gearshape.2"
        case .duplicates: return "square.on.square"
        }
    }

    var explanation: String {
        switch self {
        case .generated:
            return "Build output and third-party code. Leave it out of the index and it's never read, so no answer has it."
        case .duplicates:
            return "The same files appear under two project paths, usually because a project moved."
        }
    }
}

struct Finding: Identifiable, Hashable, Sendable {
    /// Stable across rebuilds where possible, because "keep" decisions refer to it.
    let id: String
    let detector: Detector
    /// What the details query looks up: a node, a folder, a project or a label.
    let anchor: String
    let title: String
    let location: String
    let project: String
    let count: Int
    let unit: String
    let note: String
    let removal: CurationAction
    /// The folder, file or project this is, from the graph's root, so it can be left out of the index.
    let path: String

    var affects: String { "\(count.formatted()) \(unit)" }
}

struct FindingDetail: Identifiable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let trailing: String
}

extension GraphIndex {
    func findings(rules: RuleSet) throws -> [Detector: [Finding]] {
        let kept = rules.keptFindings
        let root = source.rootPath
        return try queue.read { db in
            let all: [Detector: [Finding]] = [.generated: try Self.generated(db), .duplicates: try Self.duplicates(db, root: root)]
            return all.mapValues { $0.filter { !kept.contains($0.id) } }
        }
    }

    private static func plural(_ count: Int, _ singular: String) -> String {
        count == 1 ? singular : singular + "s"
    }

    private static func generated(_ db: Database) throws -> [Finding] {
        try Row.fetchAll(db, sql: """
            SELECT noise_group, MIN(project), COUNT(*), COUNT(DISTINCT source_file)
            FROM nodes WHERE hidden = 0 AND noise_group IS NOT NULL GROUP BY noise_group
            """).map { row in
            let group: String = row[0]
            let nodes: Int = row[2]
            let files: Int = row[3]
            let isFolder = group.hasSuffix("/")
            return Finding(
                id: "generated:\(group)",
                detector: .generated,
                anchor: group,
                title: (group as NSString).lastPathComponent + (isFolder ? "/" : ""),
                location: group,
                project: row[1],
                count: nodes,
                unit: plural(nodes, "item"),
                note: "\(files.formatted()) \(plural(files, "file"))",
                removal: .hidePath(glob: isFolder ? group + "**" : group, note: group),
                path: group
            )
        }
    }

    private static func duplicates(_ db: Database, root: String) throws -> [Finding] {
        var suffixes: [String: Set<String>] = [:]
        var nodeCounts: [String: Int] = [:]
        let rows = try Row.fetchCursor(db, sql: """
            SELECT project, source_file, COUNT(*) FROM nodes
            WHERE hidden = 0 AND source_file != '' GROUP BY project, source_file
            """)
        while let row = try rows.next() {
            let project: String = row[0]
            let path: String = row[1]
            suffixes[project, default: []].insert(String(path.dropFirst(project.count + 1)))
            nodeCounts[project, default: 0] += row[2] as Int
        }

        let fileManager = FileManager.default
        func exists(_ project: String) -> Bool {
            fileManager.fileExists(atPath: SourcePath.absolute(project, root: root))
        }

        var results: [Finding] = []
        let projects = suffixes.keys.sorted()
        for (offset, first) in projects.enumerated() {
            for second in projects[(offset + 1)...] {
                guard let a = suffixes[first], let b = suffixes[second] else { continue }
                let shared = a.intersection(b).count
                guard shared >= 20, Double(shared) / Double(min(a.count, b.count)) >= 0.5 else { continue }

                // Hide whichever copy is gone from disk, otherwise the smaller one.
                let stale: String
                if !exists(first) && exists(second) {
                    stale = first
                } else if exists(first) && !exists(second) {
                    stale = second
                } else {
                    stale = a.count <= b.count ? first : second
                }
                let other = stale == first ? second : first
                let nodes = nodeCounts[stale] ?? 0
                results.append(Finding(
                    id: "duplicate:\(stale)",
                    detector: .duplicates,
                    anchor: stale,
                    title: stale,
                    location: "Also indexed as \(other)",
                    project: stale,
                    count: nodes,
                    unit: plural(nodes, "item"),
                    note: "\(shared.formatted()) shared files",
                    removal: .hidePath(glob: stale + "/**", note: "Duplicate of \(other)"),
                    path: stale + "/"
                ))
            }
        }
        return results
    }

    // MARK: - Details

    /// What a finding covers, for review before acting on it. Capped so a big one stays responsive.
    func details(for finding: Finding, limit: Int = 300) throws -> [FindingDetail] {
        try queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT source_file, COUNT(*) FROM nodes WHERE hidden = 0 AND \(Self.column(finding)) = ?
                GROUP BY source_file ORDER BY 2 DESC LIMIT ?
                """, arguments: [finding.anchor, limit]).map { row in
                let path: String = row[0]
                let nodes: Int = row[1]
                return FindingDetail(id: path, title: (path as NSString).lastPathComponent, subtitle: path, trailing: nodes.formatted())
            }
        }
    }

    /// The column that says which items a finding covers.
    static func column(_ finding: Finding) -> String {
        switch finding.detector {
        case .generated: return "noise_group"
        case .duplicates: return "project"
        }
    }
}
