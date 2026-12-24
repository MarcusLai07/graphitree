import Foundation

// Arrange: which area each project sits in, which projects are left out of the graph, and how areas
// group into graphs, each with its own backup. Everything starts from the main-folder labels, so
// nothing changes until the person moves something.
//
// Saved in two files. `folders.json` keeps the labels, areas made in Arrange and per-project
// placements, because the map reads them. `graphs.json` keeps the graphs and their backups.

/// An area the person made in Arrange. Areas that come from labels are never saved here.
struct ArrangedArea: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var purpose: FolderPurpose
}

/// Where one project goes, when it isn't where its main folder's label puts it.
enum Placement: Hashable, Sendable {
    case area(String)
    /// `from` is the area it was in before that, which goes on saying whose it is. Nil when nobody
    /// knows, as for what was left out before 0.12.
    case leftOut(reason: String, from: String? = nil)

    var areaID: String? {
        if case .area(let id) = self { return id }
        return nil
    }

    var isLeftOut: Bool { areaID == nil }

    /// The area a project was in when it was left out.
    var leftOutFrom: String? {
        if case .leftOut(_, let from) = self { return from }
        return nil
    }

    /// The same in another area.
    func moved(to id: String) -> Placement {
        switch self {
        case .area: .area(id)
        case .leftOut(let reason, _): .leftOut(reason: reason, from: id)
        }
    }
}

extension Placement: Codable {
    /// Saved as an area's id, or as why it's left out and the area it was in. Before 0.12 that was one
    /// string, `left-out:` and the reason.
    private struct LeftOutPlace: Codable {
        var leftOut: String
        var from: String
    }
    private static let leftOutPrefix = "left-out:"

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let place = try? container.decode(LeftOutPlace.self) {
            self = .leftOut(reason: place.leftOut, from: place.from)
            return
        }
        let text = try container.decode(String.self)
        self = text.hasPrefix(Self.leftOutPrefix) ? .leftOut(reason: String(text.dropFirst(Self.leftOutPrefix.count))) : .area(text)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .area(let id): try container.encode(id)
        case .leftOut(let reason, let from?): try container.encode(LeftOutPlace(leftOut: reason, from: from))
        case .leftOut(let reason, nil): try container.encode(Self.leftOutPrefix + reason)
        }
    }
}

/// An area as Arrange shows it: from labels, or made by the person.
struct AreaInfo: Hashable, Identifiable, Sendable {
    let id: String
    var name: String
    var purpose: FolderPurpose
    /// The main folders whose label gives this area. Empty for an area made in Arrange.
    var labelPaths: [String]

    var isMade: Bool { labelPaths.isEmpty }
}

// MARK: - Graphs and their backups

/// How one graph is backed up.
struct BackupPlan: Codable, Hashable, Sendable {
    enum Destination: String, Codable, CaseIterable, Sendable {
        case github, local, none
    }

    enum When: String, Codable, CaseIterable, Sendable {
        case rebuild, daily, manual
    }

    var destination: Destination = .none
    /// The GitHub login it pushes as.
    var login: String?
    /// The repo's name under that login.
    var repo = ""
    var when: When = .manual
    /// The main folders and made areas whose notes go in it, and `NotesBackup.general`. None until you
    /// tick one.
    var notesFrom: [String] = []

    init(destination: Destination = .none, login: String? = nil, repo: String = "", when: When = .manual, notesFrom: [String] = []) {
        self.destination = destination
        self.login = login
        self.repo = repo
        self.when = when
        self.notesFrom = notesFrom
    }

    private enum CodingKeys: String, CodingKey {
        case destination, login, repo, when, notesFrom
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(destination, forKey: .destination)
        try container.encodeIfPresent(login, forKey: .login)
        try container.encode(repo, forKey: .repo)
        try container.encode(when, forKey: .when)
        if !notesFrom.isEmpty { try container.encode(notesFrom, forKey: .notesFrom) }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        destination = try container.decodeIfPresent(Destination.self, forKey: .destination) ?? .none
        login = try container.decodeIfPresent(String.self, forKey: .login)
        repo = try container.decodeIfPresent(String.self, forKey: .repo) ?? ""
        when = try container.decodeIfPresent(When.self, forKey: .when) ?? .manual
        notesFrom = try container.decodeIfPresent([String].self, forKey: .notesFrom) ?? []
    }
}

/// One graph: the areas it holds and where its backup goes. Separate graphs share the one index, so
/// splitting indexes nothing again.
struct GraphPlan: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var areaIDs: [String]
    var backup = BackupPlan()
    /// Takes what belongs to no graph by its folder. Exactly one graph is home.
    var isHome = false

    init(id: String, name: String, areaIDs: [String], backup: BackupPlan = BackupPlan(), isHome: Bool = false) {
        self.id = id
        self.name = name
        self.areaIDs = areaIDs
        self.backup = backup
        self.isHome = isHome
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, areaIDs, backup, isHome
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        areaIDs = try container.decodeIfPresent([String].self, forKey: .areaIDs) ?? []
        backup = try container.decodeIfPresent(BackupPlan.self, forKey: .backup) ?? BackupPlan()
        isHome = try container.decodeIfPresent(Bool.self, forKey: .isHome) ?? false
    }

    /// `personal` for "Personal", `machine-wide` for "Machine-wide".
    var slug: String { Self.slug(name) }

    static func slug(_ name: String) -> String {
        let lowered = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let joined = String(lowered).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return joined.isEmpty ? "graph" : joined
    }

    /// A backup repo name for a graph, such as `personal-kb`.
    static func suggestedRepo(for name: String) -> String { slug(name) + "-kb" }
}

