import Foundation

/// The folder Graphitree keeps its own files in: the Playbook, folder labels, separate graphs,
/// cleanup decisions and served skills. It's beside the projects. Before 0.12 they were in
/// graphify's folder, which is still read until they've moved.
enum DataFolder {
    static let name = "graphitree-data", oldName = "graphify-out"
    /// The new folder while the move fills it.
    static let partialName = name + ".partial"
    /// What makes a folder Graphitree's, since there's no `graph.json` in it to look for.
    static let markerName = "graphitree.json", version = 1
    /// The setting that remembers the open one. The old folder has one of its own, which is never
    /// written, so going back to 0.11 opens what it had open.
    static let settingsKey = "dataDirectory", oldSettingsKey = "graphOutDirectory"

    /// What the move carries, and what each is in plain words. A star stands for anything, as in
    /// `playbook.before-import-….json`.
    static let contents: [(name: String, files: [String])] = [
        ("Your Playbook", [PlaybookFile.jsonName, PlaybookFile.markdownName, "playbook.*.json"]),
        ("Folder labels", [FolderFile.fileName]),
        ("Separate graphs", [GraphPlans.fileName]),
        ("Cleanup decisions", ["curation.jsonl"]),
        ("What you left out", [LeftOut.fileName]),
        ("The workflow your repos are served", [WorkflowServing.recordName, WorkflowDraft.fileName, "served"]),
        ("What new repos were given", [Seeds.recordName, Seeds.copiesFolder]),
        ("Folders you moved", [FolderMoves.fileName]),
        ("Notes your AI tools keep", [NotesPlaces.folderName]),
        ("The guide AI tools read", [AgentGuide.fileName]),
    ]
    static let ownFiles = contents.flatMap(\.files)

    /// The names of Graphitree's own files in a folder.
    static func ownFiles(in folder: URL) -> [String] {
        let globs = ownFiles.map { PathGlob("/" + $0) }
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { name in globs.contains { $0.matches(name) } }.sorted()
    }

