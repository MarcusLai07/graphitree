import CryptoKit
import Foundation

/// Keeps the codegraph index of one project current, or of one worktree.
///
/// codegraph looks in the folders above when a project has no index it can read, and reports
/// success. In a worktree that's the main checkout. So its exit code is never enough here: what
/// counts is whether this folder's own index opens afterwards.
struct ProjectIndex: Sendable {
    enum Refresh: Equatable, Sendable {
        case ready
        /// It worked, and codegraph can read none of what's here.
        case noCode
        /// It didn't work, and the index from this date still answers.
        case old(Date, why: String)
        /// A first index that carries on by itself.
        case stillIndexing
        case failed(String)
    }

    static let folderName = ProjectDatabase.folderName

    /// A project's, or a worktree's.
    let folder: URL
    let program: CodegraphProgram
    /// Where the app, the command and AI tools keep out of each other's way.
    let locks: URL

    /// When this last worked. The date of a file in the index's folder is the only record of it.
    var refreshedAt: Date? { date(of: "refreshed") }

    /// Updates the index, or makes it, within `wait` seconds, or `firstWait` for one that isn't
    /// finished yet. That covers waiting for another refresh of the same project too.
    func refresh(leftOut: [String], rebuild: Bool = false, wait: TimeInterval = 20, firstWait: TimeInterval = 120) -> Refresh {
        let asked = Date.now
        let update = asked.addingTimeInterval(wait), first = asked.addingTimeInterval(firstWait)
        let patterns = leftOut.map(Self.fromFolder)
        let hasIndex = (try? look().get()) != nil
        let result = locked(until: hasIndex && !rebuild ? update : first) { () -> Refresh in
            do {
                let files = try upToDate(since: asked, patterns, rebuild: rebuild) ?? bringUpToDate(patterns, rebuild: rebuild, by: update, firstBy: first)
                return files.isEmpty ? .noCode : .ready
            } catch let ended as Ended {
                return ended.refresh
            } catch {
                return .failed(error.localizedDescription)
            }
        }
        return result ?? old(why: Self.tookTooLong) ?? .stillIndexing
    }

    /// Deletes the index, and a `codegraph.json` Graphitree wrote. The code isn't touched.
    func remove(wait: TimeInterval = 20) throws {
        let isDone: Void? = try locked(until: .now.addingTimeInterval(wait)) {
            try removeIndex()
            if settings.isOurs { try FileManager.default.removeItem(at: settingsURL) }
            // A line left in git's exclude file does no harm, so it doesn't stop the rest.
            try? setHidden(false)
        }
        if isDone == nil { throw PlaybookError(message: "\(folder.lastPathComponent) is being indexed, so its index wasn't removed. Try again in a minute.") }
    }

    // MARK: Running codegraph

    /// What a refresh comes to when it ends before its last step.
    private struct Ended: Error {
        let refresh: Refresh
    }

    /// The files in the index, when another process brought it up to date while this one waited,
    /// and by the same list of what's left out. A date still to come is from before the Mac's clock
    /// was put right, and says nothing.
    private func upToDate(since asked: Date, _ patterns: [String], rebuild: Bool) -> [String]? {
        guard !rebuild, let date = refreshedAt, date > asked, date <= .now, let files = try? look().get() else { return nil }
        switch settings {
        case .ours(let written): return written == Self.asGitReads(patterns) ? files : nil
        case .none: return Self.isAny(files, in: patterns) ? nil : files
        case .theirs: return files
        }
    }

    private func bringUpToDate(_ patterns: [String], rebuild: Bool, by deadline: Date, firstBy firstDeadline: Date) throws -> [String] {
        // Where the list changed, codegraph has to know before it reads the project. Not being able
        // to say so doesn't stop the refresh, here or below: the map and searches hide those paths.
        if case .ours(let written) = settings, written != Self.asGitReads(patterns) { try? patterns.isEmpty ? removeSettings() : writeSettings(patterns) }

        let update = ["sync", "."], firstIndex = ["init", "--local-only", "--yes", "."]
        var files: [String]
        var limit = firstDeadline
        switch look() {
        case .success where !rebuild:
            limit = deadline
            files = try run(update, by: limit)
        case .failure(.unfinished) where !rebuild || isLeftRunning:
            // An update finishes one that was stopped. It's never deleted while something else may
            // be writing it. What's left to do can be most of a first index, so it gets as long.
            files = try run(update, by: limit)
        case .failure(.missing):
            files = try run(firstIndex, by: limit)
        case .success, .failure(.unfinished), .failure(.damaged), .failure(.otherLayout):
            try removeIndex()
            files = try run(firstIndex, by: limit)
        }

        // Only a project where something would be indexed that's left out gets a settings file.
        if case .none = settings, Self.isAny(files, in: patterns), (try? writeSettings(patterns)) != nil {
            files = try run(update, by: limit)
        }
        try? FileManager.default.removeItem(at: file(Self.leftRunning))
        try? Data().write(to: file("refreshed"), options: .atomic)
        return files
    }

