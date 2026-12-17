import Foundation
import GRDB

// Reads what's left of a graphify graph, for one thing only: cleanup decisions name items by
// graphify's ids, and those have to be found again in the new index.

/// An item as graphify had it.
struct OldItem: Equatable, Sendable {
    /// From the graph's root, or empty for something with no file, such as a type from a library.
    var path: String
    /// As graphify wrote it, such as `.add()`.
    var label: String

    /// `add` for `.add()`.
    var name: String {
        var name = label
        if name.hasSuffix("()") { name.removeLast(2) }
        return name.hasPrefix(".") ? String(name.dropFirst()) : name
    }
}

enum OldGraph {
    /// The items of a `graph.json`, by id.
    static func items(in graph: URL) throws -> [String: OldItem] {
        struct Node: Decodable {
            var id: String
            var label: String?
            var source_file: String?
        }
        /// A node that can't be read is left out, without losing the rest.
        struct Entry: Decodable {
            var node: Node?
            init(from decoder: Decoder) { node = try? Node(from: decoder) }
        }
        struct Graph: Decodable { var nodes: [Entry] }
        let nodes = try JSONDecoder().decode(Graph.self, from: Data(contentsOf: graph, options: .mappedIfSafe)).nodes.compactMap(\.node)
        return Dictionary(nodes.map { ($0.id, OldItem(path: $0.source_file ?? "", label: $0.label ?? "")) }, uniquingKeysWith: { first, _ in first })
    }
}

/// The cleanup decisions in force, as the new index needs them.
struct CarriedDecisions: Equatable, Sendable {
    /// Lines for the log: each takes an old decision back, then makes it again for the new index.
    var add: [CurationEntry] = []
    /// What couldn't be carried, in words.
    var lost: [String] = []
    /// Decisions about things the new index doesn't have, in words.
    var notNeeded: [String] = []
    /// How many are in force after it, the ones that already fitted included.
    var carried = 0

    static func carry(_ log: CurationLog, old: [String: OldItem], index: GraphIndex, now: Date) throws -> CarriedDecisions {
        let finder = try ItemFinder(old: old, index: index)
        var result = CarriedDecisions()
        var changed: [(old: CurationEntry, new: CurationEntry)] = []
        for entry in RuleSet(entries: log.entries).active {
            switch try outcome(of: entry, finder) {
            case .fits: result.carried += 1
            case .becomes(let new):
                result.carried += 1
                changed.append((entry, new))
            case .lost(let why): result.lost.append(why)
            case .notNeeded(let why): result.notNeeded.append(why)
            }
        }
        result.add = log.replacements(changed, at: now)
        return result
    }

    private enum Outcome {
        case fits
        case becomes(CurationEntry)
        case lost(String)
        case notNeeded(String)
    }

    private static func outcome(of entry: CurationEntry, _ finder: ItemFinder) throws -> Outcome {
        func named(_ fallback: String?) -> String { OldItem(path: "", label: entry.note.flatMap { $0.isEmpty ? nil : $0 } ?? fallback ?? "").name }
        switch entry.op {
        case CurationEntry.Op.hideNode:
            let decision = "Hide \"\(named(entry.node))\""
            switch try finder.find(entry.node ?? "") {
            case .already: return .fits
            case .found(let id):
                var new = entry
                new.node = id
                return .becomes(new)
            case .noFile: return .notNeeded("\(decision): things without a file aren't in the new index")
            case .unknown: return .lost("\(decision): the old graph doesn't have it, so there's no file to find it by")
            case .notThere(let item): return .lost("\(decision) in \(item.path): that item isn't in the new index")
            case .notIndexed(let item, let project): return .lost("\(decision) in \(item.path): \(project) isn't indexed")
            case .several(let item, let count): return .lost("\(decision) in \(item.path): \(count) items there have that name")
            }
        case CurationEntry.Op.hideConfigLabel:
            return .notNeeded("Hide the config key \"\(entry.label ?? "")\": config files aren't in the new index")
        case CurationEntry.Op.rejectEdges:
            return .notNeeded("Reject links between projects on \"\(named(entry.target))\": the new index has none")
        case CurationEntry.Op.rejectEdge:
            return try outcome(ofLink: entry, finder)
        case CurationEntry.Op.keep:
            let kind = entry.finding?.prefix { $0 != ":" } ?? ""
            return ["cross", "label", "missing", "isolated", "nosource"].contains(kind)
                ? .notNeeded("Keep \"\(named(entry.finding))\": Graph health no longer checks for that") : .fits
        default:
            // A path says the same in both.
            return .fits
        }
    }

