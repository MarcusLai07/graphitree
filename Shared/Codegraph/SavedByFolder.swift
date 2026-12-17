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
        try round.run()
        guard !round.stop.isAsked else { throw PlaybookError(message: "Stopped. Nothing was moved, and your old folder is still in use.") }
        let index = try GraphIndex.openCombined(source: round.source, cacheDirectory: round.cacheDirectory)
        let moved = try run(from: old, root: URL(fileURLWithPath: round.source.rootPath, isDirectory: true), index: index, now: now, onStep: onStep)
        SavedByFolder.carry(from: old, to: moved.folder, defaults: defaults, backups: backups, chats: chats)
        return moved
    }
}
