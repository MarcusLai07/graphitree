import Foundation

/// What the app keeps elsewhere under the path of Graphitree's folder. A move changes that path, so
/// without this the Playbook's backup and the scheduled ones would stop, and nothing would say so.
enum SavedByFolder {
    /// Carries it to the new path. What's saved there already is newer and stays.
    static func carry(from old: URL, to new: URL, defaults: UserDefaults = .standard, backups: URL = BackupStore.folder, chats: URL = ChatStore.folder) {
        let settings = PlaybookBackupStore.load(for: old, defaults: defaults)
        if !PlaybookBackupStore.isSaved(for: new, defaults: defaults), settings != PlaybookBackupSettings() {
            PlaybookBackupStore.save(settings, for: new, defaults: defaults)
        }
        ScheduledBackups.rename(old, to: new, in: backups)
        if !FileManager.default.fileExists(atPath: ChatStore.url(for: new, in: chats).path) {
            let turns = ChatStore.load(for: old, in: chats)
            if !turns.isEmpty { ChatStore.save(turns, for: new, in: chats) }
        }
    }
}

extension DataMove {
    /// The whole move, as the app runs it. Every project is indexed first, because a decision about
    /// one item is matched by looking for it. Then the files move, and with them what the app keeps
    /// elsewhere for the folder.
    static func runWhole(from old: URL, round: RefreshRound, now: Date, defaults: UserDefaults = .standard, backups: URL = BackupStore.folder, chats: URL = ChatStore.folder, onStep: (Step) -> Void) throws -> (folder: URL, report: Report) {
        let moved = try FileLock.with(round.locks.appendingPathComponent("move.lock"), until: .now) {
            try round.run()
            guard !round.stop.isAsked else { throw PlaybookError(message: "Stopped. Nothing was moved, and your old folder is still in use.") }
            let index = try GraphIndex.openCombined(source: round.source, cacheDirectory: round.cacheDirectory)
            var moved = try run(from: old, root: URL(fileURLWithPath: round.source.rootPath, isDirectory: true), index: index, now: now, onStep: onStep)
            SavedByFolder.carry(from: old, to: moved.folder, defaults: defaults, backups: backups, chats: chats)
            if let note = playbookWithoutBackup(in: moved.folder, defaults: defaults) { moved.report = change(in: moved.folder) { $0.problems.append(note) } ?? moved.report }
            return moved
        }
        guard let moved else { throw PlaybookError(message: "Another Graphitree is moving these files right now. Wait until it's done, then open this one again.") }
        return moved
    }

    /// The home graph's backup had the Playbook until 0.12, so someone with no other one is told.
    private static func playbookWithoutBackup(in folder: URL, defaults: UserDefaults) -> String? {
        guard let home = GraphPlans.load(from: folder)?.first(where: \.isHome), home.backup.destination != .none, !PlaybookFile.load(from: folder).isEmpty,
              PlaybookBackupStore.load(for: folder, defaults: defaults).remote.isEmpty else { return nil }
        return "\(home.name)'s backups no longer have your Playbook, and it has no backup of its own. Set one up in the Playbook."
    }

    /// Goes on with a move that was cut off after the files had moved, or whose last screen was never
    /// closed. Gives the report to show, or nil when there's nothing left to do or say.
    static func resume(in folder: URL, defaults: UserDefaults = .standard, backups: URL = BackupStore.folder, chats: URL = ChatStore.folder) -> Report? {
        let root = folder.deletingLastPathComponent(), old = root.appendingPathComponent(DataFolder.oldName, isDirectory: true)
        guard DataFolder.isOne(folder), var report = savedReport(in: folder), !report.isClosed else { return nil }
        // With the old folder gone there's nothing to go on with, and still something to read.
        guard DataFolder.isThere(old) else { return report }
        finish(folder, from: old, root: root, report: &report)
        SavedByFolder.carry(from: old, to: folder, defaults: defaults, backups: backups, chats: chats)
        return report
    }
}
