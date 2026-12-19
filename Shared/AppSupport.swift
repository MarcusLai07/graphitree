import Foundation

/// Graphitree's folder in Application Support, which holds its indexes, chats, run and usage logs,
/// the Playbook backup and the graph backups.
enum AppSupport {
    static let folderName = "Graphitree"

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// Where the combined index is.
    static var indexes: URL { root.appendingPathComponent(folderName + "/Indexes", isDirectory: true) }
    /// Where the app, the command and AI tools keep from refreshing one project at the same time.
    static var locks: URL { root.appendingPathComponent(folderName + "/Locks", isDirectory: true) }
}
