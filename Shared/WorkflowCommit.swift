import Foundation
import os

// Getting a served repo's notice to where new sessions see it. Claude Code starts a worktree from
// the remote's main branch, or from the last commit when there's no remote, so a notice that's only
// in the folder, or only committed, isn't enough.
//
// The commit holds the notice and nothing else, and the push carries only commits like that. Where
// either would take something of the person's along, it stops and says why. It never force-pushes,
// pulls, merges or switches branches.

enum WorkflowCommit {
    /// Where a notice has got to.
    enum State: Equatable, Sendable {
        /// New sessions see it: it's on the remote's main branch, or committed where there's no remote.
        case ready
        case notPushed
        case notCommitted
    }

    /// What git says about a repo and its notice. Reading it changes nothing.
    struct Look: Equatable, Sendable {
        /// The agent file the notice is in, or will be.
        var file: String
        /// The last commit, or nil before the first one.
        var head: String?
        /// Nil when no branch is checked out.
        var branch: String?
        var main = "main"
        var remote: String?
        /// Where it pushes, in words, such as "GitHub".
        var place = "its remote"
        /// Main follows the remote's main, so it's known what a push would carry.
        var isConnected = false
        var ahead = 0
        var behind = 0
        /// Every commit waiting to be pushed changes only the notice.
        var aheadIsOnlyNotice = false
        /// A merge, rebase, cherry-pick or revert is half done.
        var isBusy = false
        /// The agent file is a link to another file.
        var isLink = false
        /// The agent file differs from the last commit by more than the notice.
        var hasOtherChanges = false
        /// Other files have changes that aren't committed.
        var isDirty = false
        /// Any version's notice: in the last commit, and on the remote's main branch.
        var isCommitted = false
        var isOnRemote = false
        /// Each has an earlier version's notice, and the folder has today's.
        var isCommitOlder = false
        var isRemoteOlder = false
        /// The folder has an earlier version's, and so has the remote as far as this Mac knows. With
        /// today's on the remote, the repo needs a pull, not an update.
        var isNoticeOlder = false
        /// What a setup session settled (`WorkflowSetup`): in the folder, in the last commit, and on
        /// the remote's main branch.
        var hasSetup = false
        var isSetupCommitted = false
        var isSetupOnRemote = false
        /// What a push to main may start, such as "start its GitHub Actions".
        var starts: [String] = []

        var state: State { state(wanting: true) }

        /// New sessions read what the setup settled.
        var isSetUpOnMain: Bool { remote == nil ? isSetupCommitted : isSetupOnRemote }

        /// `wanting` false asks whether the notice is gone from where sessions look.
        func state(wanting: Bool) -> State {
            if needsCommit(wanting: wanting) { return .notCommitted }
            return remote == nil || (isOnRemote == wanting && !(wanting && isRemoteOlder)) ? .ready : .notPushed
        }

        func needsCommit(wanting: Bool) -> Bool { isCommitted != wanting || (wanting && isCommitOlder) }
    }

    /// What commit and push would do.
    struct Step: Equatable, Sendable {
        var commits = false
        var pushes = false
        /// Worth a second look: it stops short, or the push may start something.
        var isWarning = false
        var text: String

        var doesSomething: Bool { commits || pushes }
    }

    struct Outcome: Equatable, Sendable {
        var didCommit = false
        var didPush = false
        var state: State
        var text: String

        /// With its full stop, for a line of sentences.
        var sentence: String { text.hasSuffix(".") ? text : text + "." }
    }

    // MARK: Looking