/// `graphs.json`, next to `folders.json`.
enum GraphPlans {
    static let fileName = "graphs.json"
    static let defaultName = "Machine-wide"

    /// What's written now lists every main folder that's in a graph. Version 1, from before 0.12, lists
    /// only the first of those that share an area.
    static let version = 2

    private struct File: Codable {
        var version = GraphPlans.version
        var graphs: [GraphPlan]
    }

    static func load(from outDirectory: URL) -> [GraphPlan]? {
        guard let data = try? Data(contentsOf: outDirectory.appendingPathComponent(fileName)),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        return file.version < version ? byName(file.graphs, FolderFile.load(from: outDirectory)?.folders ?? []) : file.graphs
    }

    static func stopIfUnreadable(in outDirectory: URL) throws {
        try DataFolder.stopIfUnreadable(fileName, in: outDirectory) { try JSONDecoder().decode(File.self, from: $0) }
    }

    static func save(_ graphs: [GraphPlan], to outDirectory: URL) throws {
        try stopIfUnreadable(in: outDirectory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: outDirectory, withIntermediateDirectories: true)
        try encoder.encode(File(graphs: graphs)).write(to: outDirectory.appendingPathComponent(fileName), options: .atomic)
    }

    /// With a number behind a name that a graph before it has. Two with one name would be backed up to the
    /// same place, and so would two that only differ in signs or capitals.
    static func uniquelyNamed(_ graphs: [GraphPlan]) -> [GraphPlan] {
        var names = Set<String>()
        return graphs.map { graph in
            var graph = graph
            let base = graph.name.trimmingCharacters(in: .whitespaces).isEmpty ? "Graph" : graph.name
            var counter = 2
            graph.name = base
            while !names.insert(GraphPlan.slug(graph.name)).inserted {
                graph.name = "\(base) \(counter)"
                counter += 1
            }
            return graph
        }
    }

    /// Every area in exactly one graph, no empty graphs (but always one), names unique, one home.
    /// New areas join the first graph.
    static func resolved(_ graphs: [GraphPlan], areaIDs: [String]) -> [GraphPlan] {
        let known = Set(areaIDs)
        var seen = Set<String>()
        var result: [GraphPlan] = graphs.map { graph in
            var graph = graph
            graph.areaIDs = graph.areaIDs.filter { known.contains($0) && seen.insert($0).inserted }
            return graph
        }
        let missing = areaIDs.filter { !seen.contains($0) }
        if result.isEmpty {
            result = [GraphPlan(id: "machine-wide", name: defaultName, areaIDs: [])]
        }
        result[0].areaIDs += missing
        if result.count > 1 { result.removeAll { $0.areaIDs.isEmpty } }
        if result.isEmpty { result = [GraphPlan(id: "machine-wide", name: defaultName, areaIDs: [])] }
        result = uniquelyNamed(result)
        if result.filter(\.isHome).count != 1 {
            let home = result.firstIndex(where: \.isHome) ?? 0
            for index in result.indices { result[index].isHome = index == home }
        }
        return result
    }
}

// MARK: - The arrangement

/// One project as Arrange shows it.
struct ArrangeProject: Hashable, Identifiable, Sendable {
    /// Relative to the root, such as `personal/odyssey` or `demo-app`.
    let path: String
    var nodes = 0
    var remote: String?
    /// Nil when there's no git identity to check against, or it isn't a repo.
    var hasOwnCommits: Bool?
    /// The main repo, when this is a git worktree of it.
    var worktreeOf: String?
    var isRepo = false

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var mainFolder: String { String(path.split(separator: "/").first ?? Substring(path)) }
}

/// The whole arrangement, as saved plus what's on disk. Value type, so a draft can be undone by
/// keeping copies.
struct Arrangement: Equatable, Sendable {
    var labels: [FolderLabel]
    /// The person's labels. Compared field by field, so renaming one counts as a change.
    var kinds: [FolderPurpose] {
        get { kindList.all }
        set { kindList.all = newValue }
    }
    private var kindList = KindList(all: FolderPurpose.defaults)

    private struct KindList: Equatable, Sendable {
        var all: [FolderPurpose]
        static func == (lhs: KindList, rhs: KindList) -> Bool { lhs.all.isSame(as: rhs.all) }
    }
    var arrangedAreas: [ArrangedArea] = []
    /// Set when One Graph was chosen, which takes along the folders that aren't here now. Moving the
    /// last area that's shown to another graph leaves one too, and doesn't.
    private(set) var isOneGraph = false
    /// The graphs as they were saved, when it was opened.
    var saved: [GraphPlan]
    var placement: [String: Placement] = [:]
    var graphs: [GraphPlan] = []
    /// What's on disk now. Not saved.
    var projects: [ArrangeProject] = []

    init(labels: [FolderLabel], arrangedAreas: [ArrangedArea] = [], placement: [String: Placement] = [:], graphs: [GraphPlan] = [], projects: [ArrangeProject] = [], saved: [GraphPlan]? = nil) {
        self.labels = labels
        self.arrangedAreas = arrangedAreas
        self.placement = placement
        self.graphs = graphs
        self.projects = projects
        self.saved = saved ?? graphs
        normalise(isOpening: true)
    }

