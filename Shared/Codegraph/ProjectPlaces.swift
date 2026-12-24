import Foundation

/// What a question is about, when that isn't simply the project it's asked in.
struct AskOptions: Equatable, Sendable {
    /// By its path from the graph's root, or its last part: `work/shop` or `shop`.
    var project: String?
    /// A main folder, such as `work`.
    var folder: String?
    /// A separate graph, by name.
    var graph: String?
    /// Every project in the same separate graph.
    var everywhere = false
    /// Every project in every graph. Only the command offers this.
    var all = false
    /// How much to answer, in tokens.
    var budget: Int?
}

/// The projects under the graph's root, and which of them a question is about.
struct ProjectPlaces: Sendable {
    enum Scope: Equatable, Sendable {
        /// `folder` is the project's, or the worktree's.
        case one(project: String, folder: URL, isWorktree: Bool)
        case many([String])
    }

    private let source: GraphSource
    private let leftOut: LeftOut
    /// The owner's folder labels. Nil until they've saved some.
    private let map: FolderMap?
    /// Every folder that is a project or a worktree, left out or not.
    private let folders: [String]
    let arrangement: Arrangement

    init(source: GraphSource, leftOut: LeftOut) {
        self.source = source
        self.leftOut = leftOut
        map = FolderFile.load(from: source.outDirectory)
        folders = Self.list(in: source)
        arrangement = Self.arrangement(source: source, map: map, projects: folders)
    }

    // MARK: The projects

    /// The ones there are, less the ones left out. A worktree isn't one of them.
    func projects() -> [String] {
        folders.filter { !isLeftOut($0) && !Self.isWorktree($0, in: source) }
    }

    /// All of them, or `only` that one.
    func projects(only: String?) throws -> [String] {
        guard let only else { return projects() }
        guard projects().contains(only) else { throw Self.leftOut(only) }
        return [only]
    }

    func folder(of project: String) -> URL {
        URL(fileURLWithPath: source.scheme.singleRepoName == nil ? path(project) : source.rootPath, isDirectory: true)
    }

    /// The separate graph a project is in, or nil when there's only one graph.
    func graph(of project: String) -> String? {
        guard arrangement.graphs.count > 1 else { return nil }
        // What isn't placed anywhere goes with the home graph, as in its backup.
        return (arrangement.graph(ofProject: project) ?? arrangement.graphs.first(where: \.isHome))?.name
    }

    /// The separate graphs and what's in each, or none when only one has something in it. One whose
    /// folders are all switched off has nothing to ask about.
    var graphs: [(name: String, projects: [String])] {
        let every = projects(), found = arrangement.graphs.map { graph in (name: graph.name, projects: every.filter { self.graph(of: $0) == graph.name }) }.filter { !$0.projects.isEmpty }
        return found.count > 1 ? found : []
    }

    func isLeftOut(_ project: String) -> Bool {
        Self.isLeftOut(project, map: map, leftOut: leftOut) || map?.placement[project]?.isLeftOut == true
    }

    private func path(_ relative: String) -> String { (source.rootPath as NSString).appendingPathComponent(relative) }

    static func mainFolder(of project: String) -> String { project.split(separator: "/").first.map(String.init) ?? project }

    /// The projects that are left out but still there. A worktree isn't one of them.
    func leftOutProjects() -> [String] {
        folders.filter { isLeftOut($0) && !Self.isWorktree($0, in: source) }
    }

    /// The projects and worktrees under a root, less the ones left out. For starters and skills in
    /// other repos, which go by the labels alone.
    static func projects(root: String, map: FolderMap?, leftOut: LeftOut) -> [String] {
        every(root: root, map: map).filter { !isLeftOut($0, map: map, leftOut: leftOut) }
    }

    /// The same with the ones left out.
    static func every(root: String, map: FolderMap?) -> [String] {
        list(root: root, groups: map.map(\.groups).flatMap { $0.isEmpty ? nil : $0 } ?? SourcePath.defaultGroups)
    }

    /// By the labels alone.
    static func isLeftOut(_ project: String, map: FolderMap?, leftOut: LeftOut) -> Bool {
        leftOut.isLeftOut(project) || map?.label(mainFolder(of: project))?.isIncluded == false
    }

    /// Every folder that is a project or a worktree, left out or not.
    static func list(in source: GraphSource) -> [String] {
        source.scheme.singleRepoName.map { [$0] } ?? list(root: source.rootPath, groups: source.scheme.groups)
    }