    /// `serving` is for a repo about to be served: one without a notice in the folder is about to get
    /// today's, so an earlier one in the commit is older already.
    static func look(_ file: String, repo: String, serving: Bool = false) -> Look {
        var look = Look(file: file)
        let path = (repo as NSString).appendingPathComponent(file)
        let inFolder = try? String(contentsOfFile: path, encoding: .utf8)
        let hasTodays = inFolder?.contains(WorkflowServing.noticeText) == true || (serving && !WorkflowServing.isNotice(inFolder ?? ""))
        func isOlder(_ text: String) -> Bool { hasTodays && WorkflowServing.isNotice(text) && !text.contains(WorkflowServing.noticeText) }
        let isFolderOlder = WorkflowServing.hasEarlierNotice(in: repo)
        look.isNoticeOlder = isFolderOlder
        let status = git(["status", "--porcelain=v2", "--branch", "--", file], repo, timeout: 60)
        for line in status.output.components(separatedBy: "\n") where !line.isEmpty {
            let words = line.components(separatedBy: " ")
            if line.hasPrefix("# branch.oid ") { look.head = words[2] == "(initial)" ? nil : words[2] }
            else if line.hasPrefix("# branch.head ") {
                let name = words.dropFirst(2).joined(separator: " ")
                look.branch = name == "(detached)" ? nil : name
            } else if line.hasPrefix("# branch.ab "), words.count == 4 {
                look.ahead = Int(words[2].dropFirst()) ?? 0
                look.behind = Int(words[3].dropFirst()) ?? 0
            }
        }
        // By itself, because git can fail to read another file: one it needs a program for.
        let changes = git(["status", "--porcelain=v2"], repo, timeout: 60)
        look.isDirty = changes.status != 0 || lines(changes).contains { !$0.hasSuffix(" " + file) }

        let remotes = lines(git(["remote"], repo))
        let follows = look.branch.map { config("branch.\($0).remote", repo) } ?? nil
        look.remote = follows.flatMap { remotes.contains($0) ? $0 : nil } ?? (remotes.contains("origin") ? "origin" : remotes.first)
        let remoteMain = look.remote.flatMap { remote in
            lines(git(["symbolic-ref", "--quiet", "refs/remotes/\(remote)/HEAD"], repo)).first?.components(separatedBy: "refs/remotes/\(remote)/").last
        }
        look.main = remoteMain ?? ["main", "master"].first { exists("refs/heads/\($0)", repo) } ?? look.branch ?? "main"
        if let remote = look.remote {
            look.place = place(config("remote.\(remote).url", repo) ?? "")
            let tracked = "refs/remotes/\(remote)/\(look.main)"
            look.isConnected = look.branch == look.main && follows == remote
                && config("branch.\(look.main).merge", repo) == "refs/heads/\(look.main)" && exists(tracked, repo)
            let there = text("\(tracked):./\(file)", repo) ?? ""
            look.isOnRemote = WorkflowServing.isNotice(there)
            look.isRemoteOlder = isOlder(there)
            look.isNoticeOlder = isFolderOlder && !there.contains(WorkflowServing.noticeText)
            look.isSetupOnRemote = WorkflowSetup.hasResult(there)
            if look.isConnected, look.ahead > 0 { look.aheadIsOnlyNotice = holdsOnlyNotice("\(tracked)..HEAD", count: look.ahead, file: file, repo: repo) }
            look.starts = pushStarts(repo: repo, branch: look.main)
        }

        if let folder = lines(git(["rev-parse", "--absolute-git-dir"], repo)).first {
            look.isBusy = ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply"].contains {
                FileManager.default.fileExists(atPath: folder + "/" + $0)
            }
        }
        look.isLink = (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
        let committed = text("HEAD:./\(file)", repo)
        look.isCommitted = WorkflowServing.isNotice(committed ?? "")
        look.isCommitOlder = isOlder(committed ?? "")
        look.hasSetup = WorkflowSetup.hasResult(inFolder ?? "")
        look.isSetupCommitted = WorkflowSetup.hasResult(committed ?? "")
        // In the folder and staged, or someone else's half-made commit would go along.
        let staged = text(":./\(file)", repo)
        let isNew = committed == nil && staged == nil
        look.hasOtherChanges = withoutNotice(inFolder) != withoutNotice(committed)
            || (!isNew && withoutNotice(staged) != withoutNotice(committed))
        return look
    }

    /// Many repos at once, a few at a time, so a long list doesn't take a git call after another.
    static func look(_ files: [(repo: String, file: String)], serving: Bool = false) -> [String: Look] {
        var found: [String: Look] = [:]
        let lock = NSLock()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 6
        for item in files {
            queue.addOperation {
                let look = look(item.file, repo: item.repo, serving: serving)
                lock.withLock { found[item.repo] = look }
            }
        }
        queue.waitUntilAllOperationsAreFinished()
        return found
    }

    // MARK: Deciding