    /// `leftOut` is the whole list, so that what was left out on the map, in Build or in Tidy Up
    /// shows as left out here too, wherever it was before.
    init(map: FolderMap, labels: [FolderLabel]? = nil, graphs: [GraphPlan]?, projects: [ArrangeProject] = [], leftOut: LeftOut = LeftOut(lines: [])) {
        var labels = labels ?? map.folders, placement = map.placement
        for index in labels.indices where leftOut.names(labels[index].path) { labels[index].isIncluded = false }
        let mainFolders = Set(labels.map(\.path))
        for project in projects where leftOut.names(project.path) && !mainFolders.contains(project.path) {
            placement[project.path] = Self.leftOut(project, from: placement[project.path])
        }
        self.init(labels: labels, arrangedAreas: map.arrangedAreas, placement: placement, graphs: graphs ?? [], projects: projects)
        kinds = map.kinds
    }

    /// The place of a project that's on the list of what's left out, where `place` is the saved one. A
    /// worktree is left out anyway, and is its repo's.
    static func leftOut(_ project: ArrangeProject, from place: Placement?) -> Placement? {
        if place?.isLeftOut == true || (place == nil && project.worktreeOf != nil) { return place }
        return .leftOut(reason: "Left out", from: place?.areaID ?? project.mainFolder)
    }

    /// What `folders.json` holds.
    var folderMap: FolderMap { FolderMap(folders: labels, arrangedAreas: arrangedAreas, placement: placement, kinds: kinds) }

    // MARK: Areas

    /// Areas that come from labels. Included folders whose labels give the same area name share
    /// one area, named after the first, the way the map has always grouped them. Those that are saved
    /// in different graphs don't: a label doesn't put a folder in another graph. One that's in none is
    /// with the others when those are all in one graph.
    var labelAreas: [AreaInfo] {
        let included = labels.filter(\.isIncluded)
        let saved = Dictionary(grouping: included) { $0.areaName.lowercased() }.mapValues { Set($0.compactMap { savedGraph(of: $0.path) }) }
        var areas: [(graph: String?, info: AreaInfo)] = []
        for label in included {
            let name = label.areaName.lowercased(), others = saved[name] ?? []
            let graph = savedGraph(of: label.path) ?? (others.count == 1 ? others.first : nil)
            if let index = areas.firstIndex(where: { $0.info.name.lowercased() == name && $0.graph == graph }) {
                areas[index].info.labelPaths.append(label.path)
            } else {
                areas.append((graph, AreaInfo(id: label.path, name: label.areaName, purpose: label.purpose, labelPaths: [label.path])))
            }
        }
        // Called after its first folder that's in a graph, so that what's placed in it is that graph's too.
        return areas.map { area in
            let info = area.info, own = info.labelPaths.first { savedGraph(of: $0) != nil }
            return AreaInfo(id: own ?? info.id, name: info.name, purpose: info.purpose, labelPaths: info.labelPaths)
        }
    }

    /// The graphs with the area of each main folder that's in them. An area is in the graph of its folders
    /// that are saved in one: a folder that's in none goes with them, and never takes them along. One that
    /// wasn't shown, because it was switched off or had nothing in it, is still in the graph it's saved in.
    private var graphsByArea: [GraphPlan] {
        var seen = Set<String>()
        var result = graphs.map { graph in
            var graph = graph
            graph.areaIDs = graph.areaIDs.compactMap { id in
                guard let area = area(id) else { return id }
                let own = area.labelPaths.filter { savedGraph(of: $0) != nil }
                return own.isEmpty || own.contains(id) ? area.id : nil
            }.filter { seen.insert($0).inserted }
            return graph
        }
        for area in labelAreas where !isOneGraph && !seen.contains(area.id) {
            guard var graph = saved.first(where: { $0.areaIDs.contains(area.id) }) else { continue }
            if let index = result.firstIndex(where: { $0.id == graph.id }) {
                result[index].areaIDs.append(area.id)
            } else {
                // One that had nothing to show.
                graph.areaIDs = [area.id]
                result.append(graph)
            }
        }
        return result
    }

    /// The same with each of an area's main folders, in place of the area.
    private var graphsByFolder: [GraphPlan] {
        graphsByArea.map { graph in
            var graph = graph
            graph.areaIDs = graph.areaIDs.flatMap { id in area(id).map { $0.isMade ? [id] : $0.labelPaths } ?? [id] }
            return graph
        }
    }