    /// Whether a project that isn't indexed can still be: it's in that list and isn't a worktree, or
    /// it's on a disk that isn't attached now, by a link in its own place or its main folder's.
    static func canCome(_ project: String, in source: GraphSource) -> Bool {
        if list(in: source).contains(project) { return !isWorktree(project, in: source) }
        guard source.existingPath(for: project) == nil else { return false }
        let main = SourcePath.absolute(mainFolder(of: project), root: source.rootPath)
        return WorkflowServing.exists(SourcePath.absolute(project, root: source.rootPath))
            || (WorkflowServing.exists(main) && (try? FileManager.default.contentsOfDirectory(atPath: main)) == nil)
    }

    /// Whether a folder among the projects is a worktree, which is never indexed as a project. The repo
    /// of a map of a single one always is the project.
    static func isWorktree(_ project: String, in source: GraphSource) -> Bool {
        source.scheme.singleRepoName == nil && WorkflowServing.mainCheckout(of: SourcePath.absolute(project, root: source.rootPath)) != nil
    }

    /// Each folder inside one that holds projects, and each other main folder, less Graphitree's own
    /// folders and copies.
    private static func list(root: String, groups: Set<String>) -> [String] {
        func folders(in base: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []).filter { name in
                var isFolder: ObjCBool = false
                return !name.hasPrefix(".") && FileManager.default.fileExists(atPath: (base as NSString).appendingPathComponent(name), isDirectory: &isFolder) && isFolder.boolValue
            }
        }
        return folders(in: root).filter { top in
            !DataFolder.isOwnName(top) && !GraphCopies.isOne(URL(fileURLWithPath: root).appendingPathComponent(top))
        }.flatMap { top in
            groups.contains(top) ? folders(in: (root as NSString).appendingPathComponent(top)).map { top + "/" + $0 } : [top]
        }.sorted()
    }

    /// The separate graphs as Arrange shows them. A main folder without a label gets the one Arrange
    /// would suggest, because that's the area, and so the graph, it's shown in.
    private static func arrangement(source: GraphSource, map: FolderMap?, projects: [String]) -> Arrangement {
        let map = map ?? FolderMap()
        let mainFolders = Set(projects.map(mainFolder)).sorted()
        let suggested = mainFolders.filter { map.label($0) == nil }.map { top -> FolderLabel in
            func repo(_ path: String) -> RepoInfo { RepoInfo(path: path, remote: nil, lastActive: nil, hasOwnCommits: nil) }
            let inside = projects.filter { $0.hasPrefix(top + "/") }.map(repo)
            return FolderScan.suggestedLabel(for: FolderInfo(path: top, repo: inside.isEmpty ? repo(top) : nil, children: inside, lastActive: nil), saved: map, here: Set(mainFolders))
        }
        let labels = map.folders + suggested
        return Arrangement(map: map, labels: labels, graphs: GraphPlans.load(from: source.outDirectory), projects: projects.map { ArrangeProject(path: $0) })
    }
}

// MARK: - What a question is about

extension ProjectPlaces {
    /// What a question asked in `cwd` is about. What's named comes first, the narrowest first, then
    /// where it's asked.
    func scope(from cwd: String, _ options: AskOptions) throws -> Scope {
        if let name = Self.named(options.project) { return try scope(project: name, from: cwd) }
        if let name = Self.named(options.folder) { return try scope(folder: name) }
        if let name = Self.named(options.graph) { return try scope(graph: name) }
        if options.all { return all }
        if options.everywhere { return sameGraph(as: cwd) }
        if let place = place(at: cwd) { return try asked(place) }
        let near = projects(near: cwd)
        return near.isEmpty ? all : .many(near)
    }

    private static func named(_ option: String?) -> String? {
        let name = option?.trimmingCharacters(in: CharacterSet(charactersIn: "/").union(.whitespaces)) ?? ""
        return name.isEmpty ? nil : name
    }

    private typealias Place = (project: String, folder: URL, isWorktree: Bool)

    private func asked(_ place: Place) throws -> Scope {
        // Arrange leaves out every worktree that's among the projects, so that one can still be asked.
        let isListedWorktree = place.isWorktree && Self.truePath(place.folder.path) == Self.truePath(folder(of: place.project).path)
        guard !isLeftOut(place.project) || isListedWorktree else { throw Self.leftOut(place.project) }
        return .one(project: place.project, folder: place.folder, isWorktree: place.isWorktree)
    }

    private static func leftOut(_ name: String) -> PlaybookError {
        PlaybookError(message: "\(name) is left out of the index in Graphitree, so there's nothing to ask.")
    }