    /// What commit and push does here, in words for before it's done. `wanting` false is for
    /// taking the notice out again.
    static func step(_ look: Look, wanting: Bool = true) -> Step {
        let file = look.file
        if look.state(wanting: wanting) == .ready {
            guard wanting else { return Step(text: "Nothing to commit: the notice never left this Mac") }
            return Step(text: look.remote == nil ? "The notice is committed already" : "The notice is on \(look.place) already")
        }
        let needsCommit = look.needsCommit(wanting: wanting)
        func stop(_ why: String) -> Step { Step(isWarning: true, text: (needsCommit ? "Not committed: " : "Not pushed: ") + why) }
        if look.head == nil { return stop("it has no commits yet") }
        guard let branch = look.branch else { return stop("no branch is checked out") }
        if branch != look.main { return stop("it's on \(branch), not \(look.main)") }
        if look.isBusy { return stop("a merge or rebase is under way") }
        if needsCommit {
            if look.isLink { return stop("\(file) is a link to another file") }
            if look.hasOtherChanges { return stop("\(file) has other changes of yours in it") }
        }
        let commits = needsCommit ? "Commits \(file)" : "Committed"
        if look.remote == nil { return Step(commits: needsCommit, text: "\(commits). It has no remote, so there's nothing to push to") }
        if !look.isConnected {
            return Step(commits: needsCommit, isWarning: true, text: "\(commits), no push: \(look.main) isn't connected to a branch on \(look.place)")
        }
        if look.behind > 0 { return stop("\(look.place) has newer commits. Pull first") }
        if look.ahead > 0 && !look.aheadIsOnlyNotice {
            let waiting = look.ahead == 1 ? "a commit of yours is waiting on \(look.main)" : "\(look.ahead) commits of yours are waiting on \(look.main)"
            return Step(commits: needsCommit, isWarning: true, text: "\(commits), no push: \(waiting) and would go with it")
        }
        var text = needsCommit ? "Commits \(file) on \(look.main) and pushes" : "Pushes the commit with the notice"
        if look.isDirty { text += ". Your other changes stay as they are" }
        if !look.starts.isEmpty { text += ". The push may " + look.starts.joined(separator: " and ") }
        return Step(commits: needsCommit, pushes: true, isWarning: !look.starts.isEmpty, text: text)
    }

    // MARK: Doing it

    /// Commits the notice, or its removal, and pushes, as far as `step` says. What the remote has
    /// is fetched first, so a push is never tried on an old picture of it. Takes a while: not for
    /// the main thread.
    static func send(_ file: String, repo: String, wanting: Bool = true) -> Outcome {
        var look = look(file, repo: repo)
        if look.isConnected, let remote = look.remote, step(look, wanting: wanting).pushes || look.behind > 0 {
            let fetch = git(["fetch", "--quiet", "--no-tags", "--no-recurse-submodules", "--", remote, look.main], repo, asPerson: true, timeout: 120)
            guard fetch.status == 0 else {
                let state = look.state(wanting: wanting)
                return Outcome(state: state, text: "\(state == .notCommitted ? "Not committed" : "Not pushed"): couldn't reach \(look.place). \(reason(fetch))")
            }
            look = Self.look(file, repo: repo)
        }
        let step = step(look, wanting: wanting)
        guard step.doesSomething, var head = look.head else { return Outcome(state: look.state(wanting: wanting), text: step.text) }

        var outcome = Outcome(state: look.state(wanting: wanting), text: "")
        if step.commits {
            let isTracked = git(["ls-files", "--error-unmatch", "--", file], repo).status == 0
            // Forced, as the file may be one Graphitree lists in .git/info/exclude.
            if !isTracked {
                let add = git(["add", "--force", "--", file], repo, asPerson: true)
                guard add.status == 0 else { return Outcome(state: .notCommitted, text: "Not committed: \(reason(add))") }
            }
            let message = wanting ? (look.isCommitted ? "Update the workflow notice in \(file)" : "Add the workflow notice to \(file)") : "Take the workflow notice out of \(file)"
            // `--only` leaves whatever else is staged where it was.
            let commit = git(["commit", "--quiet", "--only", "-m", message, "--", file], repo, asPerson: true, timeout: 300)
            guard commit.status == 0 else {
                if !isTracked { _ = git(["reset", "--quiet", "--", file], repo, asPerson: true) }
                return Outcome(state: .notCommitted, text: "Not committed: \(reason(commit))")
            }
            outcome.didCommit = true
            outcome.state = look.remote == nil ? .ready : .notPushed
            let made = lines(git(["rev-parse", "HEAD", "HEAD~1"], repo))
            let names = lines(git(["diff-tree", "--no-commit-id", "--name-only", "-r", "--relative", "HEAD"], repo))
            guard made.count == 2, made[1] == head, names == [file] else {
                outcome.text = "Committed, not pushed: something else was committed at the same time. Check it, then push it yourself"
                return outcome
            }
            head = made[0]
        }
        guard step.pushes, let remote = look.remote else {
            outcome.text = look.remote == nil
                ? "Committed. It has no remote to push to"
                : "Committed, not pushed" + (step.text.range(of: "no push: ").map { ": " + step.text[$0.upperBound...].replacingOccurrences(of: " and would go with it", with: ". Push when you're ready, and it goes along") } ?? "")
            return outcome
        }
        // This commit by name, so one made meanwhile doesn't go along. Never forced.
        let push = git(["push", "--quiet", "--no-follow-tags", "--recurse-submodules=no", "--", remote, "\(head):refs/heads/\(look.main)"], repo, asPerson: true, timeout: 300)
        guard push.status == 0 else {
            outcome.text = "\(outcome.didCommit ? "Committed, not pushed" : "Not pushed"): \(look.place) didn't take it. \(reason(push))"
            return outcome
        }
        outcome.didPush = true
        outcome.state = .ready
        outcome.text = outcome.didCommit ? "Committed and pushed" : "Pushed"
        return outcome
    }

