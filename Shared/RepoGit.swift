import Foundation
import os

/// How Graphitree runs git in a repo. A repo can come from anyone, and its own settings can name
/// programs for git to run. So macOS keeps git from starting anything but git there, whatever the
/// settings say. Where git does need others, to reach a remote, a repo that names one isn't asked.
/// Everything that runs git in someone's repo goes through here.
enum RepoGit {
    /// They win over the repo's own: no program that watches files, no hooks, no checking of
    /// signatures, no tidying up afterwards, and no folder taken for a repo only because it looks like
    /// the inside of one.
    private static let settings = [
        ("core.fsmonitor", "false"), ("core.hooksPath", "/dev/null"), ("log.showSignature", "false"), ("safe.bareRepository", "explicit"),
        ("gc.auto", "0"), ("maintenance.auto", "false"),
    ]

    /// What a run gets, also one of a program that runs git itself. Without `asksRemote`, git doesn't
    /// go to the remote for something the repo says it's missing.
    static func environment(asksRemote: Bool = false, over existing: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var result = asksRemote ? [:] : ["GIT_NO_LAZY_FETCH": "1"]
        // Numbered on from any that are there already.
        let count = Int(existing["GIT_CONFIG_COUNT"] ?? "") ?? 0
        for (number, setting) in settings.enumerated() {
            result["GIT_CONFIG_KEY_\(count + number)"] = setting.0
            result["GIT_CONFIG_VALUE_\(count + number)"] = setting.1
        }
        result["GIT_CONFIG_COUNT"] = String(count + settings.count)
        return result
    }

    /// Runs git in a repo. `asPerson` is for what the person asked for in their own repo: it goes as it
    /// would by hand, with their hooks, filters and keys. `asksRemote` lets git get what a partial clone
    /// doesn't have.
    static func run(_ arguments: [String], in repo: String, environment extra: [String: String] = [:], asPerson: Bool = false, asksRemote: Bool = false, timeout: TimeInterval = 20) throws -> ProcessOutput {
        let command = command(arguments), mayAsk = try asksRemote && remoteProgram(in: repo) == nil
        let isAlone = !asPerson && !mayAsk && !["fetch", "ls-remote", "push"].contains(command.first)
        if isAlone, !readsNoFiles(command) { try check(repo) }
        let environment = (asPerson ? [:] : environment(asksRemote: mayAsk)).merging(extra) { _, asked in asked }
        return try start(["-C", repo] + arguments, alone: isAlone, environment: environment, timeout: timeout)
    }

    /// The command and its own words, without the settings that come before it.
    private static func command(_ arguments: [String]) -> ArraySlice<String> {
        var words = arguments[...]
        while words.first == "-c" { words = words.dropFirst(2) }
        return words
    }

    // MARK: Git by itself

    /// Git may start git, and nothing else, whatever a repo's settings say. It has no network either.
    private static let limits = #"(version 1)(allow default)(deny network*)(deny process-exec)(allow process-exec (literal (param "GIT")))"#
    private static let limiter = "/usr/bin/sandbox-exec"

    /// The words before git's own that keep it by itself. None where macOS doesn't take limits, as inside
    /// the sandbox of an AI tool: what that tool may not do holds there, and `check` still looks.
    private static func limited(_ git: String) -> [String] {
        canLimit ? [limiter, "-D", "GIT=" + git, "-p", limits] : []
    }

    private static let canLimit = (try? ProcessRunner.run(limiter, ["-p", "(version 1)(allow default)", "/usr/bin/true"], timeout: 10))?.status == 0

    /// The git behind `/usr/bin/git`, which itself only looks for it. Looked up again once it's gone, as
    /// after Xcode was moved.
    private static let found = OSAllocatedUnfairLock<String?>(initialState: nil)
    private static func git() -> String {
        if let known = found.withLock({ $0 }), FileManager.default.isExecutableFile(atPath: known) { return known }
        let usual = PlaybookBackup.git()
        guard let result = try? ProcessRunner.run(usual, ["--exec-path"], timeout: 20), result.status == 0 else { return usual }
        let real = FolderMoves.realPath(result.output.trimmingCharacters(in: .newlines) + "/git")
        guard FileManager.default.isExecutableFile(atPath: real) else { return usual }
        found.withLock { $0 = real }
        return real
    }

