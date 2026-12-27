import Foundation

/// How Graphitree runs git in a repo. A repo can come from anyone, and its own settings can name
/// programs for git to run. Git is told to leave out those it can leave out, and isn't asked to read
/// a repo's files where it can't. Everything that runs git in someone's repo goes through here.
enum RepoGit {
    /// They win over the repo's own: no program that watches files, no hooks, no checking of
    /// signatures, and no folder taken for a repo only because it looks like the inside of one.
    private static let settings = [("core.fsmonitor", "false"), ("core.hooksPath", "/dev/null"), ("log.showSignature", "false"), ("safe.bareRepository", "explicit")]

    /// What a run gets, also one of a program that runs git itself. Without `asksRemote`, git doesn't
    /// go to the remote for something the repo says it's missing.
    static func environment(runsHooks: Bool = false, asksRemote: Bool = false, over existing: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var result = asksRemote ? [:] : ["GIT_NO_LAZY_FETCH": "1"]
        // Numbered on from any that are there already.
        var count = Int(existing["GIT_CONFIG_COUNT"] ?? "") ?? 0
        for (key, value) in settings where !(runsHooks && key == "core.hooksPath") {
            result["GIT_CONFIG_KEY_\(count)"] = key
            result["GIT_CONFIG_VALUE_\(count)"] = value
            count += 1
        }
        result["GIT_CONFIG_COUNT"] = String(count)
        return result
    }

    /// Runs git in a repo, and throws where that would start a program the repo names. `runsHooks` is for
    /// what the person asked for in their own repo, where their hooks belong. `asksRemote` lets git get
    /// what a partial clone doesn't have.
    static func run(_ arguments: [String], in repo: String, environment extra: [String: String] = [:], runsHooks: Bool = false, asksRemote: Bool = false, timeout: TimeInterval = 20) throws -> ProcessOutput {
        if !readsNoFiles(arguments) { try check(repo) }
        let mayAsk = try asksRemote && remoteProgram(in: repo) == nil
        let environment = environment(runsHooks: runsHooks, asksRemote: mayAsk).merging(extra) { _, asked in asked }
        return try ProcessRunner.run(PlaybookBackup.git(), ["-C", repo] + arguments, environment: environment, timeout: timeout)
    }

    /// Commands that never look inside the files in the folder. Any other is taken for one that does.
    private static func readsNoFiles(_ arguments: [String]) -> Bool {
        var words = arguments[...]
        while words.first == "-c" { words = words.dropFirst(2) }
        return switch words.first {
        case "cat-file", "check-ignore", "config", "diff-tree", "fetch", "for-each-ref", "log", "ls-files", "ls-remote", "push", "remote",
             "rev-list", "rev-parse", "show", "show-ref", "symbolic-ref": true
        case "stash": words.dropFirst().first == "list"
        case "worktree": ["list", "repair"].contains(words.dropFirst().first)
        default: false
        }
    }

    // MARK: Programs it can't leave out

    /// What reads a repo's files runs these on them.
    private static let runsOnFiles = /(?i)(filter\..+\.(clean|smudge|process)|hook\..+\.command)/
    /// What talks to a remote runs these.
    private static let reachesRemote = /(?i)(core\.(sshCommand|gitProxy|askPass|alternateRefsCommand)|credential\.(.+\.)?helper|remote\..+\.(uploadpack|receivepack|vcs)|protocol\.(.+\.)?allow)/

    /// The setting of the repo's own that has git run a program to reach its remote, such as `core.sshcommand`.
    static func remoteProgram(in repo: String) throws -> String? {
        try ownSettings(in: repo, by: .now.addingTimeInterval(20)).first { $0.wholeMatch(of: reachesRemote) != nil }
    }

    /// The setting that has git run a program on the files here, such as `filter.lock.clean`. It can be the
    /// repo's own, or that of a repo inside it, which git and codegraph go into too. `withIgnored` is for
    /// when they also go into folders git ignores. Looking runs nothing the repo names.
    static func program(in folder: String, withIgnored: Bool = false) throws -> String? {
        guard GitExclude.isInGit(URL(fileURLWithPath: folder, isDirectory: true)) else { return nil }
        let deadline = Date.now.addingTimeInterval(60)
        var waiting = [folder], seen: Set<String> = []
        while let next = waiting.popLast() {
            guard seen.insert(FolderMoves.realPath(next)).inserted else { continue }
            if let name = try ownSettings(in: next, by: deadline).first(where: { $0.wholeMatch(of: runsOnFiles) != nil }) { return name }
            waiting += try repos(in: next, withIgnored: withIgnored, by: deadline)
        }
        return nil
    }

    /// The names of the settings a repo has itself, or one of its worktrees. The person's own aren't among them.
    private static func ownSettings(in repo: String, by deadline: Date) throws -> [String] {
        let parts = try look(["config", "--list", "--includes", "--show-scope", "--name-only", "-z"], in: repo, by: deadline)
        return stride(from: 0, to: parts.count - 1, by: 2).filter { ["local", "worktree"].contains(parts[$0]) }.map { parts[$0 + 1] }
    }

    /// The repos inside one: its submodules, and those git lists as a folder it doesn't follow.
    private static func repos(in repo: String, withIgnored: Bool, by deadline: Date) throws -> [String] {
        // From the top, because git reads all of a repo from a folder in it.
        let inside = try look(["ls-files", "-z", "--stage"], in: repo, by: deadline).filter { $0.hasPrefix("160000 ") }.map { String($0.drop { $0 != "\t" }.dropFirst()) }
        let beside = try look(["ls-files", "-z", "--others"] + (withIgnored ? [] : ["--exclude-standard"]), in: repo, by: deadline).filter { $0.hasSuffix("/") }
        return (inside + beside).map { (repo as NSString).appendingPathComponent($0) }.filter { FileManager.default.fileExists(atPath: $0 + "/.git") }
    }

    private static func look(_ arguments: [String], in repo: String, by deadline: Date) throws -> [String] {
        let pathspec = arguments[0] == "ls-files" ? ["--", ":/"] : []
        let result = try ProcessRunner.run(PlaybookBackup.git(), ["-C", repo] + arguments + pathspec, environment: environment(), timeout: max(1, deadline.timeIntervalSinceNow))
        guard !result.timedOut else { throw PlaybookError(message: "git took too long to list what's in \(AgentGuide.abbreviate(repo)), so it wasn't read") }
        // Where this fails, everything else git is asked there does too.
        return result.status == 0 ? result.output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init) : []
    }

    /// Stops what would have git run a program the repo names.
    static func check(_ folder: String, withIgnored: Bool = false) throws {
        guard let name = try program(in: folder, withIgnored: withIgnored) else { return }
        throw PlaybookError(message: "its git settings name a program (\(PlaybookFile.oneLine(name))), and Graphitree doesn't run what a repo names")
    }
}
