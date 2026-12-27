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
    /// Commits only a tag holds that no remote has.
    var onlyTagged = 0
    /// Commits a worktree has checked out that no branch or tag holds, so they'd go with it.
    var onNoBranch = 0
    /// What git ignores, less what tools make again. No remote and no other checkout has it.
    var ignored: [String] = []
    /// Files git was told not to look at (skip-worktree, assume-unchanged), so it says nothing of
    /// changes in them.
    var unwatched: [String] = []
    /// What each submodule would lose, in words.
    var inSubmodules: [String] = []
    /// Worktrees made from this repo. They hold no history of their own, so they'd stop working.
    var worktrees = 0
    var stashes = 0
    var hasRemote = false
    /// Whether a remote said what it has. What git kept from the last fetch can be long gone.
    var isRemoteThere = false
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
            } else if !isRemoteThere {
                lines.append("its remote doesn't answer, so what's there can't be told")
            } else {
                if unpushed > 0 { lines.append("\(commits(unpushed)) not pushed") }
                if onlyTagged > 0 { lines.append("\(commits(onlyTagged)) only a tag holds, and the tag isn't pushed") }
            }
            if worktrees > 0 { lines.append("\(worktrees) worktree\(worktrees == 1 ? " that stops" : "s that stop") working without it") }
            if stashes > 0 { lines.append("\(stashes) stash\(stashes == 1 ? "" : "es")") }
        }
        func files(_ names: [String], _ what: String) {
            guard !names.isEmpty else { return }
            let more = names.count > 3 ? " and \(names.count - 3) more" : ""
            lines.append("\(names.count) file\(names.count == 1 ? "" : "s") git \(what): \(names.prefix(3).joined(separator: ", "))\(more)")
        }
        files(ignored, "ignores")
        files(unwatched, "was told not to look at")
        return lines + inSubmodules
    }

    var canDelete: Bool { losses.isEmpty }

    /// Ignored files a tool or Finder makes again.
    private static let madeAgain: Set<String> = StackScan.skippedFolders.union([
        ".DS_Store", "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox", ".coverage", "htmlcov", ".ipynb_checkpoints",
        ".swc", ".eslintcache", "next-env.d.ts", ".svelte-kit", ".astro", ".expo", "test-results", "npm-debug.log",
        "xcuserdata", ".swiftpm", ".gradle", ".dart_tool", "obj",
    ])
    private static let madeAgainEndings = [".tsbuildinfo", ".pyc", ".egg-info"]

    /// The same for a project's index, whose files git lists one by one. A link holds nothing itself.
    private static func isNoLoss(_ file: String, in repo: String) -> Bool {
        let name = (file as NSString).lastPathComponent
        if madeAgain.contains(name) || madeAgainEndings.contains(where: name.hasSuffix) || file.split(separator: "/").contains(Substring(ProjectDatabase.folderName)) { return true }
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: repo + "/" + file)) != nil
    }

    /// Keeps git from asking for a password, in a terminal or a window: no answer will do.
    private static let neverAsk = ["GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "", "SSH_ASKPASS_REQUIRE": "never", "GCM_INTERACTIVE": "never"]

    /// Asks git about a repo, and its remotes what they have. One git can't answer for is never
    /// offered for deletion. A submodule goes with the `outer` repo it's in.
    static func run(_ path: String, isWorktree: Bool = false, in outer: String? = nil) -> RepoCheck {
        func git(_ arguments: [String], timeout: TimeInterval = 20) -> String? {
            guard let result = try? RepoGit.run(arguments, in: path, environment: neverAsk, timeout: timeout), result.status == 0 else { return nil }
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func lines(_ text: String) -> [String] { text.split(separator: "\n").map(String.init) }
        func names(_ text: String) -> [String] { text.split(separator: "\0").map(String.init) }
        var check = RepoCheck(isWorktree: isWorktree)
        // A repo with no commits yet has no HEAD to count from.
        let head = git(["rev-parse", "--verify", "--quiet", "HEAD"]).map { [$0] } ?? []
        // Someone can have untracked files turned off in their own settings.
        guard let status = git(["status", "--porcelain", "--untracked-files=normal"]),
              let withIgnored = git(["status", "--porcelain", "--untracked-files=normal", "--ignored=matching", "-z"]),
              let watched = git(["ls-files", "-v", "-z"]), let staged = git(["ls-files", "--stage", "-z"]),
              let stashes = git(["stash", "list"]), let remotes = git(["remote"]), let worktrees = git(["worktree", "list", "--porcelain"]),
              // The name comes last: it can start or end with a letter that joins the one next to it.
              let refs = git(["for-each-ref", "--format=%(objectname) %(refname)"]).map({ lines($0).map { $0.split(separator: " ", maxSplits: 1).map(String.init) } })
        else {
            check.isUnread = true
            return check
        }
        check.uncommitted = lines(status).count
        check.ignored = names(withIgnored).filter { $0.hasPrefix("!! ") }.map { String($0.dropFirst(3)) }.filter { !isNoLoss($0, in: path) }.sorted()
        // A lowercase letter is assume-unchanged, and S skip-worktree. A sparse checkout has those
        // too, without the file.
        check.unwatched = names(watched).filter { $0.first?.isLowercase == true || $0.first == "S" }.map { String($0.dropFirst(2)) }
            .filter { FileManager.default.fileExists(atPath: path + "/" + $0) }.sorted()
        check.stashes = lines(stashes).count
        // One whose folder is gone already is "prunable".
        check.worktrees = isWorktree ? 0 : worktrees.components(separatedBy: "\n\n").dropFirst().filter { !$0.contains("\nprunable") }.count
        for name in names(staged) where name.hasPrefix("160000 ") {
            let inner = String(name.drop { $0 != "\t" }.dropFirst())
            guard FileManager.default.fileExists(atPath: path + "/" + inner + "/.git") else { continue }
            check.inSubmodules += run(path + "/" + inner, in: outer ?? path).losses.map { "in \(inner): \($0)" }
        }

        // What the remotes have at this moment, which the last fetch can't say: a branch can be gone,
        // or have been pushed over. A worktree's commits stay in its main repo.
        check.hasRemote = !remotes.isEmpty
        func tips(_ start: String) -> [String] { refs.filter { $0[1].hasPrefix(start) }.map { $0[0] } }
        let branches = tips("refs/heads/"), tags = tips("refs/tags/")
        let names = Set(refs.map { $0[1] }), here = Set(refs.map { $0[0] } + head)
        var pushed = Set(isWorktree ? tips("refs/remotes/") : []), changed: [String: [String: String]] = [:]
        let asked = isWorktree || remotes.isEmpty ? nil : try? RemoteGit(for: path, tips: refs.map { ($0[1], $0[0]) })
        /// With an address, it goes to that remote.
        func ask(_ arguments: [String], at address: String?, without gone: String? = nil, timeout: TimeInterval = 20) -> String? {
            guard let result = try? asked?.run(arguments, at: address, without: gone, environment: neverAsk, timeout: timeout), result.status == 0 else { return nil }
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var isFetched = false
        for remote in isWorktree ? [] : lines(remotes) {
            // A remote inside this repo would go with it, so it doesn't count.
            guard let address = RemoteGit.address(of: remote, in: path),
                  let listed = ask(["ls-remote", "--heads", "--tags", RemoteGit.name], at: address, without: outer ?? path, timeout: 15) else { continue }
            check.isRemoteThere = true
            for line in lines(listed) {
                let parts = line.split(separator: "\t").map(String.init)
                guard parts.count == 2 else { continue }
                if here.contains(parts[0]) {
                    pushed.insert(parts[0])
                } else if parts[1].hasPrefix("refs/heads/"), names.contains("refs/remotes/\(remote)/" + parts[1].dropFirst("refs/heads/".count)) {
                    changed[remote, default: [:]][parts[1]] = parts[0]
                }
            }
        }
        /// How many commits only the first ones hold, less what's at a remote.
        func commits(_ from: [String], notIn others: [String] = []) -> Int? {
            guard !from.isEmpty else { return 0 }
            let count = ["rev-list", "--count"] + Set(from).sorted() + ["--not"] + pushed.union(others).sorted()
            return (isFetched ? ask(count, at: nil) : git(count)).flatMap(Int.init)
        }
        // Only the commits in the branches that changed can tell whether they still have the rest. They're
        // fetched for that, and nothing in this repo changes.
        if !changed.isEmpty, commits(head + branches + tags) != 0 {
            for (remote, tips) in changed {
                let quietly = ["fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "--no-write-fetch-head", "--filter=tree:0", RemoteGit.name]
                if ask(quietly + tips.keys.sorted(), at: RemoteGit.address(of: remote, in: path), timeout: 60) != nil { pushed.formUnion(tips.values) } else { check.isRemoteThere = false }
            }
            isFetched = true
        }
        guard let unpushed = commits(head + branches), let onlyTagged = commits(tags, notIn: head + branches), let onNoBranch = commits(head, notIn: branches + tags)
        else {
            check.isUnread = true
            return check
        }
        (check.unpushed, check.onlyTagged, check.onNoBranch) = (unpushed, onlyTagged, onNoBranch)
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
