import Foundation

/// Brings every project up to date, one at a time, for the app and `graphitree index`. It opens
/// the combined index for itself, so the map can be read while it writes.
struct RefreshRound {
    /// Asks a round to end. The project it's on is finished first.
    final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var isSet = false
        func now() { lock.withLock { isSet = true } }
        var isAsked: Bool { lock.withLock { isSet } }
    }

    let source: GraphSource
    let program: CodegraphProgram
    let cacheDirectory: URL
    let locks: URL
    var stop = Stop()
    /// Hears of each project as it starts, with how many are done and how many there are.
    var onStart: (_ project: String, _ done: Int, _ of: Int) -> Void = { _, _, _ in }
    var onEach: (_ project: String, _ result: ProjectIndex.Refresh) -> Void = { _, _ in }

    init(source: GraphSource, program: CodegraphProgram, cacheDirectory: URL, locks: URL) {
        self.source = source
        self.program = program
        self.cacheDirectory = cacheDirectory
        self.locks = locks
    }

    /// How a project's refresh went, in a line.
    static func line(_ project: String, _ result: ProjectIndex.Refresh) -> String {
        switch result {
        case .ready: "\(project): up to date"
        case .noCode: "\(project): no code codegraph can read"
        case .stillIndexing: "\(project): being indexed by something else right now"
        case .failed(let why): "\(project): failed, \(why)"
        case .old(let date, let why): "\(project): failed, \(why). What's there is from \(PlaybookFile.day(date))"
        }
    }

    /// Nobody waits for an answer here, so a project gets far longer than when one is asked about.
    private static let wait: TimeInterval = 600

    /// Refreshes every project, or the one that's named. A whole round also takes out the projects
    /// that are gone or left out, and removes the index in the folder of one that's left out, and in its worktrees.
    func run(_ name: String? = nil, rebuild: Bool = false) throws {
        // What can't be read looks empty, and its projects would all be taken out.
        _ = try FileManager.default.contentsOfDirectory(atPath: source.rootPath)
        let index = try GraphIndex.openCombined(source: source, cacheDirectory: cacheDirectory)
        let places = ProjectPlaces(source: source, leftOut: try LeftOut.now(for: source))
        let projects: [String]
        let started = Date.now
        func isAllRead() throws -> Bool { Set(projects).isSubset(of: try index.projectStatuses().filter { $0.indexedAt != nil }.map(\.project)) }
        if let name {
            guard case .one(let project, _, _) = try places.scope(from: "/", AskOptions(project: name)) else { return }
            projects = [project]
        } else {
            projects = places.projects()
            try index.keepOnly(Set(projects))
            if try !isAllRead() { try index.markAllRead(since: nil) }
            for project in places.leftOutProjects() {
                let folder = places.folder(of: project)
                for place in [folder] + FolderMoves.worktreeLinks(of: folder.path).linked.map({ URL(fileURLWithPath: $0, isDirectory: true) }) { removeIndex(in: place) }
            }
        }
        for (done, project) in projects.enumerated() {
            guard !stop.isAsked else { return }
            onStart(project, done, projects.count)
            // Read for each, because you can decide something while this runs.
            let leftOut = try LeftOut.now(for: source)
            let rules = RuleSet(entries: try CurationLog(url: source.outDirectory.appendingPathComponent("curation.jsonl")).entries)
            let refresher = ProjectRefresher(index: index, program: program, locks: locks, rules: rules, leftOut: leftOut)
            onEach(project, refresher.refresh(project, at: places.folder(of: project), rebuild: rebuild, wait: Self.wait, firstWait: Self.wait))
        }
        if name == nil, !projects.isEmpty, try isAllRead() { try index.markAllRead(since: started) }
    }

    /// What can't be removed now, because something is indexing it, goes in the next round.
    private func removeIndex(in folder: URL) {
        guard ProjectIndex.isIn(folder) else { return }
        try? ProjectIndex(folder: folder, program: program, locks: locks).remove(wait: 0)
    }
}