    // MARK: What a push may start

    /// Read from the repo's own files. A deploy set up only on a host's website doesn't show here.
    static func pushStarts(repo: String, branch: String) -> [String] {
        let folder = (repo as NSString).appendingPathComponent(".github/workflows")
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".yml") || $0.hasSuffix(".yaml") }
        var starts: [String] = []
        if files.contains(where: { name in
            (try? String(contentsOfFile: folder + "/" + name, encoding: .utf8)).map { runsOnPush($0, branch: branch) } ?? false
        }) { starts.append("start its GitHub Actions") }
        let hosts = [("Vercel", ["vercel.json", ".vercel"]), ("Netlify", ["netlify.toml", ".netlify"]), ("Render", ["render.yaml"]),
                     ("Railway", ["railway.json", "railway.toml"]), ("Cloudflare", ["wrangler.toml", "wrangler.json", "wrangler.jsonc"])]
        if let host = hosts.first(where: { $0.1.contains { WorkflowServing.exists((repo as NSString).appendingPathComponent($0)) } }) {
            starts.append("deploy it to \(host.0)")
        }
        return starts
    }

    /// Whether a GitHub Actions file runs on a push to `branch`. It reads only the `on` part, and
    /// says yes when it can't tell.
    static func runsOnPush(_ yaml: String, branch: String) -> Bool {
        func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }
        let lines = yaml.components(separatedBy: .newlines).map { line in
            line.range(of: #"(^|\s)#.*$"#, options: .regularExpression).map { String(line[..<$0.lowerBound]) } ?? line
        }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let start = lines.firstIndex(where: { $0.range(of: #"^["']?on["']?\s*:"#, options: .regularExpression) != nil }) else { return false }
        func hasPush(_ text: String) -> Bool { text.range(of: #"(^|[\s\[,{"'-])push($|[\s\],}:"'])"#, options: .regularExpression) != nil }
        // Brackets may start on the next line, and go on over several.
        func isOpen(_ text: String) -> Bool { text.filter { "[{".contains($0) }.count > text.filter { "]}".contains($0) }.count }
        var rest = lines[(start + 1)...]
        var inline = lines[start].drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces)
        if inline.isEmpty, let next = rest.first?.trimmingCharacters(in: .whitespaces), next.hasPrefix("[") || next.hasPrefix("{") {
            inline = next
            rest = rest.dropFirst()
        }
        while isOpen(inline), let next = rest.popFirst() { inline += " " + next }
        if !inline.isEmpty { return isOpen(inline) || hasPush(inline) }
        // A list's dashes may sit at the same depth as `on:`.
        let block = lines[(start + 1)...].prefix { indent($0) > 0 || $0.hasPrefix("- ") }
        guard let push = block.firstIndex(where: hasPush), let depth = block.first.map(indent), indent(block[push]) == depth else { return false }
        let rules = block[(push + 1)...].prefix { indent($0) > depth }
        func rule(_ name: String) -> String? {
            guard let at = rules.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix(name + ":") }) else { return nil }
            let own = indent(rules[at])
            return ([rules[at]] + rules[(at + 1)...].prefix { indent($0) > own || (indent($0) == own && $0.trimmingCharacters(in: .whitespaces).hasPrefix("-")) }).joined(separator: " ")
        }
        if let branches = rule("branches") { return branches.contains("*") || branches.range(of: "(^|[\\s\\[,\"'])" + NSRegularExpression.escapedPattern(for: branch) + "($|[\\s\\],\"'])", options: .regularExpression) != nil }
        // Only tags are named, so a push to a branch doesn't start it.
        return rule("tags") == nil || rule("branches-ignore") != nil
    }

    // MARK: Git

    /// Nothing may stop and wait for an answer that no one sees being asked.
    private static let neverWait = ["GIT_TERMINAL_PROMPT": "0", "SSH_ASKPASS_REQUIRE": "never", "GIT_EDITOR": "true", "GIT_OPTIONAL_LOCKS": "0"]

    private static func git(_ arguments: [String], _ repo: String, asPerson: Bool = false, timeout: TimeInterval = 30) -> ProcessOutput {
        do {
            return try RepoGit.run(arguments, in: repo, environment: neverWait, asPerson: asPerson, timeout: timeout)
        } catch {
            return ProcessOutput(status: 1, output: "", errors: error.localizedDescription, timedOut: false)
        }
    }

    private static func lines(_ result: ProcessOutput) -> [String] {
        result.status == 0 ? result.output.components(separatedBy: "\n").filter { !$0.isEmpty } : []
    }

    private static func config(_ key: String, _ repo: String) -> String? { lines(git(["config", "--get", key], repo)).first }

    private static func exists(_ ref: String, _ repo: String) -> Bool { git(["show-ref", "--verify", "--quiet", ref], repo).status == 0 }

    private static func text(_ object: String, _ repo: String) -> String? {
        let result = git(["show", object], repo)
        if result.status == 0 { return result.output }
        // A partial clone may only not have it yet. What's staged was never anywhere else.
        guard let split = object.range(of: ":./"), split.lowerBound > object.startIndex, let source = RemoteGit.source(of: repo),
              let address = RemoteGit.address(of: source, in: repo),
              let commit = lines(git(["rev-parse", "--verify", "--quiet", object[..<split.lowerBound] + "^{commit}"], repo)).first else { return nil }
        let folder = lines(git(["rev-parse", "--show-prefix"], repo)).first ?? ""
        let place = "\(commit):\(folder)\(object[split.upperBound...])"
        if let known = told.withLock({ $0[place] }) { return known }
        guard let there = try? RemoteGit(for: repo).run(["cat-file", "blob", place], at: address, environment: neverWait, timeout: 30), there.status == 0 else { return nil }
        told.withLock { $0[place] = there.output }
        return there.output
    }

    /// What a remote was asked for, so it's asked once. A commit never changes.
    private static let told = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    /// The text with Graphitree's own notice taken out, as it was written, so what's left is the
    /// person's. Compared, it tells whether anything but the notice changed. Blank lines don't count:
    /// up to 0.14.0, taking a notice out left a gap where it was.
    private static func withoutNotice(_ text: String?) -> String {
        WorkflowServing.withoutNotice(text ?? "").replacingOccurrences(of: #"(\R)\R+"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func holdsOnlyNotice(_ range: String, count: Int, file: String, repo: String) -> Bool {
        // Serving and stopping a few times. More than that is worth the person's own look.
        guard count <= 6 else { return false }
        let commits = lines(git(["rev-list", "--no-merges", range], repo))
        return commits.count == count && commits.allSatisfy { commit in
            lines(git(["diff-tree", "--no-commit-id", "--name-only", "-r", commit], repo)) == [file]
                && withoutNotice(text("\(commit):./\(file)", repo)) == withoutNotice(text("\(commit)~1:./\(file)", repo))
        }
    }

    /// Told by the host alone: a repo or a folder can have another place in its name.
    static func place(_ url: String) -> String {
        let host = GitHosts.host(ofRemote: url) ?? ""
        return [("github", "GitHub"), ("gitlab", "GitLab"), ("bitbucket", "Bitbucket")].first { host.contains($0.0) }?.1 ?? "its remote"
    }

    /// Git's own reason, in a line or two, without anything secret a remote's address may hold.
    static func reason(_ result: ProcessOutput) -> String {
        if result.timedOut { return "It took too long, so it was stopped." }
        let said = (result.errors + "\n" + result.output).components(separatedBy: .newlines).map { line -> String in
            var line = line.trimmingCharacters(in: .whitespaces)
            for prefix in ["remote: ", "fatal: ", "error: "] where line.hasPrefix(prefix) { line = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces) }
            return line.replacingOccurrences(of: #"://[^/@\s]+@"#, with: "://", options: .regularExpression)
        }.filter { !$0.isEmpty && !$0.hasPrefix("hint:") && $0 != "remote:" }
        return said.isEmpty ? "Git didn't say why." : said.prefix(2).joined(separator: " ")
    }
}
