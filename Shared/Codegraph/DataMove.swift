import Foundation

/// Moves Graphitree's own files out of graphify's folder into `graphitree-data`. They're copied into
/// a half-made folder, checked, and used only once it's whole, so failing at any point before that
/// leaves the old folder in use. The old folder is never changed.
enum DataMove {
    /// What happened, for the person to read. It's kept in the new folder.
    struct Report: Codable, Equatable, Sendable {
        /// The names of the files and folders that were copied.
        var moved: [String] = []
        /// How many left-out paths came from `.graphifyignore`.
        var leftOut = 0
        /// How many cleanup decisions are in force in the new index.
        var carried = 0
        /// Cleanup decisions that couldn't be carried over, in words.
        var lost: [String] = []
        /// Cleanup decisions about projects that couldn't be indexed yet. They're carried once they are.
        var waiting: [WaitingDecision] = []
        /// What the old graph knew about those, so that the old folder can go meanwhile.
        var waitingItems: [String: OldItem] = [:]
        /// Cleanup decisions about things the new index doesn't have, in words.
        var notNeeded: [String] = []
        /// Repos whose links now point at the new folder.
        var relinked: [String] = []
        /// What's in the old folder that neither Graphitree nor graphify made.
        var leftBehind: [String] = []
        var problems: [String] = []
        /// What went wrong after the new folder came into use. The next launch tries again.
        var unfinished: [String] = []
        /// When each of the old folder's files was last written, as far as the person has been told.
        var oldFiles: [String: Date] = [:]
        /// Whether the person has closed the move's last screen. Until then, the next launch makes sure
        /// that everything was done, and shows it.
        var isClosed = false
    }

    enum Step: CaseIterable, Sendable {
        case copying, checking, leftOut, decisions, finishing, links, notes
    }

    static let reportName = "move-report.json"

    /// `onStep` hears of each step as it starts. What it throws stops the move, as any failure does,
    /// until the new folder is in use.
    @discardableResult
    static func run(from old: URL, root: URL, index: GraphIndex, now: Date, onStep: (Step) throws -> Void = { _ in }) throws -> (folder: URL, report: Report) {
        let folder = root.appendingPathComponent(DataFolder.name, isDirectory: true)
        if DataFolder.isOne(folder) {
            // It has moved already.
            var report = savedReport(in: folder) ?? Report()
            finish(folder, from: old, root: root, report: &report)
            return (folder, report)
        }
        try DataFolder.checkFree(in: root)
        var report = Report()
        let partial = try emptyPartial(in: root)
        do {
            try fill(partial, from: old, root: root, index: index, now: now, report: &report, onStep: onStep)
            try onStep(.finishing)
            try save(report, in: partial)
            // An empty folder of that name would be in the way. Someone may have filled it meanwhile, and
            // `rmdir` only takes an empty one.
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(".DS_Store"))
            if WorkflowServing.exists(folder.path), rmdir(folder.path) != 0 { try DataFolder.checkFree(in: root) }
            try FileManager.default.moveItem(at: partial, to: folder)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }

        finish(folder, from: old, root: root, report: &report, onStep: onStep)
        return (folder, report)
    }

    /// What's left once the new folder is the one in use. Nothing here stops the move, so what goes
    /// wrong is named. Doing it again does no harm.
    static func finish(_ folder: URL, from old: URL, root: URL, report: inout Report, onStep: (Step) throws -> Void = { _ in }) {
        var problems: [String] = []
        do {
            try DataFolder.hideFromGit(folder)
        } catch {
            problems.append("\(DataFolder.name) couldn't be kept out of git, so keep it out of commits by hand: \(error.localizedDescription)")
        }
        try? onStep(.links)
        let links = WorkflowServing.repoint(from: old, to: folder)
        problems += links.problems
        for repo in links.done where !report.relinked.contains(repo) { report.relinked.append(repo) }
        report.unfinished = problems
        try? onStep(.notes)
        // graphify was the only reader of these copies. Claude Code's own notes stay where they are,
        // and so does the Playbook.
        GraphCopies.remove(from: root)
        try? save(report, in: folder)
    }

    static func savedReport(in folder: URL) -> Report? {
        (try? Data(contentsOf: folder.appendingPathComponent(reportName))).flatMap { try? JSONDecoder().decode(Report.self, from: $0) }
    }

    // MARK: Filling the half-made folder

    /// A half-made folder with nothing in it. One that a move left when it was cut off is cleared.
    private static func emptyPartial(in root: URL) throws -> URL {
        let partial = root.appendingPathComponent(DataFolder.partialName, isDirectory: true)
        let manager = FileManager.default
        if WorkflowServing.exists(partial.path) {
            let inside = try? manager.contentsOfDirectory(atPath: partial.path)
            guard DataFolder.isOne(partial) || inside?.isEmpty == true else {
                throw PlaybookError(message: "There's already a folder called \(DataFolder.partialName) in \(AgentGuide.abbreviate(root.path)), and it isn't Graphitree's. Rename it or move it away first.")
            }
            try manager.removeItem(at: partial)
        }
        try manager.createDirectory(at: partial, withIntermediateDirectories: false)
        // Marked first, so that a later move knows it can clear it.
        try DataFolder.mark(partial)
        return partial
    }

    private static func fill(_ partial: URL, from old: URL, root: URL, index: GraphIndex, now: Date, report: inout Report, onStep: (Step) throws -> Void) throws {
        let manager = FileManager.default
        report.moved = DataFolder.ownFiles(in: old)
        report.leftBehind = try leftBehind(in: old)
        /// What's copied: the file itself, also where the old folder only has a link to it.
        func original(_ name: String) -> URL { old.appendingPathComponent(name).resolvingSymlinksInPath() }

        try onStep(.copying)
        report.oldFiles = written(in: old)
        for name in report.moved { try manager.copyItem(at: original(name), to: partial.appendingPathComponent(name)) }
        try onStep(.checking)
        for name in report.moved where !manager.contentsEqual(atPath: original(name).path, andPath: partial.appendingPathComponent(name).path) {
            throw PlaybookError(message: "\(name) changed while it was being copied, so nothing was moved. Try again.")
        }

        // An old file of the separate graphs is read by the labels as they are now, so it's saved as a new one
        // before any of those changes.
        if let graphs = GraphPlans.load(from: partial) { try GraphPlans.save(graphs, to: partial) }

        try onStep(.leftOut)
        // Asked from the new folder, which has the labels by now. The old one can hold graphify's note
        // of a root that has since been moved.
        let source = GraphSource(outDirectory: partial)
        var leftOut = try LeftOut.now(for: source)
        let isFromGraphify = !report.moved.contains(LeftOut.fileName)
        // A worktree is left out anyway, and once it's gone its line would look like a project's.
        leftOut.lines.removeAll { $0.pattern.isEmpty && ProjectPlaces.isWorktree($0.project, in: source) }
        if isFromGraphify {
            // It can have been a worktree. A project on a disk that isn't attached can still come back.
            let gone = leftOut.lines.filter { $0.pattern.isEmpty && source.existingPath(for: ProjectPlaces.mainFolder(of: $0.project)) != nil && source.existingPath(for: $0.project) == nil && !ProjectPlaces.canCome($0.project, in: source) }
            leftOut.lines.removeAll(where: gone.contains)
            report.problems += gone.map { "\($0.project) isn't there any more, so it isn't on the list of what's left out." }
        }
        report.leftOut = isFromGraphify ? leftOut.lines.count : 0
        // Where git follows the old folder, the new one isn't hidden from it, so codegraph would read it.
        if let repo = source.scheme.singleRepoName, DataFolder.isOldOneInGit(root) {
            leftOut.lines.append(.init(project: repo, pattern: "/\(DataFolder.name)/"))
        }
        try leftOut.save(to: partial)
        if isFromGraphify { report.problems += LeftOut.notCarried(for: source).map { "The line \"\($0)\" in .graphifyignore has no match in the new list, so what it brings back stays left out." } }

        try onStep(.decisions)
        var log = try CurationLog(url: partial.appendingPathComponent("curation.jsonl"))
        guard !log.entries.isEmpty else { return }
        var items: [String: OldItem] = [:]
        do {
            items = try OldGraph.items(in: old.appendingPathComponent("graph.json"))
        } catch {
            report.problems.append("graph.json can't be read, so decisions about one item couldn't be matched: \(error.localizedDescription)")
        }
        let decisions = try CarriedDecisions.carry(log, old: items, index: index, now: now)
        try log.append(decisions.add)
        (report.carried, report.lost, report.notNeeded) = (decisions.carried, decisions.lost, decisions.notNeeded)
        (report.waiting, report.waitingItems) = (decisions.waiting, decisions.waitingItems)
    }

    /// What graphify writes, and what Graphitree made from that. None of it is needed again. A star
    /// stands for anything.
    private static let replaced = [
        "graph.json", "graph.json.*", ".graph*", "graph.html", "graph.svg", "graph.graphml", "GRAPH_REPORT.md", "GRAPH_TREE.html", "cypher.txt",
        "manifest.json", "cost.json", "needs_update", ".needs_update", ".vocab.txt", ".rebuild.lock", ".cloud-cta-shown", "cross-repo-graph.json", "merged-graph.json",
        "cache", "obsidian", "wiki", "memory", "reflections", "converted", "transcripts", "downloads",
        "graph.clean.json", "folders", "graphs", "memory-places.json", ".gitignore", ".DS_Store",
    ].map { PathGlob("/" + $0) }

    private static func leftBehind(in old: URL) throws -> [String] {
        let own = Set(DataFolder.ownFiles(in: old))
        return try FileManager.default.contentsOfDirectory(atPath: old.path).filter { name in
            // graphify names its daily copy of the graph after the day, such as 2026-12-01.
            !own.contains(name) && !replaced.contains { $0.matches(name) } && name.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) == nil
        }.sorted()
    }

    private static func save(_ report: Report, in folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(report).write(to: folder.appendingPathComponent(reportName), options: .atomic)
    }
}