    /// The graphs to save after a change or a move. `before` is what it was made from, and `saved` and
    /// `labels` are what's in the files. `renamed` gives a main folder's name after a move, and `unplaced`
    /// is what came with it that's in no graph, and is only shown in one.
    func graphsToSave(from before: Arrangement, saved: [GraphPlan]?, labels: [FolderLabel], unplaced: Set<String> = [], renamed: (String) -> String = { $0 }) -> [GraphPlan] {
        func renaming(_ graphs: [GraphPlan]) -> [GraphPlan] {
            graphs.map { graph in
                var graph = graph
                graph.areaIDs = graph.areaIDs.map(renamed)
                return graph
            }
        }
        var draft = graphsByFolder
        var shown = renaming(before.graphsByFolder)
        let saved = saved.map(renaming)
        if !isOneGraph, saved?.count ?? 0 > 1 {
            // A folder that's in no graph is put in one by moving its area, or by a label that puts it with
            // folders that are in one. Otherwise it's just shown elsewhere: when only another folder's label
            // changed, or when the area it's shown in has a new name.
            let listed = Set((saved ?? []).flatMap(\.areaIDs))
            for label in self.labels where label.isIncluded && !listed.contains(label.path) && savedGraph(of: label.path) == nil {
                guard let old = before.labels.first(where: { renamed($0.path) == label.path }), let now = area(label.path)?.labelPaths else { continue }
                let was = before.area(old.path)?.labelPaths.map(renamed) ?? []
                // It wasn't shown when nothing was in it.
                guard was != now || !shown.contains(where: { $0.areaIDs.contains(label.path) }) else { continue }
                let isRelabelled = !old.isIncluded || old.areaName.lowercased() != label.areaName.lowercased()
                if isRelabelled, now.contains(where: listed.contains), !was.contains(where: { listed.contains($0) && now.contains($0) }) {
                    for index in shown.indices { shown[index].areaIDs.removeAll { $0 == label.path } }
                } else {
                    for index in draft.indices { draft[index].areaIDs.removeAll { $0 == label.path } }
                }
            }
            for index in draft.indices { draft[index].areaIDs.removeAll(where: unplaced.contains) }
        }
        // An area that was removed, and a main folder that moved into another. A new folder with its name
        // isn't in that graph. It's kept while a place goes by it.
        let named = Set(placement.values.compactMap { $0.areaID ?? $0.leftOutFrom })
        let gone = Set(before.arrangedAreas.map(\.id) + before.labels.map { renamed($0.path) }).subtracting(arrangedAreas.map(\.id) + self.labels.map(\.path)).subtracting(named)
        // The folders of an area that aren't here now go where the ones that are go. One that's switched off
        // doesn't: it isn't shown in the area, so nobody would know.
        let here = Set(before.labels.map(\.path)), labels = labels.filter(\.isIncluded)
        for graph in saved ?? [] {
            for label in labels where graph.areaIDs.contains(renamed(label.path)) && !here.contains(label.path) {
                let folder = renamed(label.path)
                let same = labels.filter { $0.areaName.lowercased() == label.areaName.lowercased() }.map { renamed($0.path) }.filter(graph.areaIDs.contains)
                guard let first = same.first(where: { folder in shown.contains { $0.areaIDs.contains(folder) } }) else { continue }
                for index in draft.indices where draft[index].areaIDs.contains(first) { draft[index].areaIDs.append(folder) }
            }
        }
        return GraphPlans.saving(draft, shown: shown, saved: saved, gone: gone, joined: isOneGraph)
    }

    /// The graph a main folder was saved in, or nil when nobody put it in one.
    func savedGraph(of folder: String) -> String? { saved.first { $0.areaIDs.contains(folder) }?.id }

    var allAreas: [AreaInfo] {
        labelAreas + arrangedAreas.map { AreaInfo(id: $0.id, name: $0.name, purpose: $0.purpose, labelPaths: []) }
    }

    /// Areas worth showing: those holding a project or that one was left out of, plus areas made in
    /// Arrange even when empty. Without the second, a graph would go when its last project is left out,
    /// and what you decided about it would be nobody's.
    var areas: [AreaInfo] {
        let used = Set(projects.compactMap { placement(of: $0.path).areaID ?? areaBehind($0.path)?.id })
        return allAreas.filter { used.contains($0.id) || $0.isMade }
    }

    /// An area by its id, or by any of its main folders, because it's called after the first of those
    /// and a new one can sort before it.
    func area(_ id: String) -> AreaInfo? { allAreas.first { $0.id == id } ?? labelAreas.first { $0.labelPaths.contains(id) } }

    /// Whether a project was left out of an area, which then goes on saying whose it is.
    func hasLeftOut(_ id: String) -> Bool { placement.keys.contains { areaBehind($0)?.id == id } }

    /// The area that was saved for a project that's left out, by itself or with its main folder.
    private func areaBehind(_ path: String) -> AreaInfo? {
        guard let saved = placement[path], placement(of: path).isLeftOut else { return nil }
        return (saved.areaID ?? saved.leftOutFrom).flatMap(area)
    }

    func project(_ path: String) -> ArrangeProject? { projects.first { $0.path == path } }

    // MARK: Placement

    private func label(of project: String) -> FolderLabel? {
        let top = String(project.split(separator: "/").first ?? Substring(project))
        return labels.first { $0.path == top }
    }

    /// Where a project goes when nothing has been dragged: its main folder's area, or left out when
    /// that folder is, or when it's a worktree of another repo.
    func defaultPlacement(of path: String) -> Placement {
        guard let label = label(of: path) else { return .leftOut(reason: "Not labelled") }
        guard label.isIncluded else { return .leftOut(reason: label.purpose.title) }
        if project(path)?.worktreeOf != nil { return .leftOut(reason: "Worktree") }
        guard let area = labelAreas.first(where: { $0.labelPaths.contains(label.path) }) else { return .leftOut(reason: "Not labelled") }
        return .area(area.id)
    }

    func placement(of path: String) -> Placement {
        guard let saved = placement[path] else { return defaultPlacement(of: path) }
        guard let id = saved.areaID else { return saved }
        // A main folder that's switched off is left out with all that's in it.
        guard label(of: path)?.isIncluded != false, let area = area(id) else { return defaultPlacement(of: path) }
        return .area(area.id)
    }

    /// The area that says whose a project is, left out or not. It can be one that isn't here now. Nil
    /// when nobody knows.
    private func ownArea(of path: String) -> String? {
        switch placement[path] {
        case .area(let id): id
        case .leftOut(_, let from): from
        case nil: ProjectPlaces.mainFolder(of: path)
        }
    }

    func projects(in areaID: String) -> [ArrangeProject] {
        projects.filter { placement(of: $0.path).areaID == areaID }.sorted { $0.nodes != $1.nodes ? $0.nodes > $1.nodes : $0.path < $1.path }
    }

    var leftOut: [ArrangeProject] {
        projects.filter { placement(of: $0.path).isLeftOut }.sorted { $0.path < $1.path }
    }

    func leftOutReason(_ path: String) -> String? {
        if case .leftOut(let reason, _) = placement(of: path) { return reason }
        return nil
    }

