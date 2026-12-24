import Foundation
import GRDB

/// A place in the drill-down, from every project to what's in one file.
enum SceneLevel: Hashable, Sendable {
    case projects
    case folders(project: String)
    case files(project: String, folder: String)
    case symbols(project: String, folder: String, path: String)

    /// The project someone went into, or nil on the whole map. A map with only one project opens
    /// inside it, which nobody picked, so that's nil too.
    static func project(openedIn path: [SceneLevel]) -> String? {
        guard path.first == .projects else { return nil }
        switch path.last {
        case nil, .projects: return nil
        case .folders(let project), .files(let project, _), .symbols(let project, _, _): return project
        }
    }
}

struct SceneNode: Codable, Equatable, Sendable {
    let id: String
    let label: String
    let value: Int
    let group: Int
    let ghost: Bool
    /// Rings view only: 0 is the centre, 1 its children, 2 their children.
    var ring: Int? = nil
    /// Rings view only: the ring-one node a ring-two node belongs to.
    var parent: String? = nil
    /// Areas view: where this item lives, such as `work` or `src/lib`.
    var area: String? = nil
    /// How many of this item's nodes are generated or vendored. Equal to `value` for a noise symbol.
    var noise: Int? = nil
    /// What `value` counts, such as "links", when it isn't nodes.
    var unit: String? = nil
}

struct SceneEdge: Codable, Equatable, Sendable {
    let source: String
    let target: String
    let weight: Int
    /// Rings view only: a parent-to-child line rather than a real link.
    var tree: Bool? = nil
}

/// Where a node sits in the drill-down, for jumping straight to it.
struct NodeLocation: Equatable, Sendable {
    let levels: [SceneLevel]
    let isHidden: Bool
}

/// Where a row of Browse is on the map: the levels to open, and what to point at in the last one.
struct MapPlace: Equatable, Sendable {
    let levels: [SceneLevel]
    /// Nil when the level itself is what was asked for.
    let target: String?
}

/// A legend entry. `slot` is a colour position, or -1 for the neutral colour.
struct SceneGroup: Codable, Equatable, Identifiable, Sendable {
    let id: Int
    let label: String
    let count: Int
    let slot: Int
}

struct GraphScene: Codable, Equatable, Sendable {
    /// Point marks stay colour-blind safe with three hues, so everything else is neutral.
    static let colourSlots = 3
    static let legendLimit = 12
    static let nodeLimit = 5_000
    /// Rings show this many children per item. A folder with 500 files would otherwise fill the view.
    static let ringChildLimit = 48
    /// Rings show this many items around the centre. Hundreds of files would shrink to specks.
    static let ringItemLimit = 72

    var nodes: [SceneNode]
    var edges: [SceneEdge]
    var groups: [SceneGroup]
    /// Nodes left out to stay under the limit.
    var omittedNodes: Int
    /// What the colours stand for, for the legend. Nil for a finding or an answer.
    var colouredBy: String? = nil

    /// The group that had this id in an earlier scene of the same place. Ids go by size, so a refresh
    /// can give a group another one.
    func group(_ id: Int?, from before: GraphScene?) -> Int? {
        before?.groups.first { $0.id == id }.flatMap { old in groups.first { $0.label == old.label }?.id }
    }

    /// What the map is showing, in words.
    func summary(at level: SceneLevel) -> String {
        let shown = nodes.filter { $0.ring == nil || $0.ring == 1 }.count
        let lines = edges.filter { $0.tree != true }.count
        let noun: String
        switch level {
        case .projects: noun = "project"
        case .folders: noun = "folder"
        case .files: noun = "file"
        case .symbols: noun = "item"
        }
        var text = "\(shown.formatted()) \(noun)\(shown == 1 ? "" : "s")"
        if lines > 0 { text += ", joined by \(lines.formatted()) \(lines == 1 ? "line" : "lines")" }
        text += "."
        if omittedNodes > 0 { text += " \(omittedNodes.formatted()) smaller \(omittedNodes == 1 ? "one isn't" : "ones aren't") drawn." }
        if case .symbols = level { return text }
        return text + (shown == 1 ? " Double-click to open it." : " Double-click one to open it.")
    }

    static let ringCenterID = "ring:center"
    private static let ringChildPrefix = "ring2\u{1F}"

    static func ringChildID(parent: String, child: String) -> String {
        ringChildPrefix + parent + "\u{1F}" + child
    }