// MARK: - After the move

extension DataMove {
    /// Closes the move's last screen, so that it isn't shown again.
    static func close(in folder: URL) { change(in: folder) { $0.isClosed = true } }

    /// Changes the saved report, and gives it.
    @discardableResult
    static func change(in folder: URL, _ edit: (inout Report) -> Void) -> Report? {
        guard var report = savedReport(in: folder) else { return nil }
        edit(&report)
        try? save(report, in: folder)
        return report
    }

    private static func oldFolder(beside folder: URL) -> URL { folder.deletingLastPathComponent().appendingPathComponent(DataFolder.oldName, isDirectory: true) }

    /// When each file the person decides something in was last written: Graphitree's own, less the
    /// guide, which 0.11 writes by itself, and graphify's list of what's left out.
    private static func written(in old: URL) -> [String: Date] {
        let files = DataFolder.ownFiles(in: old).filter { $0 != AgentGuide.fileName }.map { ($0, old.appendingPathComponent($0)) }
            + [(ignoreName, old.deletingLastPathComponent().appendingPathComponent(ignoreName))]
        return files.reduce(into: [:]) { dates, file in
            guard let about = try? FileManager.default.attributesOfItem(atPath: file.1.resolvingSymlinksInPath().path), about[.type] as? FileAttributeType == .typeRegular else { return }
            dates[file.0] = about[.modificationDate] as? Date
        }
    }

    private static let ignoreName = ".graphifyignore"

    /// What has changed in the old folder since it moved, in plain words. Someone who goes back to 0.11
    /// for a while decides things there, and nothing here has them.
    static func changedSince(in folder: URL) -> [String] {
        guard let report = savedReport(in: folder) else { return [] }
        let changed = written(in: oldFolder(beside: folder)).filter { name, date in
            // A copy of the folder, or another disk, can round the time.
            report.oldFiles[name].map { date.timeIntervalSince($0) > 2 } ?? true
        }.keys
        return DataFolder.contents.filter { title, files in
            changed.contains { name in files.contains { PathGlob("/" + $0).matches(name) } || (name == ignoreName && files.contains(LeftOut.fileName)) }
        }.map(\.name)
    }

    /// Once the person knows about those changes, they aren't told again.
    static func rememberOld(in folder: URL) { change(in: folder) { $0.oldFiles = written(in: oldFolder(beside: folder)) } }

