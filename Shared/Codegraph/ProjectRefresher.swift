import Foundation

/// Refreshes projects and copies each into the combined index. Only main checkouts come here: a
/// worktree is refreshed by itself (`ProjectIndex`), and never joins the others.
struct ProjectRefresher {
    let index: GraphIndex
    let program: CodegraphProgram
    let locks: URL
    var rules: RuleSet
    var leftOut: LeftOut

    /// `project` is its path from the graph's root, such as `work/shop`.
    func refresh(_ project: String, at folder: URL, rebuild: Bool = false, wait: TimeInterval = 20, firstWait: TimeInterval = 120) -> ProjectIndex.Refresh {
        refreshed(project, at: folder, rebuild: rebuild, wait: wait, firstWait: firstWait).result
    }

    /// Also says whether the combined index has it too. In a sandbox it can't always be written.
    private func refreshed(_ project: String, at folder: URL, rebuild: Bool = false, wait: TimeInterval, firstWait: TimeInterval) -> (result: ProjectIndex.Refresh, isCopied: Bool) {
        let own = ProjectIndex(folder: folder, program: program, locks: locks)
        let result = own.refresh(leftOut: leftOut.patterns(for: project), rebuild: rebuild, wait: wait, firstWait: firstWait)
        var isCopied = true
        switch result {
        case .ready, .noCode:
            isCopied = copy(project, own)
        case .old(_, let why):
            // The last index can be newer than the copy, when it was refreshed from a sandbox.
            isCopied = copy(project, own)
            markFailed(project, why)
        case .failed(let why):
            markFailed(project, why)
        case .stillIndexing:
            break
        }
        return (result, isCopied)
    }

    /// Refreshes projects in order, until `within` seconds have passed. One refreshed less than
    /// `fresherThan` seconds ago is only copied, and only where the copy isn't the same. `onEach`
    /// hears about each that was refreshed. Gives the ones time ran out for, before or during, and
    /// the ones that couldn't be copied.
    func refresh(
        _ projects: [(project: String, folder: URL)], within: TimeInterval?, fresherThan: TimeInterval?,
        onEach: (String, ProjectIndex.Refresh) -> Void
    ) -> [String] {
        let deadline = within.map { Date.now.addingTimeInterval($0) }
        var notReached: [String] = []
        for (project, folder) in projects {
            let own = ProjectIndex(folder: folder, program: program, locks: locks)
            // A date in the future, after a change of the Mac's clock, says nothing.
            let isFresh = abs((own.refreshedAt ?? .distantPast).timeIntervalSinceNow) < fresherThan ?? 0
            if isFresh, isCopied(project, own) { continue }
            let left = deadline?.timeIntervalSinceNow ?? .infinity
            // A first index can't be done in a moment, and stopping one helps nobody.
            guard left > (own.refreshedAt == nil ? 5 : 0) else {
                notReached.append(project)
                continue
            }
            if isFresh {
                if !copy(project, own) { notReached.append(project) }
                continue
            }
            let (result, isCopied) = refreshed(project, at: folder, wait: min(left, 20), firstWait: min(left, 120))
            onEach(project, result)
            switch result {
            case .stillIndexing, .old(_, why: ProjectIndex.tookTooLong): notReached.append(project)
            case .ready, .noCode, .old, .failed: if !isCopied { notReached.append(project) }
            }
        }
        return notReached
    }

    /// Copies a project in from its own index, and says whether that worked. When only its date
    /// moved on, only that is written.
    private func copy(_ project: String, _ own: ProjectIndex) -> Bool {
        do {
            let date = own.refreshedAt ?? .now
            let database = try ProjectDatabase(folder: own.folder)
            guard try !database.files().isEmpty else {
                try index.mark(project, .noCode, at: date)
                return true
            }
            // Before the items: see `stamp`.
            let stamp = try stamp(of: database, project)
            if try status(of: project)?.stamp == stamp {
                try index.mark(project, .ready, at: date)
            } else {
                try index.store(database.items(project: project).leavingOut(leftOut.patterns(for: project)), stamp: stamp, at: date, rules: rules, codegraphVersion: database.codegraphVersion())
            }
            return true
        } catch {
            markFailed(project, error.localizedDescription)
            return false
        }
    }

    /// In a sandbox this can't be written either. The last copy then stays, with its date.
    private func markFailed(_ project: String, _ why: String) { try? index.mark(project, .failed, at: .now, problem: why) }

    private func isCopied(_ project: String, _ own: ProjectIndex) -> Bool {
        do {
            guard let status = try status(of: project) else { return false }
            let database = try ProjectDatabase(folder: own.folder)
            return try status.state == .noCode ? database.files().isEmpty : status.stamp == stamp(of: database, project)
        } catch { return false }
    }

    /// What's left out counts too: it can change without any file changing.
    private func stamp(of database: ProjectDatabase, _ project: String) throws -> String {
        try ([database.stamp()] + leftOut.patterns(for: project)).joined(separator: ", less ")
    }

    private func status(of project: String) throws -> ProjectStatus? {
        try index.projectStatuses().first { $0.project == project }
    }
}