    /// Runs codegraph, and gives the files in this folder's index when that worked.
    private func run(_ arguments: [String], by deadline: Date) throws -> [String] {
        let run: CodegraphRun
        do { run = try program.run(arguments, folder, max(0, deadline.timeIntervalSinceNow)) } catch {
            throw Ended(refresh: old(why: Self.couldNot) ?? .failed(error.localizedDescription))
        }
        if run.isStillRunning {
            try? Data().write(to: file(Self.leftRunning), options: .atomic)
            throw Ended(refresh: .stillIndexing)
        }
        let found = look()
        if case .success(let files) = found, run.status == 0, !run.timedOut { return files }
        if let old = old(why: run.timedOut ? Self.tookTooLong : Self.couldNot) { throw Ended(refresh: old) }
        if found == .failure(.unfinished), isLeftRunning { throw Ended(refresh: .stillIndexing) }
        throw Ended(refresh: .failed(Self.reason(run, found)))
    }

    private static let couldNot = "codegraph couldn't update it"
    static let tookTooLong = "it took too long"

    /// The last index, where it opens and is known to have worked.
    private func old(why: String) -> Refresh? {
        guard case .success = look(), let date = refreshedAt else { return nil }
        return .old(date, why: why)
    }

    /// Why there's no index to read after a run: codegraph's own last line, unless it said it worked.
    private static func reason(_ run: CodegraphRun, _ found: Result<[String], ProjectDatabase.Problem>) -> String {
        if case .failure(.otherLayout(let layout)) = found {
            return "codegraph wrote its index in layout \(layout), which this version of Graphitree can't read."
        }
        if run.timedOut { return "codegraph took too long, so it was stopped." }
        if run.status == 0 { return "codegraph finished, but the index here can't be read." }
        let lines = (run.output + "\n" + run.errors).components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.last { !$0.isEmpty } ?? "codegraph stopped without saying why."
    }

    // MARK: One at a time

    /// Does the work while no other process refreshes the same folder, or gives nil when one still
    /// is at the deadline. Where a lock can't be made, as for a tool that may only read, the work
    /// goes on without one.
    private func locked<T>(until deadline: Date, _ work: () throws -> T) rethrows -> T? {
        try? FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true)
        let descriptor = open(lock.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { return try work() }
        // Closing it lets the lock go.
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let problem = errno
            guard problem == EWOULDBLOCK || problem == EINTR else { break }
            guard Date.now < deadline else { return nil }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return try work()
    }

    /// Named after the folder's true path, so it's the same one however the path is written.
    private var lock: URL {
        var path = folder.path
        if let real = realpath(path, nil) {
            path = String(cString: real)
            free(real)
        }
        let name = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return locks.appendingPathComponent(name + ".lock")
    }

    // MARK: The index in this folder

    private func file(_ name: String) -> URL {
        folder.appendingPathComponent(Self.folderName, isDirectory: true).appendingPathComponent(name)
    }

    private func date(of name: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file(name).path))?[.modificationDate] as? Date
    }

    /// Marks a first index that was left to finish. Until it has, an update is refused, and that
    /// isn't a failure.
    private static let leftRunning = "left-running"

    /// Whether that index can still be at it. Nothing says when one dies, and an hour is far more
    /// than any project needs.
    private var isLeftRunning: Bool {
        (date(of: Self.leftRunning) ?? .distantPast).timeIntervalSinceNow > -3600
    }

    /// The files in this folder's own index, or why it can't be read.
    private func look() -> Result<[String], ProjectDatabase.Problem> {
        do {
            return .success(try ProjectDatabase(folder: folder).files())
        } catch {
            // A damaged index gets deleted, so one that only might be isn't called that.
            return .failure(error as? ProjectDatabase.Problem ?? .unfinished)
        }
    }

    /// Deletes `.graphitree` here and nothing else. Where that's a link, only the link goes.
    private func removeIndex() throws {
        let index = folder.appendingPathComponent(Self.folderName)
        guard (try? FileManager.default.attributesOfItem(atPath: index.path)) != nil else { return }
        try FileManager.default.removeItem(at: index)
    }
}

// MARK: - What's left out of it

extension ProjectIndex {
    /// The project's `codegraph.json`, which is how codegraph is told what to leave out.
    private enum Settings {
        case none
        /// Written by Graphitree, with these patterns, `asGitReads`.
        case ours([String])
        /// The repo's own, or one that can't be read. It's never changed.
        case theirs

        var isOurs: Bool { if case .ours = self { true } else { false } }
    }