    /// Splits a ring-two ID back into its ring-one parent and its own ID one level down.
    static func ringChild(_ id: String) -> (parent: String, child: String)? {
        guard id.hasPrefix(ringChildPrefix) else { return nil }
        let rest = id.dropFirst(ringChildPrefix.count)
        guard let separator = rest.firstIndex(of: "\u{1F}") else { return nil }
        return (String(rest[..<separator]), String(rest[rest.index(after: separator)...]))
    }
}

extension GraphIndex {
    /// The top of the drill-down. With a single project, that's its folders.
    func rootLevel() throws -> SceneLevel {
        let projects = try queue.read { try String.fetchAll($0, sql: "SELECT DISTINCT project FROM nodes") }
        return projects.count == 1 ? .folders(project: projects[0]) : .projects
    }

    /// The level reached by opening a node, or nil at the bottom.
    func childLevel(of level: SceneLevel, nodeID: String) -> SceneLevel? {
        switch level {
        case .projects:
            return .folders(project: nodeID)
        case .folders(let project):
            return .files(project: project, folder: nodeID)
        case .files(let project, let folder):
            return .symbols(project: project, folder: folder, path: nodeID)
        case .symbols:
            return nil
        }
    }

    func title(of level: SceneLevel) throws -> String {
        switch level {
        case .projects:
            return "Projects"
        case .folders(let project):
            return project
        case .files(_, let folder):
            return folder
        case .symbols(_, _, let path):
            return (path as NSString).lastPathComponent
        }
    }

    func scene(at level: SceneLevel, showHidden: Bool, nodeLimit: Int = GraphScene.nodeLimit) throws -> GraphScene {
        try queue.read { db in
            switch level {
            case .projects:
                return try Self.projectScene(db, scheme: source.scheme, showHidden: showHidden, nodeLimit: nodeLimit)
            case .folders(let project):
                return try Self.folderScene(db, project: project, showHidden: showHidden, nodeLimit: nodeLimit)
            case .files(let project, let folder):
                return try Self.fileScene(db, scheme: source.scheme, project: project, folder: folder, showHidden: showHidden, nodeLimit: nodeLimit)
            case .symbols(let project, _, let path):
                return try Self.symbolScene(db, project: project, path: path, showHidden: showHidden, nodeLimit: nodeLimit)
            }
        }
    }

    private struct Entry {
        let id: String
        let label: String
        let groupKey: String
        let groupLabel: String
        let value: Int
        let ghost: Bool
        var area: String? = nil
        var noise = 0
    }

    /// Source, target and weight.
    private typealias RawEdge = (String, String, Int)

    /// What files that sit in no folder are listed under.
    private static let topLevel = "Top level"

    /// The first two folders below the project, so `work/app/src/lib/a.ts` is `src/lib`.
    static func folderArea(of path: String, project: String) -> String {
        let relative = path.hasPrefix(project + "/") ? String(path.dropFirst(project.count + 1)) : path
        let folders = relative.split(separator: "/").dropLast()
        return folders.isEmpty ? topLevel : folders.prefix(2).joined(separator: "/")
    }

    /// The folder a file is really in, however deep, from its project.
    private static func ownFolder(of path: String, project: String, scheme: ProjectScheme) -> String {
        // A map of one repo has paths from the repo, with no project in front.
        let prefix = scheme.singleRepoName == project ? "" : project + "/"
        let folder = (String(path.dropFirst(prefix.count)) as NSString).deletingLastPathComponent
        return folder.isEmpty ? topLevel : folder
    }