    /// Every project. In a map of a single repo, that's the repo, which can be asked like any other.
    private var all: Scope {
        source.scheme.singleRepoName.map { .one(project: $0, folder: folder(of: $0), isWorktree: false) } ?? .many(projects())
    }

    // MARK: By name

    private func scope(project name: String, from cwd: String) throws -> Scope {
        let exact = folders.contains(name) ? [name] : folders.filter { $0.lowercased() == name.lowercased() }
        let found = exact.isEmpty ? folders.filter { ($0 as NSString).lastPathComponent.lowercased() == name.lowercased() } : exact
        guard let only = found.first else { throw PlaybookError(message: "There's no project called \(name). list_folders shows the folders.") }
        guard found.count == 1 else {
            throw PlaybookError(message: "There's more than one project called \(name): \(found.joined(separator: ", ")). Name one in full.")
        }
        // In a worktree, its project's name means the code in front of you.
        if let here = place(at: cwd), here.project == only { return try asked(here) }
        return try asked(place(at: folder(of: only).path) ?? (only, folder(of: only), false))
    }

    private func scope(folder name: String) throws -> Scope {
        if let place = place(at: path(name)) { return try asked(place) }
        let inside = folders.filter { $0.lowercased().hasPrefix(name.lowercased() + "/") }
        guard !inside.isEmpty else { throw PlaybookError(message: "There's no folder called \(name). list_folders shows the folders.") }
        let asked = projects().filter(inside.contains)
        guard !asked.isEmpty else { throw Self.leftOut(name) }
        return .many(asked)
    }

    private func scope(graph name: String) throws -> Scope {
        let graphs = arrangement.graphs
        guard graphs.count > 1 else { throw PlaybookError(message: "There's only one graph here.") }
        guard let graph = graphs.first(where: { $0.name.lowercased() == name.lowercased() || $0.slug == GraphPlan.slug(name) }) else {
            throw PlaybookError(message: "There's no graph called \(name). The graphs are \(graphs.map(\.name).joined(separator: ", ")).")
        }
        return .many(projects().filter { self.graph(of: $0) == graph.name })
    }

    // MARK: By where it's asked

    /// The project a path is in, or that a worktree there is of.
    func project(around path: String) -> String? { place(at: path)?.project }

    private func place(at path: String) -> Place? {
        // First, because a worktree can be inside its main checkout.
        if let main = WorkflowServing.mainCheckout(of: path), let worktree = Self.checkout(of: path), let project = project(at: main) ?? project(at: worktree.path) {
            return (project, worktree, true)
        }
        return project(at: path).map { ($0, folder(of: $0), false) }
    }

    /// The folder of the repo or worktree a path is in: the nearest with a `.git`.
    private static func checkout(of path: String) -> URL? {
        var folder = URL(fileURLWithPath: path, isDirectory: true)
        while !FolderScan.isRepo(folder.path) {
            guard folder.path != "/" else { return nil }
            folder.deleteLastPathComponent()
        }
        return folder
    }

    private func project(at path: String) -> String? {
        guard let relative = relative(path) else {
            // A project can be a link to a folder somewhere else, and a tool working there says where
            // it really is.
            let here = Self.truePath(path) + "/"
            return source.scheme.singleRepoName == nil ? folders.first { here.hasPrefix(Self.truePath(folder(of: $0).path) + "/") } : nil
        }
        return source.scheme.singleRepoName ?? folders.first { (relative + "/").hasPrefix($0 + "/") }
    }

    /// A path from the graph's root, or nil for one that isn't in it. Both are read through links,
    /// because git writes the true path into a worktree.
    private func relative(_ path: String) -> String? {
        let root = Self.truePath(source.rootPath), here = Self.truePath(path)
        return here == root ? "" : here.hasPrefix(root + "/") ? String(here.dropFirst(root.count + 1)) : nil
    }

    private static func truePath(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    /// The projects in the main folder a path is in, when it isn't in one of them.
    private func projects(near path: String) -> [String] {
        guard let relative = relative(path), !relative.isEmpty else { return [] }
        return projects().filter { $0.hasPrefix(Self.mainFolder(of: relative) + "/") }
    }

    /// Every project in the separate graph asked from, or in each of them from a folder that spans
    /// several. From outside the projects, it's every one.
    private func sameGraph(as cwd: String) -> Scope {
        let near = place(at: cwd).map { [$0.project] } ?? projects(near: cwd)
        let graphs = Set(near.compactMap(graph(of:)))
        guard !graphs.isEmpty, case .many(let every) = all else { return all }
        return .many(every.filter { graph(of: $0).map(graphs.contains) == true })
    }
}