    private static let settingsName = "codegraph.json"
    private static let author = "Written by Graphitree"
    private var settingsURL: URL { folder.appendingPathComponent(Self.settingsName) }
    private var settings: Settings { Self.settings(in: folder) }

    private static func settings(in folder: URL) -> Settings {
        let url = folder.appendingPathComponent(settingsName)
        guard (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil else { return .none }
        guard let data = try? Data(contentsOf: url), let found = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              found["_graphitree"] as? String == author else { return .theirs }
        return .ours(found["exclude"] as? [String] ?? [])
    }

    private static func isAny(_ files: [String], in patterns: [String]) -> Bool {
        let globs = patterns.map(PathGlob.init)
        return files.contains { file in globs.contains { $0.matches(file) } }
    }

    /// A `PathGlob` with a slash in it starts at the project's folder. git would take `gen/` for that
    /// folder at any depth, so a slash in front says which one is meant.
    private static func fromFolder(_ pattern: String) -> String {
        pattern.contains("/") && !pattern.hasPrefix("/") && !pattern.hasPrefix("**/") ? "/" + pattern : pattern
    }

    /// The patterns as codegraph's settings need them. It reads them as git does, where brackets and
    /// a question mark stand for one letter. In a `PathGlob` only a star means anything but itself.
    private static func asGitReads(_ patterns: [String]) -> [String] {
        patterns.map { pattern in
            let escaped = String(pattern.flatMap { "\\[]?".contains($0) ? ["\\", $0] : [$0] })
            return escaped.hasPrefix("!") || escaped.hasPrefix("#") ? "\\" + escaped : escaped
        }
    }

    private func writeSettings(_ patterns: [String]) throws {
        // First, so git never sees the file. If that can't be done, it isn't written.
        try setHidden(true)
        let data = try JSONSerialization.data(withJSONObject: ["_graphitree": Self.author, "exclude": Self.asGitReads(patterns)] as [String: Any], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: settingsURL, options: .atomic)
    }

    private func removeSettings() throws {
        try FileManager.default.removeItem(at: settingsURL)
        try setHidden(false)
    }

    private static let excludeHeader = "# codegraph's settings, written by Graphitree, so they stay out of git"

    /// Adds the line that keeps `codegraph.json` out of git, or takes it away, in the repo's
    /// `.git/info/exclude`. Every worktree of a repo shares that file, so the line stays while any
    /// of them still has settings Graphitree wrote.
    private func setHidden(_ isHidden: Bool) throws {
        guard isInGit else { return }
        let url = try WorkflowServing.excludeURL(repo: folder.path)
        // An exclude file that's there and can't be read isn't taken for an empty one.
        let text = FileManager.default.fileExists(atPath: url.path) ? try String(contentsOf: url, encoding: .utf8) : ""
        // The project can be a folder inside the repo. git gives its path with a slash after it.
        let inside = try git("rev-parse", "--show-prefix").trimmingCharacters(in: .newlines)
        let line = "/" + String(inside.flatMap { "\\*?[".contains($0) ? ["\\", $0] : [$0] }) + Self.settingsName

        var lines = text.components(separatedBy: "\n")
        let header = lines.firstIndex(of: Self.excludeHeader)
        var ours = header.map { Array(lines[($0 + 1)...].prefix { $0.hasPrefix("/") && $0.hasSuffix(Self.settingsName) }) } ?? []
        guard ours.contains(line) != isHidden else { return }
        if !isHidden {
            let checkouts = try git("worktree", "list", "--porcelain").components(separatedBy: "\n").filter { $0.hasPrefix("worktree ") }.map { $0.dropFirst("worktree ".count) }
            let isStillUsed = checkouts.contains { Self.settings(in: URL(fileURLWithPath: "\($0)/\(inside)")).isOurs }
            guard !isStillUsed else { return }
        }

        if let header {
            let start = header > 0 && lines[header - 1].isEmpty ? header - 1 : header
            lines.removeSubrange(start...(header + ours.count))
        }
        while lines.last == "" { lines.removeLast() }
        ours = isHidden ? ours + [line] : ours.filter { $0 != line }
        if !ours.isEmpty { lines += (lines.isEmpty ? [] : [""]) + [Self.excludeHeader] + ours }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).write(to: url, atomically: true, encoding: .utf8)
    }

    /// Whether the folder is in a git repo or a worktree, even one git can't read.
    private var isInGit: Bool {
        var parent = folder.standardizedFileURL
        while true {
            if FileManager.default.fileExists(atPath: parent.appendingPathComponent(".git").path) { return true }
            if parent.path == "/" { return false }
            parent = parent.deletingLastPathComponent()
        }
    }

    private func git(_ arguments: String...) throws -> String {
        let result = try ProcessRunner.run("/usr/bin/git", ["-C", folder.path] + arguments, timeout: 20)
        guard result.status == 0 else { throw PlaybookError(message: result.errors.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return result.output
    }
}