    /// codegraph's word for a kind of item, as it's written on screen: `enum_member` is "Enum member".
    static func kindName(_ kind: String?) -> String {
        let words = (kind ?? "other").replacingOccurrences(of: "_", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// Ranks groups by size, assigns legend positions, and applies the node limit.
    private static func compose(_ entries: [Entry], edges: [RawEdge], colouredBy: String, nodeLimit: Int) -> GraphScene {
        var totals: [String: (label: String, value: Int)] = [:]
        for entry in entries {
            totals[entry.groupKey, default: (entry.groupLabel, 0)].value += entry.value
        }
        let ranked = totals.sorted {
            $0.value.value != $1.value.value ? $0.value.value > $1.value.value : $0.key < $1.key
        }
        let otherGroup = GraphScene.legendLimit
        var rankByKey: [String: Int] = [:]
        for (rank, element) in ranked.enumerated() {
            rankByKey[element.key] = min(rank, otherGroup)
        }

        var groups = ranked.prefix(GraphScene.legendLimit).enumerated().map { rank, element in
            SceneGroup(
                id: rank,
                label: element.value.label,
                count: element.value.value,
                slot: rank < GraphScene.colourSlots ? rank : -1
            )
        }
        if ranked.count > GraphScene.legendLimit {
            let rest = ranked.dropFirst(GraphScene.legendLimit)
            groups.append(SceneGroup(
                id: otherGroup,
                label: "\(rest.count) more",
                count: rest.reduce(0) { $0 + $1.value.value },
                slot: -1
            ))
        }

        let sorted = entries.sorted { $0.value != $1.value ? $0.value > $1.value : $0.id < $1.id }
        let kept = sorted.prefix(nodeLimit)
        let keptIDs = Set(kept.map(\.id))
        let nodes = kept.map {
            SceneNode(
                id: $0.id,
                label: $0.label,
                value: $0.value,
                group: rankByKey[$0.groupKey] ?? otherGroup,
                ghost: $0.ghost,
                area: $0.area,
                noise: $0.noise > 0 ? $0.noise : nil
            )
        }

        // A line on the map has no direction, so the links between two things are one line.
        var merged: [String: RawEdge] = [:]
        for (source, target, weight) in edges where source != target && keptIDs.contains(source) && keptIDs.contains(target) {
            let key = source < target ? "\(source)\u{1F}\(target)" : "\(target)\u{1F}\(source)"
            merged[key, default: (source, target, 0)].2 += weight
        }
        return GraphScene(
            nodes: nodes,
            // Always in the same order, so that two scenes of the same thing are equal.
            edges: merged.sorted { $0.key < $1.key }.map { SceneEdge(source: $1.0, target: $1.1, weight: $1.2) },
            groups: groups,
            omittedNodes: max(0, entries.count - nodes.count),
            colouredBy: "Coloured by \(colouredBy)"
        )
    }

    private static func entryRows(
        _ db: Database,
        keySQL: String,
        whereSQL: String = "1",
        arguments: StatementArguments = [],
        showHidden: Bool
    ) throws -> [(key: String, total: Int, visible: Int, noise: Int)] {
        try Row.fetchAll(db, sql: """
            SELECT \(keySQL), COUNT(*), SUM(hidden = 0), SUM(hidden = 0 AND noise_kind IS NOT NULL) FROM nodes WHERE \(whereSQL) GROUP BY 1
            """, arguments: arguments).compactMap { row in
            let visible: Int = row[2]
            guard showHidden || visible > 0 else { return nil }
            return (row[0] as String, row[1] as Int, visible, row[3] as Int)
        }
    }

    /// Each project is indexed on its own, so there are no links between them to draw.
    private static func projectScene(_ db: Database, scheme: ProjectScheme, showHidden: Bool, nodeLimit: Int) throws -> GraphScene {
        let rows = try entryRows(db, keySQL: "project", showHidden: showHidden)
        // Colour by area (the person's folder labels, or group folders) when there are at least
        // two. Otherwise each project is its own group.
        let groupsByOwner = Set(rows.map { scheme.area(ofProject: $0.key)?.name ?? "" }).count >= 2
        var purposes: [String: FolderPurpose] = [:]
        let entries = rows.map { row -> Entry in
            let area = scheme.area(ofProject: row.key)
            if let area { purposes[area.name] = area.purpose }
            return Entry(
                id: row.key,
                label: row.key,
                groupKey: groupsByOwner ? (area?.name ?? otherOwnerKey) : row.key,
                groupLabel: groupsByOwner ? (area?.name ?? "Other") : row.key,
                value: showHidden ? row.total : row.visible,
                ghost: row.visible == 0,
                area: area?.name ?? topLevel,
                noise: row.noise
            )
        }
        var scene = compose(entries, edges: [], colouredBy: groupsByOwner ? "area" : "project", nodeLimit: nodeLimit)
        if groupsByOwner { scene.groups = scene.groups.map { ownerColoured($0, purpose: purposes[$0.label]) } }
        return scene
    }

    private static let otherOwnerKey = "\u{1F}other"

    /// Each purpose keeps its colour whichever area is larger. Anything else is neutral.
    private static func ownerColoured(_ group: SceneGroup, purpose: FolderPurpose?) -> SceneGroup {
        SceneGroup(id: group.id, label: group.label, count: group.count, slot: purpose?.colorSlot ?? -1)
    }

    private static func folderScene(_ db: Database, project: String, showHidden: Bool, nodeLimit: Int) throws -> GraphScene {
        let entries = try entryRows(db, keySQL: "folder", whereSQL: "project = ?", arguments: [project], showHidden: showHidden).map { row in
            Entry(
                id: row.key,
                label: row.key,
                groupKey: row.key,
                groupLabel: row.key,
                value: showHidden ? row.total : row.visible,
                ghost: row.visible == 0,
                area: row.key.split(separator: "/").first.map(String.init),
                noise: row.noise
            )
        }
        let edges = try Row.fetchAll(db, sql: """
            SELECT a.folder, b.folder, COUNT(*) FROM edges e
            JOIN nodes a ON a.id = e.source JOIN nodes b ON b.id = e.target
            WHERE a.project = :project AND b.project = :project AND a.folder != b.folder
            AND (e.removed = 0 OR :all) GROUP BY 1, 2
            """, arguments: ["project": project, "all": showHidden]).map { ($0[0] as String, $0[1] as String, $0[2] as Int) }
        return compose(entries, edges: edges, colouredBy: "folder", nodeLimit: nodeLimit)
    }

    private static func fileScene(_ db: Database, scheme: ProjectScheme, project: String, folder: String, showHidden: Bool, nodeLimit: Int) throws -> GraphScene {
        let rows = try entryRows(db, keySQL: "source_file", whereSQL: "project = ? AND folder = ?", arguments: [project, folder], showHidden: showHidden)
        let entries = rows.map { row -> Entry in
            let own = ownFolder(of: row.key, project: project, scheme: scheme)
            return Entry(
                id: row.key,
                label: (row.key as NSString).lastPathComponent,
                groupKey: own,
                groupLabel: own,
                value: showHidden ? row.total : row.visible,
                ghost: row.visible == 0,
                area: own,
                noise: row.noise
            )
        }
        let edges = try Row.fetchAll(db, sql: """
            SELECT a.source_file, b.source_file, COUNT(*) FROM edges e
            JOIN nodes a ON a.id = e.source JOIN nodes b ON b.id = e.target
            WHERE a.project = :project AND b.project = :project AND a.folder = :folder AND b.folder = :folder
            AND a.source_file != b.source_file AND (e.removed = 0 OR :all) GROUP BY 1, 2
            """, arguments: ["project": project, "folder": folder, "all": showHidden]).map { ($0[0] as String, $0[1] as String, $0[2] as Int) }
        return compose(entries, edges: edges, colouredBy: "folder", nodeLimit: nodeLimit)
    }

    private static func symbolScene(_ db: Database, project: String, path: String, showHidden: Bool, nodeLimit: Int) throws -> GraphScene {
        let entries = try Row.fetchAll(db, sql: """
            SELECT id, label, degree, hidden, kind, noise_kind FROM nodes
            WHERE project = :project AND source_file = :path AND (hidden = 0 OR :all)
            """, arguments: ["project": project, "path": path, "all": showHidden]).map { row -> Entry in
            let kind = kindName(row[4])
            let value = max(row[2] as Int, 1)
            let noiseKind: String? = row[5]
            return Entry(
                id: row[0],
                label: row[1],
                groupKey: kind,
                groupLabel: kind,
                value: value,
                ghost: (row[3] as Int) != 0,
                area: kind,
                noise: noiseKind == nil ? 0 : value
            )
        }
        let edges = try Row.fetchAll(db, sql: """
            SELECT e.source, e.target, COUNT(*) FROM edges e
            JOIN nodes a ON a.id = e.source JOIN nodes b ON b.id = e.target
            WHERE a.project = :project AND b.project = :project AND a.source_file = :path AND b.source_file = :path
            AND (e.removed = 0 OR :all) GROUP BY 1, 2
            """, arguments: ["project": project, "path": path, "all": showHidden]).map { ($0[0] as String, $0[1] as String, $0[2] as Int) }
        return compose(entries, edges: edges, colouredBy: "kind", nodeLimit: nodeLimit)
    }
}

// MARK: - Rings

private struct RingChild {
    let parent: String
    let child: String
    let label: String
    let value: Int
    let ghost: Bool
}

extension GraphIndex {
    /// The current level's items around a centre, with each item's own children on an outer ring.
    func ringScene(at level: SceneLevel, showHidden: Bool, nodeLimit: Int = GraphScene.nodeLimit) throws -> GraphScene {
        var scene = try self.scene(at: level, showHidden: showHidden, nodeLimit: max(1, min(nodeLimit - 1, GraphScene.ringItemLimit)))
        let centreTitle = try title(of: level)
        let children = try queue.read { db in try Self.ringChildren(db, of: level, showHidden: showHidden) }

        let groupByParent = Dictionary(uniqueKeysWithValues: scene.nodes.map { ($0.id, $0.group) })
        let eligible = children
            .filter { groupByParent[$0.parent] != nil }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.child < $1.child }
        var shownPerParent: [String: Int] = [:]
        let largest = eligible.filter { child in
            shownPerParent[child.parent, default: 0] += 1
            return shownPerParent[child.parent, default: 0] <= GraphScene.ringChildLimit
        }
        let budget = max(0, nodeLimit - scene.nodes.count - 1)
        let kept = largest.prefix(budget)

        // The centre's group is outside the legend, so it draws in the neutral colour.
        var nodes = [SceneNode(
            id: GraphScene.ringCenterID,
            label: centreTitle,
            value: scene.nodes.reduce(0) { $0 + $1.value },
            group: -1,
            ghost: false,
            ring: 0,
            noise: { let total = scene.nodes.reduce(0) { $0 + ($1.noise ?? 0) }; return total > 0 ? total : nil }()
        )]
        nodes += scene.nodes.map { node in
            var ringed = node
            ringed.ring = 1
            return ringed
        }
        var edges = scene.edges
        edges += scene.nodes.map { SceneEdge(source: GraphScene.ringCenterID, target: $0.id, weight: 1, tree: true) }
        for child in kept {
            let id = GraphScene.ringChildID(parent: child.parent, child: child.child)
            nodes.append(SceneNode(
                id: id,
                label: child.label,
                value: child.value,
                group: groupByParent[child.parent] ?? -1,
                ghost: child.ghost,
                ring: 2,
                parent: child.parent
            ))
            edges.append(SceneEdge(source: child.parent, target: id, weight: 1, tree: true))
        }

        scene.nodes = nodes
        scene.edges = edges
        scene.omittedNodes += eligible.count - kept.count
        return scene
    }

    private static func ringChildren(_ db: Database, of level: SceneLevel, showHidden: Bool) throws -> [RingChild] {
        func counted(_ sql: String, _ arguments: StatementArguments, label: (String) -> String) throws -> [RingChild] {
            try Row.fetchAll(db, sql: sql, arguments: arguments).compactMap { row in
                let child: String = row[1], total: Int = row[2], visible: Int = row[3]
                guard showHidden || visible > 0 else { return nil }
                return RingChild(parent: row[0], child: child, label: label(child), value: showHidden ? total : visible, ghost: visible == 0)
            }
        }

        switch level {
        case .projects:
            return try counted("SELECT project, folder, COUNT(*), SUM(hidden = 0) FROM nodes GROUP BY 1, 2", []) { $0 }
        case .folders(let project):
            return try counted("SELECT folder, source_file, COUNT(*), SUM(hidden = 0) FROM nodes WHERE project = ? GROUP BY 1, 2", [project]) {
                ($0 as NSString).lastPathComponent
            }
        case .files(let project, let folder):
            return try Row.fetchAll(db, sql: """
                SELECT source_file, id, label, degree, hidden FROM nodes
                WHERE project = ? AND folder = ? AND (hidden = 0 OR ?)
                """, arguments: [project, folder, showHidden]).map { row in
                RingChild(parent: row[0], child: row[1], label: row[2], value: max(row[3] as Int, 1), ghost: (row[4] as Int) != 0)
            }
        case .symbols:
            return []
        }
    }

    /// The levels from the top of the drill-down to a symbol, or nil for one that isn't in the index.
    func location(ofNode id: String) throws -> NodeLocation? {
        guard let row = try queue.read({ db in
            try Row.fetchOne(db, sql: "SELECT project, folder, source_file, hidden FROM nodes WHERE id = ?", arguments: [id])
        }) else { return nil }
        let project: String = row[0], folder: String = row[1]
        let above: [SceneLevel] = try rootLevel() == .projects ? [.projects] : []
        return NodeLocation(
            levels: above + [.folders(project: project), .files(project: project, folder: folder), .symbols(project: project, folder: folder, path: row[2])],
            isHidden: (row[3] as Int) != 0
        )
    }
}