    static func isOne(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(markerName).path)
    }

    /// Whether it's graphify's folder with something of Graphitree's in it. graphify alone makes one
    /// in any repo it's run in, and that's no use here.
    private static func isOld(_ folder: URL) -> Bool {
        // Some of Graphitree's names, such as `seeds`, could be anyone's. A graph beside them says enough.
        (folder.lastPathComponent == oldName || FileManager.default.fileExists(atPath: folder.appendingPathComponent("graph.json").path))
            && !ownFiles(in: folder).isEmpty
    }

    /// The one kept in a folder of projects: the new one, or the old one until it has moved.
    static func inside(_ root: URL) -> URL? {
        let new = root.appendingPathComponent(name, isDirectory: true), old = root.appendingPathComponent(oldName, isDirectory: true)
        return isOne(new) ? new : (isOld(old) ? old : nil)
    }

    /// The one someone names: the folder itself or the one it's in. The old one's name gives the new
    /// one once there is one, because settings written before the move still say that. The new one's
    /// gives the old one when only that is there, so that it can be moved again.
    static func named(_ path: String) -> URL? {
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        if isOne(folder) { return folder }
        if [oldName, name].contains(folder.lastPathComponent), let beside = inside(folder.deletingLastPathComponent()) { return beside }
        return inside(folder) ?? (isOld(folder) ? folder : nil)
    }

    /// The one the app opens: what's saved, or what's in the usual place. Where there's none yet,
    /// it's where one would be made.
    static func opened(saved: (String) -> String?, home: String) -> URL {
        // In the top folder of the disk, so that where the app was started from never counts.
        GraphLocator.find(cwd: "/", home: home, saved: saved, mapped: { [] }).folder
            ?? URL(fileURLWithPath: home + "/Documents/GitHub", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }

    /// Whether there's one at this path, moved or not. Until there is, nobody has said which
    /// projects to map.
    static func isThere(_ folder: URL) -> Bool { isOne(folder) || isOld(folder) }

    /// Whether a folder's name makes it Graphitree's or graphify's, or a copy of one, so that it's
    /// never taken for a project.
    static func isOwnName(_ folder: String) -> Bool { folder.hasPrefix(name) || folder.hasPrefix(oldName) }

    // MARK: Making it

    /// Makes an empty one, or gives the one that's there.
    @discardableResult
    static func create(in root: URL) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        guard !isOne(folder) else { return folder }
        try checkFree(in: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try mark(folder)
        try hideFromGit(folder)
        return folder
    }

    /// Throws when someone else's folder has the name.
    static func checkFree(in root: URL) throws {
        let folder = root.appendingPathComponent(name)
        guard !isOne(folder), WorkflowServing.exists(folder.path) else { return }
        let inside = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        guard inside?.allSatisfy({ $0 == ".DS_Store" }) != true else { return }
        let there = "There's already a folder called \(name) in \(AgentGuide.abbreviate(root.path))"
        // Two, because one name such as `seeds` could be anyone's.
        if ownFiles(in: folder).count > 1 {
            throw PlaybookError(message: "\(there) with Graphitree's files in it, but its \(markerName) has gone. To use it as it is, put a file of that name in it that says {\"version\": \(version)}. To start from the old folder instead, rename it.")
        }
        throw PlaybookError(message: "\(there), and it isn't Graphitree's. Rename it or move it away first.")
    }

    static func mark(_ folder: URL) throws {
        try JSONEncoder().encode(["version": version]).write(to: folder.appendingPathComponent(markerName), options: .atomic)
    }

    /// Whether git follows graphify's folder here, so someone commits it on purpose.
    static func isOldOneInGit(_ root: URL) -> Bool {
        GitExclude.isInGit(root) && (try? GitExclude.git(["ls-files", "--", oldName], in: root))?.isEmpty == false
    }

    /// Keeps the folder out of git where it's in a repo, as graphify's usually is, so it's never
    /// committed by accident nor read as code. Where git follows graphify's folder, the new one
    /// is left for them to add.
    static func hideFromGit(_ folder: URL) throws {
        let root = folder.deletingLastPathComponent()
        guard GitExclude.isInGit(root) else { return }
        guard !isOldOneInGit(root) else { return }
        // 0 is ignored already and 1 isn't. Anything else is git not working here.
        guard try ProcessRunner.run("/usr/bin/git", ["-C", root.path, "check-ignore", "-q", folder.lastPathComponent + "/"], timeout: 20).status != 0 else { return }
        let url = try WorkflowServing.excludeURL(repo: root.path)
        var text = try GitExclude.text(url)
        if !text.isEmpty { text += text.hasSuffix("\n") ? "\n" : "\n\n" }
        text += "# Graphitree's own folder, so it stays out of git\n" + (try GitExclude.line(for: folder.lastPathComponent, in: root)) + "/\n"
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// What it takes to add a line to a repo's `.git/info/exclude`.
enum GitExclude {
    /// Whether a folder is in a git repo or a worktree, even one git can't read.
    static func isInGit(_ folder: URL) -> Bool {
        var parent = folder.standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: parent.appendingPathComponent(".git").path) { return true }
            if parent.path == "/" { return false }
            parent = parent.deletingLastPathComponent()
        }
    }

    static func git(_ arguments: [String], in folder: URL) throws -> String {
        let result = try ProcessRunner.run("/usr/bin/git", ["-C", folder.path] + arguments, timeout: 20)
        guard result.status == 0 else { throw PlaybookError(message: result.errors.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return result.output
    }

    /// What the exclude file says. One that's there and can't be read isn't taken for an empty one.
    static func text(_ url: URL) throws -> String {
        try AgentSetup.text(at: url.path) ?? ""
    }

    /// The line for something in a folder, which can itself be inside the repo.
    static func line(for name: String, in folder: URL) throws -> String {
        // git gives the folder's path with a slash after it.
        let inside = try git(["rev-parse", "--show-prefix"], in: folder).trimmingCharacters(in: .newlines)
        return "/" + String(inside.flatMap { "\\*?[".contains($0) ? ["\\", $0] : [$0] }) + name
    }
}

// MARK: - Files that can't be read

extension DataFolder {
    /// Stops a save when the file is there and `read` can't make sense of it. Loading takes a file like
    /// that for an empty one, so saving over it would lose decisions nothing can make again.
    static func stopIfUnreadable<Contents>(_ name: String, in folder: URL, read: (Data) throws -> Contents) throws {
        let url = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path), (try? read(Data(contentsOf: url))) == nil else { return }
        throw PlaybookError(message: "\(AgentGuide.abbreviate(url.path)) can't be read, so it wasn't changed. Put it right by hand, or move it away.")
    }
}