    private static func start(_ arguments: [String], alone: Bool, environment: [String: String], timeout: TimeInterval) throws -> ProcessOutput {
        let git = alone ? git() : PlaybookBackup.git()
        let words = (alone ? limited(git) : []) + [git] + arguments
        return try ProcessRunner.run(words[0], Array(words.dropFirst()), environment: environment, timeout: timeout)
    }

    /// Puts a `git` of this kind in a folder, for a program that looks for git in its `PATH`.
    static func writeGit(in folder: URL) throws {
        let words = (limited(git()) + [git()]).map { "'" + $0.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }
        let url = folder.appendingPathComponent("git")
        try Data("#!/bin/sh\nexec \(words.joined(separator: " ")) \"$@\"\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// Commands that never look inside the files in the folder. Any other is taken for one that does.
    private static func readsNoFiles(_ words: ArraySlice<String>) -> Bool {
        switch words.first {
        case "cat-file", "check-ignore", "config", "diff-tree", "for-each-ref", "log", "ls-files", "remote", "rev-list", "rev-parse", "show",
             "show-ref", "symbolic-ref": true
        case "stash": words.dropFirst().first == "list"
        case "worktree": ["list", "repair"].contains(words.dropFirst().first)
        default: false
        }
    }

    // MARK: Programs a repo names

    // By scalar, and with a dot for every character: a name can hold a line break, or a letter that
    // joins the one before it.
    /// What reads a repo's files runs these on them.
    private static let runsOnFiles = /(?is)(filter\..*\.(clean|smudge|process)|hook\..*\.command|lfs\.extension\..*)/.matchingSemantics(.unicodeScalar)
    /// What talks to a remote runs these.
    private static let reachesRemote = /(?is)(core\.(sshCommand|gitProxy|askPass|alternateRefsCommand)|credential\.(.*\.)?helper|remote\..*\.(uploadpack|receivepack|vcs)|protocol\.(ext\.)?allow|hook\..*\.command)/.matchingSemantics(.unicodeScalar)

    /// The setting of the repo's own that has git run a program to reach its remote, such as `core.sshcommand`.
    static func remoteProgram(in repo: String) throws -> String? {
        try ownSettings(in: repo, by: .now.addingTimeInterval(20)).first { $0.wholeMatch(of: reachesRemote) != nil }
    }

    /// The setting that has git run a program on the files here, such as `filter.lock.clean`. It can be the
    /// repo's own, or that of a repo inside it, which git and codegraph go into too. `withIgnored` is for
    /// when they also go into folders git ignores. Looking runs nothing the repo names.
    static func program(in folder: String, withIgnored: Bool = false) throws -> String? {
        // Git goes by where the folder really is, and that can be inside another repo.
        let folder = FolderMoves.realPath(folder)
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
        let beside = try look(["ls-files", "-z", "--others"] + (withIgnored ? [] : ["--exclude-standard"]), in: repo, by: deadline).filter { $0.utf8.last == UInt8(ascii: "/") }
        return (inside + beside).map { (repo as NSString).appendingPathComponent($0) }.filter { FileManager.default.fileExists(atPath: $0 + "/.git") }
    }

    private static func look(_ arguments: [String], in repo: String, by deadline: Date) throws -> [String] {
        let pathspec = arguments[0] == "ls-files" ? ["--", ":/"] : []
        let result = try start(["-C", repo] + arguments + pathspec, alone: true, environment: environment(), timeout: max(1, deadline.timeIntervalSinceNow))
        guard !result.timedOut else { throw PlaybookError(message: "git took too long to list what's in \(AgentGuide.abbreviate(repo)), so it wasn't read") }
        // Where this fails, everything else git is asked there does too.
        return result.status == 0 ? result.output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init) : []
    }

    /// Stops what would have git run a program the repo names, where macOS doesn't keep it from that.
    static func check(_ folder: String, withIgnored: Bool = false) throws {
        guard !canLimit, let name = try program(in: folder, withIgnored: withIgnored) else { return }
        throw PlaybookError(message: "git settings in it name a program (\(PlaybookFile.oneLine(name))), and Graphitree doesn't run what a repo names")
    }
}