    func graph(ofArea areaID: String) -> GraphPlan? { graphs.first { $0.areaIDs.contains(areaID) } }

    func graph(ofProject path: String) -> GraphPlan? { placement(of: path).areaID.flatMap(graph(ofArea:)) }

    func projects(inGraph graphID: String) -> [ArrangeProject] {
        guard let graph = graphs.first(where: { $0.id == graphID }) else { return [] }
        return graph.areaIDs.flatMap { projects(in: $0) }
    }

    func nodes(inGraph graphID: String) -> Int { projects(inGraph: graphID).reduce(0) { $0 + $1.nodes } }

    func nodes(inArea areaID: String) -> Int { projects(in: areaID).reduce(0) { $0 + $1.nodes } }

    /// Why a project would be left out if the person drags it there: a worktree, someone else's
    /// code, or simply left out.
    func reasonToLeaveOut(_ path: String) -> String {
        guard let project = project(path) else { return "Left out" }
        if project.worktreeOf != nil { return "Worktree" }
        if project.hasOwnCommits == false { return "Reference" }
        return "Left out"
    }

    // MARK: Changes

    enum Target: Hashable, Sendable {
        case area(String)
        case graph(String)
        case newGraph
        case leftOut
    }

    /// Puts projects somewhere. Returns why it couldn't, or nil.
    @discardableResult
    mutating func put(_ paths: [String], in target: Target) -> String? {
        switch target {
        case .leftOut:
            for path in paths { leaveOut(path) }
        case .area(let id):
            guard area(id) != nil else { return "That area isn't there any more." }
            for path in paths {
                if let refusal = include(path) { return refusal }
                set(path, .area(id))
            }
        case .graph(let graphID):
            guard let graphIndex = graphs.firstIndex(where: { $0.id == graphID }) else { return "That graph isn't there any more." }
            for path in paths {
                if let refusal = include(path) { return refusal }
                let purpose = purposeFor(path)
                let existing = graphs[graphIndex].areaIDs.compactMap(area).first { $0.purpose == purpose }
                let id = existing?.id ?? addArea(purpose: purpose, toGraph: graphID)
                set(path, .area(id))
            }
        case .newGraph:
            for path in paths {
                if let refusal = include(path) { return refusal }
            }
            let purposes = paths.map(purposeFor)
            let purpose = purposes.max { a, b in purposes.filter { $0 == a }.count < purposes.filter { $0 == b }.count } ?? .other
            let graphID = newGraph(named: purpose.title)
            let id = addArea(purpose: purpose, toGraph: graphID)
            for path in paths { set(path, .area(id)) }
        }
        normalise()
        return nil
    }

    /// Moves a whole area to another graph, a graph of its own, or out of the graph altogether.
    mutating func moveArea(_ id: String, to target: Target) {
        switch target {
        case .leftOut:
            for project in projects(in: id) { leaveOut(project.path) }
        case .graph(let graphID):
            place(id, inGraph: graphID)
        case .newGraph:
            place(id, inGraph: newGraph(named: area(id)?.name ?? "Graph"))
        case .area(let other):
            // Merging two areas: the projects move, and an area made in Arrange goes away.
            guard other != id, area(other) != nil else { return }
            for project in projects(in: id) { set(project.path, .area(other)) }
            for (path, value) in placement where value.areaID == id || value.leftOutFrom == id { placement[path] = value.moved(to: other) }
            arrangedAreas.removeAll { $0.id == id }
        }
        normalise()
    }

    /// The area's main folders are in that graph from then on, so a label given before saving puts
    /// others with them there.
    private mutating func place(_ id: String, inGraph graphID: String) {
        guard let target = graphs.firstIndex(where: { $0.id == graphID }), !graphs[target].areaIDs.contains(id) else { return }
        if saved.count < 2 { saved = graphsByFolder }
        let folders = area(id).map { $0.isMade ? [id] : $0.labelPaths } ?? [id]
        for index in graphs.indices { graphs[index].areaIDs.removeAll { $0 == id } }
        graphs[target].areaIDs.append(id)
        if !saved.contains(where: { $0.id == graphID }) { saved.append(GraphPlan(id: graphID, name: graphs[target].name, areaIDs: [])) }
        for index in saved.indices { saved[index].areaIDs.removeAll(where: folders.contains) }
        if let index = saved.firstIndex(where: { $0.id == graphID }) { saved[index].areaIDs += folders }
    }

    /// One graph per area, the first keeping the current graph's backup.
    mutating func split() {
        guard graphs.count == 1, let first = graphs.first else { return }
        let ids = first.areaIDs
        guard ids.count > 1 else { return }
        graphs = ids.enumerated().map { index, id in
            let name = area(id)?.name ?? "Graph"
            return index == 0
                ? GraphPlan(id: first.id, name: name, areaIDs: [id], backup: first.backup, isHome: true)
                : GraphPlan(id: "graph-" + Self.shortID(), name: name, areaIDs: [id])
        }
        saved = graphsByFolder
        normalise()
    }

    /// Everything back into one graph, which keeps the home graph's backup. No notes go in it until
    /// they're ticked again, because it holds more folders than it did.
    mutating func merge() {
        guard graphs.count > 1 else { return }
        var home = graphs.first(where: \.isHome) ?? graphs[0]
        home.backup.notesFrom = []
        graphs = [GraphPlan(id: home.id, name: GraphPlans.defaultName, areaIDs: graphs.flatMap(\.areaIDs), backup: home.backup, isHome: true)]
        isOneGraph = true
        normalise()
    }

