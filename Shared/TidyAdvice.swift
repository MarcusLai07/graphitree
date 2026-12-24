import Foundation

// Tidy Up's advice: for each suggestion, what to keep, what can go, and why. Nothing is deleted
// without the person confirming one item, and a repo is offered for deletion only when nothing in
// it would be lost: every change committed, every commit on a remote.

/// What deleting a repo would lose, from git.
struct RepoCheck: Equatable, Sendable {
    /// Files changed or added and not committed.
    var uncommitted = 0
    /// Commits on any branch that aren't on any remote.
    var unpushed = 0
    /// Commits only a tag holds. Whether a tag was pushed can't be told without asking the remote.
    var onlyTagged = 0
    /// Commits a worktree has checked out that no branch or tag holds, so they'd go with it.
    var onNoBranch = 0
    /// What git ignores, less what tools make again. No remote and no other checkout has it.
    var ignored: [String] = []
    var stashes = 0
    var hasRemote = false
    var lastCommit: Date?
    var branch: String?
    /// A git worktree: its branches and stashes live in its main repo.
    var isWorktree = false
    /// Git couldn't say what's in it.
    var isUnread = false

    /// What would be lost, in words. Empty when everything is safe elsewhere.
    var losses: [String] {
        if isUnread { return ["git can't read it"] }
        var lines: [String] = []
        if uncommitted > 0 { lines.append("\(uncommitted) changed file\(uncommitted == 1 ? "" : "s") not committed") }
        func commits(_ count: Int) -> String { "\(count) commit\(count == 1 ? "" : "s")" }
        if isWorktree {
            if onNoBranch > 0 { lines.append("\(commits(onNoBranch)) on no branch") }
        } else {
            if !hasRemote {
                lines.append("no remote: this is the only copy")
            } else {
                if unpushed > 0 { lines.append("\(commits(unpushed)) not pushed") }
                if onlyTagged > 0 { lines.append("\(commits(onlyTagged)) only a tag holds, which may not be pushed") }
            }
            if stashes > 0 { lines.append("\(stashes) stash\(stashes == 1 ? "" : "es")") }
        }
        if !ignored.isEmpty {
            let more = ignored.count > 3 ? " and \(ignored.count - 3) more" : ""
            lines.append("\(ignored.count) file\(ignored.count == 1 ? "" : "s") git ignores: \(ignored.prefix(3).joined(separator: ", "))\(more)")
        }
        return lines
    }

    var canDelete: Bool { losses.isEmpty }

    /// Ignored files a tool or Finder makes again.
    private static let madeAgain: Set<String> = StackScan.skippedFolders.union([".DS_Store", "__pycache__", ".pytest_cache", ".swc", ".eslintcache"])

    /// The same for a project's index, whose files git lists one by one. A link holds nothing itself.
    private static func isNoLoss(_ file: String, in repo: String) -> Bool {
        if madeAgain.contains((file as NSString).lastPathComponent) || file.split(separator: "/").contains(Substring(ProjectDatabase.folderName)) { return true }
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: repo + "/" + file)) != nil
    }

    /// Asks git about a repo. One git can't answer for is never offered for deletion.
    static func run(_ path: String, isWorktree: Bool = false) -> RepoCheck {
        func git(_ arguments: [String]) -> String? {
            guard let result = try? ProcessRunner.run("/usr/bin/git", ["-C", path] + arguments, timeout: 20), result.status == 0 else { return nil }
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func lines(_ text: String?) -> Int { text.map { $0.split(separator: "\n").count } ?? 0 }
        var check = RepoCheck(isWorktree: isWorktree)
        // A repo with no commits yet has no HEAD to count from.
        let head = git(["rev-parse", "--verify", "--quiet", "HEAD"]) == nil ? [] : ["HEAD"]
        func commits(_ revisions: [String]) -> Int? { git(["rev-list", "--count"] + revisions).flatMap(Int.init) }
        // Someone can have untracked files turned off in their own settings.
        guard let status = git(["status", "--porcelain", "--untracked-files=normal"]),
              let withIgnored = git(["status", "--porcelain", "--untracked-files=normal", "--ignored=matching", "-z"]),
              let unpushed = commits(head + ["--branches", "--not", "--remotes"]),
              let onlyTagged = commits(["--tags", "--not"] + head + ["--branches", "--remotes"]),
              let onNoBranch = commits(head + ["--not", "--branches", "--tags", "--remotes"])
        else {
            check.isUnread = true
            return check
        }
        check.uncommitted = lines(status)
        check.ignored = withIgnored.split(separator: "\0").filter { $0.hasPrefix("!! ") }.map { String($0.dropFirst(3)) }.filter { !isNoLoss($0, in: path) }.sorted()
        check.hasRemote = !(git(["remote"]) ?? "").isEmpty
        (check.unpushed, check.onlyTagged, check.onNoBranch) = (unpushed, onlyTagged, onNoBranch)
        check.stashes = lines(git(["stash", "list"]))
        check.lastCommit = (git(["log", "-1", "--format=%ct"]).flatMap(TimeInterval.init)).map(Date.init(timeIntervalSince1970:))
        check.branch = git(["rev-parse", "--abbrev-ref", "HEAD"])
        return check
    }
}