    private static func outcome(ofLink entry: CurationEntry, _ finder: ItemFinder) throws -> Outcome {
        let source = try finder.find(entry.source ?? ""), target = try finder.find(entry.target ?? "")
        if case .already = source, case .already = target { return .fits }
        let decision = "Reject the link \"\(entry.note.flatMap { $0.isEmpty ? nil : $0 } ?? "\(entry.source ?? "") to \(entry.target ?? "")")\""
        if let one = finder.project(of: entry.source), let other = finder.project(of: entry.target), one != other {
            return .notNeeded("\(decision): the new index has no links between projects")
        }
        var ends: [String] = []
        for end in [source, target] {
            switch end {
            case .found(let id): ends.append(id)
            case .already(let id): ends.append(id)
            case .noFile: return .notNeeded("\(decision): things without a file aren't in the new index")
            case .unknown: return .lost("\(decision): the old graph doesn't have both ends, so there's no file to find them by")
            case .notThere(let item): return .lost("\(decision): \"\(item.name)\" in \(item.path) isn't in the new index")
            case .notIndexed(_, let project): return .lost("\(decision): \(project) isn't indexed")
            case .several(let item, let count): return .lost("\(decision): \(count) items in \(item.path) are called \"\(item.name)\"")
            }
        }
        let links = try finder.relations(between: ends[0], and: ends[1])
        guard !links.isEmpty else { return .notNeeded("\(decision): the new index has no link between them") }
        // graphify's words for what codegraph calls something else.
        let renamed = ["imports_from": "imports", "re_exports": "exports", "inherits": "extends", "method": "contains", "indirect_call": "calls"]
        let relation = entry.relation ?? ""
        guard let same = [relation, renamed[relation] ?? relation].first(where: links.contains) else {
            return .lost("\(decision): the new index has another kind of link between them, \(links.sorted().joined(separator: " and "))")
        }
        var new = entry
        new.source = ends[0]
        new.target = ends[1]
        new.relation = same
        return .becomes(new)
    }
}

/// Finds graphify's items in the new index, by file and name.
private struct ItemFinder {
    enum Place {
        case found(String)
        /// The id is one of the new index's, as in a log that has been carried before.
        case already(String)
        case noFile
        case unknown
        case notThere(OldItem)
        case notIndexed(OldItem, String)
        case several(OldItem, Int)
    }

    private let old: [String: OldItem]
    private let index: GraphIndex
    private let indexed: Set<String>

    init(old: [String: OldItem], index: GraphIndex) throws {
        self.old = old
        self.index = index
        indexed = Set(try index.projectStatuses().filter { $0.indexedAt != nil }.map(\.project))
    }

    func find(_ id: String) throws -> Place {
        guard let item = old[id] else { return try has(id) ? .already(id) : .unknown }
        guard !item.path.isEmpty else { return .noFile }
        var matches: [String] = []
        for path in paths(item.path) where matches.isEmpty { matches = try ids(named: item.name, in: path) }
        if matches.count == 1 { return .found(matches[0]) }
        if matches.count > 1 { return .several(item, matches.count) }
        let project = project(of: id) ?? ""
        return indexed.contains(project) ? .notThere(item) : .notIndexed(item, project)
    }

    /// The project an old item was in, or nil for one with no file.
    func project(of id: String?) -> String? {
        guard let item = id.flatMap({ old[$0] }), let path = paths(item.path).first else { return nil }
        return index.source.scheme.project(of: path)
    }

    func relations(between one: String, and other: String) throws -> Set<String> {
        try index.queue.read { db in
            try String.fetchSet(db, sql: "SELECT relation FROM edges WHERE (source = :one AND target = :other) OR (source = :other AND target = :one)", arguments: ["one": one, "other": other])
        }
    }

    private func has(_ id: String) throws -> Bool {
        try index.queue.read { try Bool.fetchOne($0, sql: "SELECT EXISTS(SELECT 1 FROM nodes WHERE id = ?)", arguments: [id]) } ?? false
    }

    private func ids(named name: String, in path: String) throws -> [String] {
        try index.queue.read { try String.fetchAll($0, sql: "SELECT id FROM nodes WHERE source_file = ? AND label = ?", arguments: [path, name]) }
    }

    /// An old path as the new index may have it: from the graph's root. graphify could write one from
    /// the top of the disk and, in a single repo's graph, from a folder above the repo.
    private func paths(_ path: String) -> [String] {
        guard !path.isEmpty else { return [] }
        var inside = path
        if path.hasPrefix("/") {
            let root = index.source.rootPath
            guard let top = [root, WorkflowServing.realPath(root)].first(where: { path.hasPrefix($0 + "/") }) else { return [path] }
            inside = String(path.dropFirst(top.count + 1))
        }
        let parts = inside.split(separator: "/").map(String.init)
        guard let repo = index.source.scheme.singleRepoName, let place = parts.dropLast().firstIndex(of: repo) else { return [inside] }
        return [inside, parts[(place + 1)...].joined(separator: "/")]
    }
}