    /// Splits a graph so each GitHub account the git rules give its projects gets a graph of its
    /// own. Areas that are all one account move whole; mixed areas split by project. The graph keeps
    /// the projects of the account it backs up to (or the most common one). Returns the new graphs.
    @discardableResult
    mutating func splitByAccount(_ graphID: String, login: (String) -> String?) -> [String] {
        guard let graph = graphs.first(where: { $0.id == graphID }) else { return [] }
        let byLogin = Dictionary(grouping: projects(inGraph: graphID)) { login($0.path) ?? "" }
        guard byLogin.count > 1 else { return [] }
        let keep = graph.backup.login.flatMap { byLogin[$0] != nil ? $0 : nil }
            ?? byLogin.max { $0.value.count != $1.value.count ? $0.value.count < $1.value.count : $0.key > $1.key }!.key
        var graphFor: [String: String] = [keep: graphID]
        var created: [String] = []
        func target(for account: String) -> Target { graphFor[account].map(Target.graph) ?? .newGraph }
        func remember(_ account: String, before: Set<String>) {
            guard graphFor[account] == nil, let made = graphs.first(where: { !before.contains($0.id) }) else { return }
            graphFor[account] = made.id
            created.append(made.id)
        }
        // What's left out of it isn't in an area, so it's looked at on its own at the end.
        let leftOut = placement.keys.filter { areaBehind($0).map { graph.areaIDs.contains($0.id) } ?? false }
        for areaID in graph.areaIDs {
            let accounts = Dictionary(grouping: projects(in: areaID)) { login($0.path) ?? "" }
            if accounts.count == 1, let account = accounts.keys.first, account != keep {
                let before = Set(graphs.map(\.id))
                moveArea(areaID, to: target(for: account))
                remember(account, before: before)
            } else if accounts.count > 1 {
                for (account, members) in accounts.sorted(by: { $0.key < $1.key }) where account != keep {
                    let before = Set(graphs.map(\.id))
                    put(members.map(\.path), in: target(for: account))
                    remember(account, before: before)
                }
            }
        }
        // It goes with its account too, or with none when that has no graph.
        for path in leftOut {
            let own = graphs.first { $0.id == graphFor[login(path) ?? ""] }
            if let own, let id = areaBehind(path)?.id, own.areaIDs.contains(id) { continue }
            placement[path] = own?.areaIDs.first.flatMap { placement[path]?.moved(to: $0) } ?? .leftOut(reason: leftOutReason(path) ?? reasonToLeaveOut(path))
        }
        for (account, id) in graphFor where id != graphID && !account.isEmpty {
            guard let index = graphs.firstIndex(where: { $0.id == id }) else { continue }
            graphs[index].backup = BackupPlan(destination: .github, login: account, repo: GraphPlan.suggestedRepo(for: graphs[index].name), when: graph.backup.when)
        }
        normalise()
        return created
    }

    /// A name that no area has, with a number behind it when one does.
    func unusedName(_ base: String) -> String {
        var name = base
        var counter = 2
        while allAreas.contains(where: { $0.name.lowercased() == name.lowercased() }) {
            name = "\(base) \(counter)"
            counter += 1
        }
        return name
    }

    @discardableResult
    mutating func addArea(purpose: FolderPurpose, toGraph graphID: String? = nil, name: String? = nil) -> String {
        let title = unusedName(name ?? purpose.title)
        let id = "area-" + Self.shortID()
        arrangedAreas.append(ArrangedArea(id: id, name: title, purpose: purpose))
        let target = graphID.flatMap { id in graphs.firstIndex { $0.id == id } } ?? 0
        if graphs.isEmpty { graphs = [GraphPlan(id: "machine-wide", name: GraphPlans.defaultName, areaIDs: [])] }
        graphs[min(target, graphs.count - 1)].areaIDs.append(id)
        return id
    }

    /// Renames an area. One from labels gets the name on its labels, so the map shows it too.
    mutating func renameArea(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        graphs = graphsByFolder
        if let index = arrangedAreas.firstIndex(where: { $0.id == id }) {
            arrangedAreas[index].name = trimmed
        } else if let info = area(id) {
            for index in labels.indices where info.labelPaths.contains(labels[index].path) { labels[index].name = trimmed }
        }
        normalise()
    }

    /// Changes an area's purpose. For an area from labels, its labels change, so there's one place
    /// purpose lives. The name is kept, so the area stays the same area.
    mutating func setPurpose(_ purpose: FolderPurpose, ofArea id: String) {
        graphs = graphsByFolder
        if let index = arrangedAreas.firstIndex(where: { $0.id == id }) {
            arrangedAreas[index].purpose = purpose
        } else if let info = area(id) {
            for index in labels.indices where info.labelPaths.contains(labels[index].path) {
                if labels[index].name.trimmingCharacters(in: .whitespaces).isEmpty { labels[index].name = info.name }
                labels[index].purpose = purpose
            }
        }
        normalise()
    }

    /// Replaces the list of labels. Folders and areas take their label's new name and colour, and
    /// those whose label was removed become Other.
    mutating func setKinds(_ list: [FolderPurpose]) {
        graphs = graphsByFolder
        kinds = list.contains { $0.id == FolderPurpose.other.id } ? list : list + [.other]
        for index in labels.indices { labels[index].purpose = kinds.resolve(labels[index].purpose) }
        for index in arrangedAreas.indices { arrangedAreas[index].purpose = kinds.resolve(arrangedAreas[index].purpose) }
        normalise()
    }

    /// What one main folder's label tells AI tools, in the person's words.
    mutating func setNote(_ note: String, forFolder path: String) {
        guard let index = labels.firstIndex(where: { $0.path == path }) else { return }
        labels[index].note = note
    }