/// One clone of a repo, with what git says about it.
struct CloneFacts: Equatable, Sendable {
    let path: String
    let check: RepoCheck
    /// The repo's name from its remote, such as `weather-widget`.
    let remoteName: String?
    let isInGraph: Bool
}

enum TidyAdvice {
    /// Of several clones of one repo, the one to keep and what makes it the one. The main checkout
    /// wins over a worktree, then the one in the graph, then the one named like the repo, then the
    /// one with the newest commit.
    static func keeper(of clones: [CloneFacts]) -> (path: String, reasons: [String])? {
        guard !clones.isEmpty else { return nil }
        let newest = clones.compactMap(\.check.lastCommit).max()
        func score(_ clone: CloneFacts) -> Int {
            var score = 0
            if !clone.check.isWorktree { score += 8 }
            if clone.isInGraph { score += 4 }
            if let name = clone.remoteName, (clone.path as NSString).lastPathComponent.lowercased() == name.lowercased() { score += 2 }
            if let newest, clone.check.lastCommit == newest { score += 1 }
            return score
        }
        let ranked = clones.sorted { score($0) != score($1) ? score($0) > score($1) : $0.path < $1.path }
        let best = ranked[0]
        var reasons: [String] = []
        if !best.check.isWorktree && clones.contains(where: \.check.isWorktree) { reasons.append("the main checkout") }
        if best.isInGraph && clones.contains(where: { !$0.isInGraph }) { reasons.append("already in the graph") }
        if let name = best.remoteName, (best.path as NSString).lastPathComponent.lowercased() == name.lowercased() { reasons.append("named like the repo") }
        if let newest, best.check.lastCommit == newest, let date = best.check.lastCommit { reasons.append("newest commit, \(shortDate(date))") }
        return (best.path, reasons)
    }

    /// Why a clone isn't the one to keep, as a sentence.
    static func whyNot(_ clone: CloneFacts) -> String {
        var parts: [String] = []
        if clone.check.isWorktree { parts.append("a worktree") }
        if !clone.isInGraph { parts.append("left out of the graph") }
        if let date = clone.check.lastCommit { parts.append("last commit \(shortDate(date))") }
        if let branch = clone.check.branch, branch != "HEAD" { parts.append("on \(branch)") }
        guard let first = parts.first else { return "" }
        parts[0] = first.prefix(1).uppercased() + first.dropFirst()
        return parts.joined(separator: ", ") + "."
    }

    /// `weather-widget` from any form of a GitHub remote.
    static func repoName(fromRemote remote: String?) -> String? {
        guard let remote else { return nil }
        let last = remote.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
        let name = last.hasSuffix(".git") ? String(last.dropLast(4)) : last
        return name.isEmpty ? nil : name
    }

    /// How a loose file compares with its copy inside a project.
    enum CopyVerdict: Equatable, Sendable {
        /// Byte for byte the same, so the loose one can go.
        case identical
        /// Different contents. `looseIsNewer` says which was changed last.
        case differs(looseIsNewer: Bool)
        case missing
    }

    static func compare(loose: String, copy: String) -> CopyVerdict {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: loose), fileManager.fileExists(atPath: copy) else { return .missing }
        if fileManager.contentsEqual(atPath: loose, andPath: copy) { return .identical }
        let looseDate = (try? fileManager.attributesOfItem(atPath: loose)[.modificationDate] as? Date) ?? .distantPast
        let copyDate = (try? fileManager.attributesOfItem(atPath: copy)[.modificationDate] as? Date) ?? .distantPast
        return .differs(looseIsNewer: looseDate > copyDate)
    }

    static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}
