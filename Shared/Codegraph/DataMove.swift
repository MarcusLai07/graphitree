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
        /// Cleanup decisions about things the new index doesn't have, in words.
        var notNeeded: [String] = []
        /// Repos whose links now point at the new folder.
        var relinked: [String] = []
        /// What's in the old folder that neither Graphitree nor graphify made.
        var leftBehind: [String] = []
        var problems: [String] = []
    }

    enum Step: CaseIterable, Sendable {
        case copying, checking, leftOut, decisions, finishing, links, notes
        /// Once the new folder is in use, what goes wrong is named in the report instead.
        var canFail: Bool { self != .links && self != .notes }
    }

    static let reportName = "move-report.json"

    /// `onStep` hears of each step as it starts. What it throws stops the move, as any failure does,
    /// until the new folder is in use.
    @discardableResult
    static func run(from old: URL, root: URL, index: GraphIndex, now: Date, onStep: (Step) throws -> Void = { _ in }) throws -> (folder: URL, report: Report) {
        let folder = root.appendingPathComponent(DataFolder.name, isDirectory: true)
        if DataFolder.isOne(folder) {
            // It has moved already. Only links can be left to do.
            _ = WorkflowServing.repoint(from: old, to: folder)
            return (folder, savedReport(in: folder) ?? Report())
        }
        try DataFolder.checkFree(in: root)
        var report = Report()
        let partial = try emptyPartial(in: root)
        do {
            try fill(partial, from: old, root: root, index: index, now: now, report: &report, onStep: onStep)
            try onStep(.finishing)
            try save(report, in: partial)
            // An empty folder of that name would be in the way. `checkFree` has seen that it's empty.
            if WorkflowServing.exists(folder.path) { try FileManager.default.removeItem(at: folder) }
            try FileManager.default.moveItem(at: partial, to: folder)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }

        // From here the new folder is the one in use.
        do {
            try DataFolder.hideFromGit(folder)
        } catch {
            report.problems.append("\(DataFolder.name) couldn't be kept out of git, so keep it out of commits by hand: \(error.localizedDescription)")
        }
        try? onStep(.links)
        let links = WorkflowServing.repoint(from: old, to: folder)
        report.relinked = links.done
        report.problems += links.problems
        try? onStep(.notes)
        // graphify was the only reader of these copies. Claude Code's own notes stay where they are,
        // and so does the Playbook.
        MemoryCopy.remove(root: root.path)
        PlaybookFile.removeGraphCopy(root: root.path)
        try? save(report, in: folder)
        return (folder, report)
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
        for name in report.moved { try manager.copyItem(at: original(name), to: partial.appendingPathComponent(name)) }
        try onStep(.checking)
        for name in report.moved where !manager.contentsEqual(atPath: original(name).path, andPath: partial.appendingPathComponent(name).path) {
            throw PlaybookError(message: "\(name) changed while it was being copied, so nothing was moved. Try again.")
        }

        try onStep(.leftOut)
        // Asked from the new folder, which has the labels by now. The old one can hold graphify's note
        // of a root that has since been moved.
        let source = GraphSource(outDirectory: partial)
        var leftOut = try LeftOut.now(for: source)
        let isFromGraphify = !report.moved.contains(LeftOut.fileName)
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
    }

    /// What graphify writes, and what Graphitree made from that. None of it is needed again. A star
    /// stands for anything.
    private static let replaced = [
        "graph.json", "graph.json.*", ".graph*", "graph.html", "graph.svg", "graph.graphml", "GRAPH_REPORT.md", "GRAPH_TREE.html", "cypher.txt",
        "manifest.json", "cost.json", "needs_update", ".needs_update", ".vocab.txt", ".rebuild.lock", ".cloud-cta-shown", "cross-repo-graph.json", "merged-graph.json",
        "cache", "obsidian", "wiki", "memory", "reflections", "converted", "transcripts", "downloads",
        "graph.clean.json", "folders", "graphs", MemoryCopy.placesFile, ".gitignore", ".DS_Store",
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

extension DataMove.Report {
    /// The report to read, in parts. An empty part is left out.
    var text: String {
        func part(_ title: String, _ lines: [String]) -> String? { lines.isEmpty ? nil : ([title] + lines.map { "- " + $0 }).joined(separator: "\n") }
        var what: [String] = []
        for (name, files) in DataFolder.contents {
            let found = files.flatMap { file in moved.filter { PathGlob("/" + file).matches($0) } }
            let count = found.contains("curation.jsonl") ? ", with \(carried) still in force" : ""
            if !found.isEmpty { what.append("\(name): \(found.joined(separator: ", "))" + count) }
        }
        if leftOut > 0 { what.append("What's left out of the index: \(leftOut) path\(leftOut == 1 ? "" : "s") from .graphifyignore") }
        if !relinked.isEmpty { what.append("Links to the workflow's skills, in \(relinked.count) repo\(relinked.count == 1 ? "" : "s"): \(relinked.joined(separator: ", "))") }
        return [
            part("What moved", what),
            part("Couldn't be carried over", lost),
            part("No longer needed", notNeeded),
            part("Left in \(DataFolder.oldName), not made by Graphitree or graphify", leftBehind),
            part("To look at", problems),
        ].compactMap { $0 }.joined(separator: "\n\n")
    }
}