    /// Whether each subfolder of a main folder is a project of its own. Projects follow on save.
    mutating func setHoldsProjects(_ holds: Bool, forFolder path: String) {
        guard let index = labels.firstIndex(where: { $0.path == path }) else { return }
        labels[index].holdsProjects = holds
    }

    /// How many main folders and made areas use a label.
    func uses(of kind: FolderPurpose) -> Int {
        labels.filter { $0.purpose == kind }.count + arrangedAreas.filter { $0.purpose == kind }.count
    }

    /// Removes an empty area made in Arrange.
    mutating func removeArea(_ id: String) {
        guard projects(in: id).isEmpty, !hasLeftOut(id) else { return }
        arrangedAreas.removeAll { $0.id == id }
        normalise()
    }

    mutating func renameGraph(_ id: String, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let index = graphs.firstIndex(where: { $0.id == id }) else { return }
        graphs[index].name = trimmed
        normalise()
    }

    mutating func setBackup(_ backup: BackupPlan, forGraph id: String) {
        guard let index = graphs.firstIndex(where: { $0.id == id }) else { return }
        graphs[index].backup = backup
    }

    /// Ticks a main folder's notes for a graph's backup, or takes the tick off. Notes go in one backup at most.
    mutating func setNotes(_ folder: String, _ isOn: Bool, forGraph id: String) {
        for index in graphs.indices where isOn || graphs[index].id == id {
            graphs[index].backup.notesFrom.removeAll { $0 == folder }
            if isOn, graphs[index].id == id { graphs[index].backup.notesFrom = (graphs[index].backup.notesFrom + [folder]).sorted() }
        }
    }

    mutating func makeHome(_ id: String) {
        for index in graphs.indices { graphs[index].isHome = graphs[index].id == id }
    }

    // MARK: Helpers

    /// The purpose a project's own main folder gives it.
    private func purposeFor(_ path: String) -> FolderPurpose { label(of: path)?.purpose ?? .other }

    /// Brings a project back into the graph. A main folder that is itself the project gets its
    /// label switched back on; a project inside a left-out group can't come back on its own.
    private mutating func include(_ path: String) -> String? {
        guard let label = label(of: path), !label.isIncluded else { return nil }
        guard path == label.path, let index = labels.firstIndex(where: { $0.path == label.path }) else {
            return "\(label.path)/ is left out as a whole. Press Put Back for it in Build first."
        }
        labels[index].isIncluded = true
        return nil
    }

    /// Saves a placement only when it differs from where the labels would put the project.
    private mutating func set(_ path: String, _ value: Placement) {
        placement[path] = defaultPlacement(of: path) == value && !isPut(path, in: value) ? nil : value
    }

    /// Whether a place says more than the labels do, though it's where those show the project: its main
    /// folder is in no graph, and the area's other folders are.
    func isPut(_ path: String, in value: Placement) -> Bool {
        guard saved.count > 1, let area = value.areaID else { return false }
        return savedGraph(of: area) != nil && savedGraph(of: ProjectPlaces.mainFolder(of: path)) == nil
    }

    /// The graph that has what's decided about a project: that of its place, or of its main folder.
    func ownGraph(of project: String) -> String? {
        savedGraph(of: placement[project].flatMap { $0.areaID ?? $0.leftOutFrom } ?? ProjectPlaces.mainFolder(of: project))
    }

    /// Leaves a project out, and keeps where it was, unless that's what its main folder says anyway.
    private mutating func leaveOut(_ path: String) {
        let reason = reasonToLeaveOut(path), from = ownArea(of: path)
        let isDefault = defaultPlacement(of: path) == .leftOut(reason: reason) && from == ProjectPlaces.mainFolder(of: path)
        placement[path] = isDefault ? nil : .leftOut(reason: reason, from: from)
    }

    private mutating func newGraph(named name: String) -> String {
        let id = "graph-" + Self.shortID()
        graphs.append(GraphPlan(id: id, name: name, areaIDs: []))
        return id
    }

    /// Keeps graphs consistent: every shown area in one graph, no empty graphs, unique names, and
    /// "Machine-wide" only while there's one graph. A placement in an area that isn't here now stays:
    /// its main folder can be on a disk that isn't attached, and it still says whose the project is.
    /// When that leaves one graph to open with, it keeps its name.
    private mutating func normalise(isOpening: Bool = false) {
        let shown = areas.map(\.id)
        let wasSplit = graphs.count > 1
        graphs = graphsByArea
        graphs = withEmpty(GraphPlans.resolved(graphs, areaIDs: shown), from: graphs)
        if graphs.count > 1 {
            for index in graphs.indices where graphs[index].name == GraphPlans.defaultName {
                let biggest = graphs[index].areaIDs.max { nodes(inArea: $0) < nodes(inArea: $1) }
                graphs[index].name = biggest.flatMap(area)?.name ?? "Graph"
            }
            graphs = withEmpty(GraphPlans.resolved(graphs, areaIDs: shown), from: graphs)
        } else if wasSplit, !isOpening, graphs.count == 1 {
            graphs[0].name = GraphPlans.defaultName
        }
        if graphs.count > 1 { isOneGraph = false }
    }