    /// The decisions that wait for a project follow it when its folder moves, as the others do.
    static func follow(from old: String, to new: String, in folder: URL) {
        guard savedReport(in: folder)?.waiting.isEmpty == false else { return }
        let root = folder.deletingLastPathComponent().path + "/"
        func renamed(_ path: String) -> String { FolderMoves.renamed(path, from: old, to: new) ?? FolderMoves.renamed(path, from: root + old, to: root + new) ?? path }
        change(in: folder) { report in
            for place in report.waiting.indices {
                report.waiting[place].project = renamed(report.waiting[place].project)
                report.waiting[place].decision = report.waiting[place].decision.replacingOccurrences(of: " in \(old)/", with: " in \(new)/")
            }
            report.waitingItems = report.waitingItems.mapValues { OldItem(path: renamed($0.path), label: $0.label) }
        }
    }

    /// Carries over the decisions that waited for their project to be indexed. Gives whether there were
    /// any. One that can't be carried after all opens the move's last screen again at the next launch.
    static func carryWaiting(_ log: inout CurationLog, in folder: URL, index: GraphIndex, now: Date) throws -> Bool {
        guard let report = savedReport(in: folder), !report.waiting.isEmpty else { return false }
        let indexed = Set(try index.projectStatuses().filter { $0.indexedAt != nil }.map(\.project))
        // One that can't be indexed any more has nothing to wait for, so it's listed as lost.
        let source = index.source.current
        let ready = Set(report.waiting.filter { indexed.contains($0.project) || !ProjectPlaces.canCome($0.project, in: source) }.map(\.entry))
        guard !ready.isEmpty else { return false }
        let decisions = try CarriedDecisions.carry(log, only: ready, old: report.waitingItems, index: index, now: now)
        try log.append(decisions.add)
        change(in: folder) { report in
            report.waiting = report.waiting.filter { !ready.contains($0.entry) } + decisions.waiting
            if report.waiting.isEmpty { report.waitingItems = [:] }
            report.carried += decisions.carried
            report.lost += decisions.lost
            report.notNeeded += decisions.notNeeded
            if !decisions.lost.isEmpty { report.isClosed = false }
        }
        return true
    }
}

/// The copies Graphitree put beside the projects for graphify to read: of the Playbook, and of the
/// notes Claude Code keeps. Each starts with a mark, and nothing without one is touched.
enum GraphCopies {
    static let playbook = "playbook", notes = "ai-memory"
    static let marks = [playbook: "<!-- A copy of graphify-out/", notes: "<!-- Copied by Graphitree from Claude Code's memory"]

    /// Whether a main folder is one of them, and not a project that has the same name.
    static func isOne(_ folder: URL) -> Bool {
        guard let mark = marks[folder.lastPathComponent], !FolderScan.isRepo(folder.path) else { return false }
        return files(in: folder).contains { starts($0, with: mark) }
    }

    /// Takes the copies out, and each folder that has nothing else in it.
    static func remove(from root: URL) {
        let manager = FileManager.default
        for (name, mark) in marks {
            let top = root.appendingPathComponent(name, isDirectory: true)
            guard isOne(top) else { continue }
            var folders = Set([top])
            for file in files(in: top) where starts(file, with: mark) {
                try? manager.removeItem(at: file)
                var folder = file.deletingLastPathComponent()
                while folder.path.hasPrefix(top.path + "/") {
                    folders.insert(folder)
                    folder.deleteLastPathComponent()
                }
            }
            for folder in folders.sorted(by: { $0.path.count > $1.path.count })
            where (try? manager.contentsOfDirectory(atPath: folder.path))?.allSatisfy({ $0 == ".DS_Store" }) == true {
                try? manager.removeItem(at: folder)
            }
        }
    }

    private static func files(in folder: URL) -> [URL] {
        (FileManager.default.enumerator(atPath: folder.path)?.compactMap { $0 as? String } ?? []).filter { $0.hasSuffix(".md") }.map(folder.appendingPathComponent)
    }

    private static func starts(_ file: URL, with mark: String) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: mark.utf8.count)) == Data(mark.utf8)
    }
}