    /// With the saved graphs that have no area to show, because their main folders are all switched off or
    /// have nothing in them, or because only the place of a project that's here goes by them. What you
    /// decided is still theirs.
    private func withEmpty(_ resolved: [GraphPlan], from graphs: [GraphPlan]) -> [GraphPlan] {
        let named = Set((labels.map(\.path) + projects.map(\.path).filter { placement[$0] != nil }).compactMap(ownArea))
            .subtracting(resolved.flatMap(\.areaIDs).compactMap(area).flatMap { [$0.id] + $0.labelPaths })
        let without = saved.filter { old in !resolved.contains { $0.id == old.id } && old.areaIDs.contains(where: named.contains) }
        guard !isOneGraph, saved.count > 1, !without.isEmpty else { return resolved }
        var result = resolved.filter { graph in !graph.areaIDs.isEmpty || graphs.contains { $0.id == graph.id } }
        for old in without {
            var graph = graphs.first { $0.id == old.id } ?? old
            graph.areaIDs = []
            if graph.isHome { for index in result.indices { result[index].isHome = false } }
            result.append(graph)
        }
        if !result.contains(where: \.isHome) { result[0].isHome = true }
        return GraphPlans.uniquelyNamed(saved.compactMap { old in result.first { $0.id == old.id } } + result.filter { new in !saved.contains { $0.id == new.id } })
    }

    static func shortID() -> String { String(UUID().uuidString.prefix(8)).lowercased() }

    // MARK: Effects

    /// What to add to the list of what's left out, and to take off it, so that the index follows the
    /// arrangement. Whole main folders follow their labels; single projects follow their placement.
    var leftOutChanges: (add: [LeftOut.Line], remove: [LeftOut.Line]) {
        var add = Set(labels.filter { !$0.isIncluded }.map(\.path)), remove = Set(labels.filter(\.isIncluded).map(\.path))
        for project in projects {
            guard let label = label(of: project.path), label.isIncluded else { continue }
            if !placement(of: project.path).isLeftOut {
                remove.insert(project.path)
            } else if project.worktreeOf == nil {
                // A worktree is never indexed as a project, so it needs no line for that.
                add.insert(project.path)
            }
        }
        return (add.sorted().map(LeftOut.whole), remove.subtracting(add).sorted().map(LeftOut.whole))
    }

    /// Saves what changed since `before`: the labels and places, what's left out, and the graphs.
    func save(from before: Arrangement, in source: GraphSource) throws {
        let folder = source.outDirectory
        // Read first, so that a file that can't be read stops it before anything is written.
        _ = try LeftOut.now(for: source)
        try FolderFile.stopIfUnreadable(in: folder)
        let savedMap = FolderFile.load(from: folder)
        let map = folderMap.keeping(savedMap, notIn: before.labels)
        try GraphPlans.change(in: folder) { graphsToSave(from: before, saved: $0, labels: savedMap?.folders ?? before.labels) }
        try FolderFile.save(map, to: folder)
        let now = leftOutChanges, then = before.leftOutChanges
        _ = try LeftOut.change(in: source, adding: now.add, removing: now.remove.filter { !then.remove.contains($0) })
    }

    /// Areas by project, for the map, where a project sits somewhere its main folder doesn't put it.
    var projectAreas: [String: FolderArea] {
        var result: [String: FolderArea] = [:]
        for (path, value) in placement {
            guard let id = value.areaID, let info = area(id) else { continue }
            result[path] = FolderArea(name: info.name, purpose: info.purpose)
        }
        return result
    }

    /// One line per thing that differs from another arrangement, for the "Changes" list.
    func changes(from before: Arrangement) -> [String] {
        var lines: [String] = []
        if graphs.count != before.graphs.count {
            lines.append(graphs.count == 1 ? "One graph instead of \(before.graphs.count)" : "\(graphs.count) graphs instead of \(before.graphs.count)")
        }
        func where_(_ arrangement: Arrangement, _ path: String) -> String {
            switch arrangement.placement(of: path) {
            case .leftOut: return "Left out"
            case .area(let id):
                let name = arrangement.area(id)?.name ?? "?"
                guard arrangement.graphs.count > 1, let graph = arrangement.graph(ofArea: id), graph.name != name else { return name }
                return "\(graph.name) › \(name)"
            }
        }
        for project in projects {
            let old = where_(before, project.path)
            let new = where_(self, project.path)
            if old != new { lines.append("\(project.name): \(old) → \(new)") }
        }
        return lines
    }
}

// MARK: - What's on disk

enum ArrangeProjects {
    /// Every project the next build would see: each subfolder of a group, and every other main
    /// folder. Node counts come from the current graph.
    static func list(root: String, scan: FolderScanResult, labels: [FolderLabel], nodes: [String: Int]) -> [ArrangeProject] {
        let fileManager = FileManager.default
        var repos: [String: RepoInfo] = [:]
        for folder in scan.folders {
            if let repo = folder.repo { repos[repo.path] = repo }
            for child in folder.children { repos[child.path] = child }
        }
        func project(_ path: String) -> ArrangeProject {
            let repo = repos[path]
            return ArrangeProject(path: path, nodes: nodes[path] ?? 0, remote: repo?.remote, hasOwnCommits: repo?.hasOwnCommits, worktreeOf: repo?.worktreeOf, isRepo: repo != nil)
        }
        var result: [ArrangeProject] = []
        for folder in scan.folders {
            let label = labels.first { $0.path == folder.path }
            if label?.holdsProjects == true {
                let directory = (root as NSString).appendingPathComponent(folder.path)
                let names = ((try? fileManager.contentsOfDirectory(atPath: directory)) ?? []).filter { name in
                    guard !name.hasPrefix("."), !FolderScan.isSkipped(name, in: directory) else { return false }
                    var isDirectory: ObjCBool = false
                    return fileManager.fileExists(atPath: (directory as NSString).appendingPathComponent(name), isDirectory: &isDirectory) && isDirectory.boolValue
                }
                for name in names.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                    result.append(project(folder.path + "/" + name))
                }
            } else {
                result.append(project(folder.path))
            }
        }
        return result
    }
}
