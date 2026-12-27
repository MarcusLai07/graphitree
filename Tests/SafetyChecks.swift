import Foundation

// What Graphitree must never lose, leak or trust: files it can't read, links it writes through, folders
// that came with someone else's code, and secrets in what it sends.

/// A made-up folder that goes away again, with its real path, and helpers to write and read in it.
private struct Sandbox {
    let url: URL
    init(_ name: String) throws {
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        url = URL(fileURLWithPath: WorkflowServing.realPath(made.path), isDirectory: true)
    }
    func at(_ path: String) -> String { url.appendingPathComponent(path).path }
    func folder(_ path: String) throws { try FileManager.default.createDirectory(atPath: at(path), withIntermediateDirectories: true) }
    func write(_ data: Data, _ path: String) throws {
        try folder((path as NSString).deletingLastPathComponent)
        try data.write(to: URL(fileURLWithPath: at(path)))
    }
    func write(_ text: String, _ path: String) throws { try write(Data(text.utf8), path) }
    func link(_ path: String, to target: String) throws {
        try folder((path as NSString).deletingLastPathComponent)
        try FileManager.default.createSymbolicLink(atPath: at(path), withDestinationPath: target)
    }
    func data(_ path: String) -> Data? { FileManager.default.contents(atPath: at(path)) }
    func text(_ path: String) -> String? { data(path).flatMap { String(data: $0, encoding: .utf8) } }
    func target(_ path: String) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: at(path)) }
    func git(_ repo: String, _ arguments: String...) throws -> String {
        try ProcessRunner.run("/usr/bin/git", ["-C", at(repo)] + arguments, timeout: 30).output
    }
    func remove() { try? FileManager.default.removeItem(at: url) }
}

private func failure(_ work: () throws -> Void) -> String? {
    do { try work(); return nil } catch { return error.localizedDescription }
}

// MARK: - Repos whose settings name a program

/// Git runs what a repo's settings and hooks name. Graphitree looks at repos from anyone, so none of
/// that may run, while an ordinary repo works as before.
func repoProgramsChecks() throws {
    let box = try Sandbox("programs")
    defer { box.remove() }
    /// A program that leaves a file behind when it runs.
    func program(_ name: String) -> String { "touch '\(box.at("ran-" + name))'; cat" }
    func ran() -> [String] {
        let left = ((try? FileManager.default.contentsOfDirectory(atPath: box.url.path)) ?? []).filter { $0.hasPrefix("ran-") }.sorted()
        for name in left { try? FileManager.default.removeItem(atPath: box.at(name)) }
        return left
    }
    func repo(_ path: String) throws {
        try box.write("export const one = 1\n", path + "/app.ts")
        _ = try box.git(path, "init", "-q", "-b", "main")
        for (key, value) in [("user.name", "Potter"), ("user.email", "potter@example.com"), ("commit.gpgsign", "false")] { _ = try box.git(path, "config", key, value) }
        _ = try box.git(path, "add", "-A")
        _ = try box.git(path, "commit", "-q", "-m", "one")
    }
    func filter(_ path: String, _ name: String, _ scope: String = "--local") throws {
        _ = try box.git(path, "config", scope, "filter.lock.clean", program(name))
        try box.write("*.ts filter=lock\n", path + "/.git/info/attributes")
        // Git reads a file again when its date has changed, and that's when a filter runs.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -5_000)], ofItemAtPath: box.at(path + "/app.ts"))
    }
    func script(_ path: String, _ text: String) throws {
        try box.write("#!/bin/sh\n" + text + "\n", path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.at(path))
    }

    // Asks git what changed, as codegraph does, and says it.
    try script("codegraph", "git status --porcelain -uall")
    func index(_ path: String) -> String {
        do {
            let run = try CodegraphProgram.at(box.at("codegraph")).run(["sync", "."], box.url.appendingPathComponent(path, isDirectory: true), 20)
            return run.status == 0 ? run.output : "failed: " + run.errors
        } catch { return "stopped: " + error.localizedDescription }
    }

    try repo("plain")
    try box.write("new\n", "plain/new.ts")
    expectEqual(index("plain"), "?? new.ts\n", "an ordinary repo is read as it always was")

    // What git can be told to leave alone, it's told, and the repo is read.
    try repo("watcher")
    _ = try box.git("watcher", "config", "core.fsmonitor", program("watcher") + " #")
    expectEqual(index("watcher"), "", "a repo that names a program to watch its files is read")
    expectEqual(ran(), [], "without starting that program")
    try repo("hooks")
    try script("hooks/.git/hooks/post-index-change", program("hooks") + " </dev/null")
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -5_000)], ofItemAtPath: box.at("hooks/app.ts"))
    expectEqual(index("hooks"), "", "a repo with a hook is read")
    expectEqual(ran(), [], "without starting the hook")
    try repo("husky")
    _ = try box.git("husky", "config", "core.hooksPath", ".husky/_")
    _ = try box.git("husky", "config", "core.sshCommand", "ssh -i key")
    expectEqual(index("husky"), "", "a repo with hooks of its own or a key of its own isn't skipped")

    // Someone can unzip or clone a folder that only looks like the inside of a repo.
    try repo("looksLikeOne/made")
    try FileManager.default.moveItem(atPath: box.at("looksLikeOne/made/.git"), toPath: box.at("looksLikeOne/inside"))
    try box.write((box.text("looksLikeOne/inside/config") ?? "").replacingOccurrences(of: "bare = false", with: "bare = false\n\tworktree = \"\(box.at("looksLikeOne/made"))\"\n\tfsmonitor = \"\(program("inside")) #\""), "looksLikeOne/inside/config")
    check(index("looksLikeOne/inside").hasPrefix("failed: "), "a folder with a repo's insides in it isn't taken for a repo")
    expectEqual(ran(), [], "so nothing its settings name starts")

    // A repo that says it's missing something has git ask its remote, over a program it names.
    try repo("partial")
    let tree = try box.git("partial", "rev-parse", "HEAD^{tree}").trimmingCharacters(in: .newlines)
    for (key, value) in [("core.sshCommand", program("partial")), ("remote.origin.url", "ssh://made.up/x"), ("remote.origin.promisor", "true"), ("remote.origin.partialclonefilter", "blob:none")] { _ = try box.git("partial", "config", key, value) }
    try FileManager.default.removeItem(atPath: box.at("partial/.git/objects/\(tree.prefix(2))/\(tree.dropFirst(2))"))
    _ = index("partial")
    expectEqual(ran(), [], "a repo that's missing something doesn't have its remote asked")

    // There's no telling git to leave out a filter, so macOS keeps it from starting one. Where macOS can't,
    // as inside the sandbox of an AI tool, the setting is looked for first.
    func isKept(_ path: String, _ what: String, name: String = "filter.lock.clean", says: String = "") {
        expectEqual(index(path), says, "\(what) is read")
        expectEqual(ran(), [], "without starting its filter")
        expectEqual(try? RepoGit.program(in: box.at(path)), name, "and looking finds the setting")
    }
    try repo("filter")
    try filter("filter", "filter")
    isKept("filter", "a repo that names a filter")
    try repo("perWorktree")
    _ = try box.git("perWorktree", "config", "extensions.worktreeConfig", "true")
    try filter("perWorktree", "perWorktree", "--worktree")
    isKept("perWorktree", "one that names it for this worktree only")
    try repo("includes")
    try filter("includes", "includes")
    try FileManager.default.moveItem(atPath: box.at("includes/.git/config"), toPath: box.at("includes/.git/more"))
    try box.write("[core]\n\trepositoryformatversion = 0\n[include]\n\tpath = more\n", "includes/.git/config")
    isKept("includes", "one that names it in a file its settings include")
    try box.folder("filter/src")
    isKept("filter/src", "a folder in one")
    try box.link("leadsIn", to: "filter/src")
    isKept("leadsIn", "a link to a folder in one")
    // A name can be anything, also what a pattern doesn't take for a character.
    for (path, name) in [("breaks", "a\u{2028}b"), ("joins", "\u{301}x"), ("nameless", "")] {
        try repo(path)
        try filter(path, path)
        try box.write((box.text(path + "/.git/config") ?? "").replacingOccurrences(of: "[filter \"lock\"]", with: "[filter \"\(name)\"]"), path + "/.git/config")
        try box.write("*.ts filter=\(name)\n", path + "/.git/info/attributes")
        isKept(path, "one with an odd name for it, as in \(path),", name: "filter.\(name).clean")
    }

    // Git and codegraph go into the repos inside a repo, each with settings of its own.
    try repo("holder")
    try repo("holder/lib/deep")
    try filter("holder/lib/deep", "deep")
    isKept("holder", "a repo with one inside it that names a filter", says: "?? lib/deep/\n")
    try box.folder("holder/src")
    isKept("holder/src", "a folder beside that one", says: "?? lib/deep/\n")
    try repo("submodule")
    try repo("submodule/part")
    _ = try box.git("submodule", "-c", "advice.addEmbeddedRepo=false", "add", "part")
    _ = try box.git("submodule", "commit", "-q", "-m", "part")
    expectEqual(index("submodule"), "", "a repo with an ordinary submodule is read")
    try filter("submodule/part", "part")
    isKept("submodule", "a repo with a submodule that names a filter")
    try repo("ignores")
    try box.write("kept/\n", "ignores/.gitignore")
    try repo("ignores/kept/part")
    try filter("ignores/kept/part", "kept")
    expectEqual(index("ignores"), "?? .gitignore\n", "one in a folder git ignores is never gone into")
    try box.write(#"{"includeIgnored": ["kept/"]}"#, "ignores/codegraph.json")
    expectEqual(try? RepoGit.program(in: box.at("ignores"), withIgnored: true), "filter.lock.clean", "unless the repo's own codegraph.json asks for that folder")
    for path in ["filter", "holder", "leadsIn"] {
        expectEqual(problem { try RepoGit.check(box.at(path), canLimit: false) }, "git settings in it name a program (filter.lock.clean), and Graphitree doesn't run what a repo names", "where macOS can't keep a program from starting, \(path) isn't read")
    }
    expectEqual(problem { try RepoGit.check(box.at("husky"), canLimit: false) }, nil, "an ordinary one is")
    // Looking can miss one, and what's missed can't start either.
    try repo("missed")
    try box.write("kept/\n", "missed/.gitignore")
    try repo("missed/kept/part")
    try filter("missed/kept/part", "missed")
    try script("codegraph", "cd kept/part && git status --porcelain; git -C ../.. status --porcelain")
    expectEqual(index("missed"), "?? .gitignore\n", "a repo codegraph finds by itself has it go on without that one")
    expectEqual(ran(), [], "and that one's filter doesn't start")
    try script("codegraph", "git status --porcelain -uall")
    try box.folder("loose/repo")
    expectEqual(index("loose"), "failed: fatal: not a git repository (or any of the parent directories): .git\n", "a folder with no repo is still handed to codegraph")

    // Graphitree asks git things itself too.
    func outdated(_ path: String) throws { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -9_000)], ofItemAtPath: box.at(path + "/app.ts")) }
    try outdated("filter")
    check(!RepoCheck.run(box.at("filter")).isUnread, "Tidy Up reads a repo that names a filter")
    expectEqual(ran(), [], "without starting it")
    // As git-crypt and Git LFS set theirs up: git gives up on a changed file when it can't be run.
    try repo("needed")
    try filter("needed", "needed")
    _ = try box.git("needed", "config", "filter.lock.required", "true")
    expectEqual(RepoCheck.run(box.at("needed")).losses, ["git can't read it"], "one whose filter git needs for a changed file is never offered for deletion")
    expectEqual(ran(), [], "and that filter doesn't start either")
    try outdated("hooks")
    try outdated("watcher")
    check(!RepoCheck.run(box.at("hooks")).isUnread && !RepoCheck.run(box.at("watcher")).isUnread, "it reads one with hooks or a program that watches files")
    expectEqual(ran(), [], "without starting either")
    // What a remote is asked, it's asked without the repo's own settings. They can name programs, and
    // files to keep cookies in, and in more ways than anyone can list.
    let silent = "its remote doesn't answer, so what's there can't be told"
    try repo("remote")
    _ = try box.git("remote", "remote", "add", "origin", "ssh://made.invalid/x")
    _ = try box.git("remote", "config", "core.sshCommand", program("remote"))
    expectEqual(RepoCheck.run(box.at("remote")).losses, [silent], "a remote that's reached with a program the repo names is asked without it")
    try repo("transport")
    _ = try box.git("transport", "remote", "add", "origin", "made::up")
    _ = try box.git("transport", "config", "alias.remote-made", "!touch '\(box.at("ran-transport"))'; false")
    expectEqual(RepoCheck.run(box.at("transport")).losses, [silent], "one with a way there that the repo made up can't be asked")
    // Somewhere else on this Mac, with all it can name in its own settings too, and a branch that moved on.
    try repo("option")
    _ = try box.git(".", "clone", "-q", "--bare", "option", "there.git")
    _ = try box.git("option", "remote", "add", "origin", "../there.git")
    for (key, value) in [("uploadpack.packObjectsHook", "there-pack"), ("core.fsmonitor", "there-watch"), ("core.alternateRefsCommand", "there-refs")] { _ = try box.git("there.git", "config", key, program(value)) }
    try script("there.git/hooks/post-upload-pack", program("there-hook"))
    _ = try box.git(".", "clone", "-q", "there.git", "mate")
    try box.write("export const two = 2\n", "mate/two.ts")
    _ = try box.git("mate", "add", "-A")
    _ = try box.git("mate", "-c", "user.name=Potter", "-c", "user.email=potter@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "two")
    _ = try box.git("mate", "push", "-q", "origin", "main")
    _ = try box.git("option", "update-ref", "refs/remotes/origin/main", "main")
    _ = ran()
    for (key, value) in [("remote.origin.uploadpack", "pack"), ("core.alternateRefsCommand", "refs"), ("fetch.fsck.skipList", "list")] { _ = try box.git("option", "config", key, program(value)) }
    try box.write((box.text("option/.git/config") ?? "") + "[remote \"--upload-pack=touch '\(box.at("ran-option"))'; git-upload-pack\"]\n\turl = ../there.git\n", "option/.git/config")
    expectEqual(RepoCheck.run(box.at("option")).losses, [], "a remote with a name like one of git's options is only a name")
    expectEqual(ran(), [], "and no program starts on the way to any of them")
    let temporary = { ((try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? []).filter { $0.hasPrefix("graphitree-remote-") } }
    let leftBefore = Set(temporary())
    _ = RepoCheck.run(box.at("option"))
    expectEqual(Set(temporary()).subtracting(leftBefore), [], "what it's asked from is gone afterwards")

    // A remote that goes with the repo keeps nothing safe.
    try repo("within")
    _ = try box.git("within", "init", "-q", "--bare", ".git/there.git")
    _ = try box.git("within", "push", "-q", ".git/there.git", "main")
    try box.link("wayIn", to: "within")
    _ = try box.git("within", "worktree", "add", "-q", "../beside", "-b", "beside")
    _ = try box.git("within", "worktree", "lock", "../beside")
    for address in ["../beside", ".", ".git/there", "/System/Volumes/Data" + FolderMoves.realPath(box.at("within")), box.at("within"), "file://" + box.at("within") + "/.git/there.git", box.at("wayIn/.git/there.git")] {
        _ = try box.git("within", "config", "remote.origin.url", address)
        let found = RepoCheck.run(box.at("within"))
        check(!found.isRemoteThere && found.unpushed > 0, "a remote that would go with the repo doesn't count: \(address)")
    }
    try repo("holding")
    _ = try box.git("holding", "clone", "-q", "--bare", box.at("there.git"), "vendor.git")
    _ = try box.git("holding", "-c", "protocol.file.allow=always", "submodule", "add", "-q", box.at("holding/vendor.git"), "lib")
    check(RepoCheck.run(box.at("holding")).losses.contains { $0.hasPrefix("in lib: ") }, "nor does a submodule's that's in the repo around it")
    // Every way to write an address that git knows.
    try box.write("[url \"\(box.url.path)/\"]\n\tinsteadOf = mine/\n", "gitconfig")
    let settingsBefore = ProcessInfo.processInfo.environment["GIT_CONFIG_GLOBAL"]
    setenv("GIT_CONFIG_GLOBAL", box.at("gitconfig"), 1)
    for address in ["../there.git", "../there", "mine/there.git", "file://" + box.at("there.git")] {
        _ = try box.git("option", "config", "remote.origin.url", address)
        expectEqual(RepoCheck.run(box.at("option")).losses, [], "a remote is asked at \(address)")
    }
    try box.write((box.text("option/.git/config") ?? "") + "[remote \"origin\"]\n\turl = \n\turl = ../there.git\n", "option/.git/config")
    _ = try box.git("option", "config", "--replace-all", "remote.origin.url", "../nowhere.git", "nothing like it")
    expectEqual(RemoteGit.address(of: "origin", in: box.at("option")), "../there.git", "an empty address takes back those before it")
    // A name can end in a letter that joins the space after it.
    _ = try box.git("option", "branch", "odd\u{600}")
    expectEqual(RepoCheck.run(box.at("option")).losses, [], "a branch with an odd name is read")
    _ = try box.git("option", "branch", "-D", "odd\u{600}")
    // Settings for one remote don't go to another.
    try box.write("[includeIf \"hasconfig:remote.*.url:https://work.invalid/**\"]\n\tpath = \(box.at("forWork"))\n[includeIf \"gitdir:**/option/\"]\n\tpath = \(box.at("work"))\n", "gitconfig")
    try box.write("[http]\n\textraHeader = \"X-Token: made-up\"\n", "forWork")
    try box.write("[core]\n\tsshCommand = ssh -i work\n", "work")
    _ = try box.git("option", "config", "remote.other.url", "https://work.invalid/shop.git")
    let asking = try RemoteGit(for: box.at("option"))
    let toOne = try asking.run(["config", "--list"], at: "https://elsewhere.invalid/x").output, toWork = try asking.run(["config", "--list"], at: "https://work.invalid/shop.git").output
    check(!toOne.contains("made-up") && toOne.contains("core.sshcommand=ssh -i work\n"), "a sign-in the person keeps for one remote doesn't go to another the repo has")
    check(toWork.contains("made-up"), "and goes to the one it's for")
    if let settingsBefore { setenv("GIT_CONFIG_GLOBAL", settingsBefore, 1) } else { unsetenv("GIT_CONFIG_GLOBAL") }

    // The person's own settings do count, also those that are only for some folders.
    try box.write("[includeIf \"gitdir:**/option/\"]\n\tpath = \(box.at("work"))\n[http]\n\tsslVerify\n", "gitconfig")
    try box.write("[core]\n\tsshCommand = ssh -i work\n", "work")
    _ = try box.git("option", "config", "http.cookieFile", box.at("cookies"))
    let before = ProcessInfo.processInfo.environment["GIT_CONFIG_GLOBAL"]
    setenv("GIT_CONFIG_GLOBAL", box.at("gitconfig"), 1)
    let asked = problem { () throws -> String in
        let settings = try RemoteGit(for: box.at("option")).run(["config", "--list"], at: "../there.git").output
        check(settings.contains("core.sshcommand=ssh -i work\n") && settings.contains("http.sslverify=true\n"), "the person's own settings go along, as they are in that repo")
        check(!settings.contains("cookiefile") && !settings.contains("upload-pack"), "and none of the repo's: \(settings)")
        return settings
    }
    if let before { setenv("GIT_CONFIG_GLOBAL", before, 1) } else { unsetenv("GIT_CONFIG_GLOBAL") }
    expectEqual(asked, nil, "a remote can be asked")

    try box.write(WorkflowServing.noticeText, "needed/AGENTS.md")
    _ = try box.git("needed", "add", "AGENTS.md")
    _ = try box.git("needed", "commit", "-q", "-m", "notice", "--", "AGENTS.md")
    _ = ran()
    try outdated("needed")
    let look = WorkflowCommit.look("AGENTS.md", repo: box.at("needed"))
    check(look.head != nil && look.branch == "main" && look.isCommitted, "the Workflow page still knows what's committed there")
    expectEqual(WorkflowCommit.step(look).text, "The notice is committed already", "and says so")
    check(look.isDirty, "a file git can't read may hold changes")
    _ = WorkflowCommit.look("AGENTS.md", repo: box.at("partial"))
    expectEqual(ran(), [], "neither its filter starts, nor the program another names for its remote")
    try outdated("hooks")
    expectEqual(WorkflowCommit.look("AGENTS.md", repo: box.at("hooks")).branch, "main", "it reads one with hooks")
    expectEqual(ran(), [], "without starting them")

    // Someone's own partial clone doesn't have what they haven't opened yet, and git gets it when asked.
    try repo("shared")
    _ = try box.git("shared", "config", "uploadpack.allowFilter", "true")
    _ = try box.git(".", "clone", "-q", "--filter=blob:none", "file://" + box.at("shared"), box.at("partly"))
    try box.write(WorkflowServing.noticeText, "shared/AGENTS.md")
    _ = try box.git("shared", "add", "-A")
    _ = try box.git("shared", "commit", "-q", "-m", "notice")
    _ = try box.git("partly", "fetch", "-q")
    // Git tidies up after it got something, over a program it can be told of. A few old loose files bring that on.
    for number in ["11", "258", "558"] {
        try box.write("loose \(number)\n", "partly/loose")
        let name = try box.git("partly", "hash-object", "-w", "loose").trimmingCharacters(in: .newlines)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -5_000_000)], ofItemAtPath: box.at("partly/.git/objects/\(name.prefix(2))/\(name.dropFirst(2))"))
    }
    for (key, value) in [("gc.recentObjectsHook", "touch '\(box.at("ran-tidying"))'"), ("gc.auto", "1"), ("gc.autoDetach", "false"), ("maintenance.autoDetach", "false"), ("maintenance.strategy", "gc")] { _ = try box.git("partly", "config", key, value) }
    _ = try box.git("partly", "config", "alias.remote-made", "!touch '\(box.at("ran-made"))'; false")
    _ = try box.git("partly", "config", "remote.origin.url", "made::up")
    check(!WorkflowCommit.look("AGENTS.md", repo: box.at("partly")).isOnRemote, "a partial clone whose remote can't be asked says less")
    _ = try box.git("partly", "config", "remote.origin.url", "file://" + box.at("shared"))
    check(WorkflowCommit.look("AGENTS.md", repo: box.at("partly")).isOnRemote, "one that can be asked still says what's on its remote")
    expectEqual(ran(), [], "and no program starts for either, nor does git tidy up")
    // A project can be a folder in it, and its address is told from the top. What was told is kept.
    try box.write("{}", "shared/part/package.json")
    try box.write("# rules\n\n" + WorkflowServing.noticeText, "shared/part/AGENTS.md")
    _ = try box.git("shared", "add", "-A")
    _ = try box.git("shared", "-c", "user.name=Potter", "-c", "user.email=potter@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "part")
    _ = try box.git("partly", "config", "remote.origin.url", "../shared")
    _ = try box.git("partly", "fetch", "-q")
    _ = try box.git("partly", "merge", "-q", "--ff-only", "origin/main")
    try box.write("# newer\n\n" + WorkflowServing.noticeText, "shared/part/AGENTS.md")
    _ = try box.git("shared", "-c", "user.name=Potter", "-c", "user.email=potter@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "-am", "newer")
    _ = try box.git("partly", "fetch", "-q")
    _ = ran()
    check(WorkflowCommit.look("AGENTS.md", repo: box.at("partly/part")).isOnRemote, "a project in a folder of a partial clone says what's on its remote")
    _ = try box.git("partly", "config", "remote.origin.url", "../nowhere")
    check(WorkflowCommit.look("AGENTS.md", repo: box.at("partly/part")).isOnRemote, "and it isn't asked for the same twice")
    let isStored = try RepoGit.run(["cat-file", "-e", "origin/main:part/AGENTS.md"], in: box.at("partly")).status == 0
    check(!isStored, "and what was asked for isn't kept in the repo")
    // An old setting for the same, with one of git's options as the remote's name, and a commit in the file's place.
    try repo("posing")
    try box.write(WorkflowServing.noticeText, "posing/AGENTS.md")
    _ = try box.git("posing", "add", "-A")
    _ = try box.git("posing", "commit", "-q", "-m", "notice")
    let blob = try box.git("posing", "rev-parse", "HEAD:AGENTS.md").trimmingCharacters(in: .newlines)
    try FileManager.default.removeItem(atPath: box.at("posing/.git/objects/\(blob.prefix(2))/\(blob.dropFirst(2))"))
    _ = try box.git("posing", "init", "-q", "--bare", ".git/there")
    try box.write((box.text("posing/.git/config") ?? "").replacingOccurrences(of: "repositoryformatversion = 0", with: "repositoryformatversion = 1") + "[extensions]\n\tpartialClone = \"--upload-pack=touch '\(box.at("ran-posing"))'; git-upload-pack\"\n[remote \"origin\"]\n\turl = .git/there\n", "posing/.git/config")
    check(!WorkflowCommit.look("AGENTS.md", repo: box.at("posing")).isCommitted, "a repo without the file it says it has is still looked at")
    try repo("linked")
    try box.write("export const two = 2\n", "linked/app.ts")
    _ = try box.git("linked", "commit", "-q", "-am", "two")
    _ = try box.git("linked", "update-index", "--add", "--cacheinfo", "160000," + (try box.git("linked", "rev-parse", "HEAD").trimmingCharacters(in: .newlines)) + ",AGENTS.md")
    _ = try box.git("linked", "commit", "-q", "-m", "three")
    _ = try box.git("linked", "config", "diff.x.textconv", "touch '\(box.at("ran-linked"))'; cat")
    try box.write("*.ts diff=x\n", "linked/.git/info/attributes")
    check(!WorkflowCommit.look("AGENTS.md", repo: box.at("linked")).isCommitted, "and so is one with a commit in the file's place")
    expectEqual(ran(), [], "without starting what either names")
    let settings = RepoGit.environment(over: ["GIT_CONFIG_COUNT": "2"])
    check(settings["GIT_CONFIG_COUNT"] == "8" && settings["GIT_CONFIG_KEY_2"] != nil && settings["GIT_CONFIG_KEY_0"] == nil, "settings git was given already stay")

    // What the person asks for in their own repo goes as it would by hand, with their filter and their hooks.
    try repo("own")
    try script("own/.git/hooks/pre-commit", "touch '\(box.at("ran-hook"))'; git config --get safe.bareRepository > '\(box.at("told"))'; true")
    _ = try box.git("own", "config", "filter.lock.clean", "touch '\(box.at("ran-own"))'; tr a-z A-Z")
    try box.write("*.md filter=lock\n", "own/.git/info/attributes")
    try box.write(WorkflowServing.noticeText, "own/AGENTS.md")
    expectEqual(WorkflowCommit.send("AGENTS.md", repo: box.at("own")).didCommit, true, "a commit the person asks for is made")
    expectEqual(ran(), ["ran-hook", "ran-own"], "with their hook and their filter")
    expectEqual(try box.git("own", "show", "HEAD:AGENTS.md"), WorkflowServing.noticeText.uppercased(), "so what's committed is what the filter makes of it")
    expectEqual(box.text("told"), "", "and their hook gets none of Graphitree's settings")

    // A signed commit is checked with a program when the settings ask for that on every look.
    try repo("signed")
    let commit = try box.git("signed", "cat-file", "commit", "HEAD")
    try box.write(commit.replacingOccurrences(of: "\n\none", with: "\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n made up\n -----END PGP SIGNATURE-----\n\none"), "commit")
    let signed = try box.git("signed", "hash-object", "-t", "commit", "-w", box.at("commit")).trimmingCharacters(in: .newlines)
    _ = try box.git("signed", "reset", "-q", "--soft", signed)
    try script("gpg", program("gpg") + " >/dev/null")
    for (key, value) in [("log.showSignature", "true"), ("gpg.program", box.at("gpg"))] { _ = try box.git("signed", "config", key, value) }
    expectEqual(FolderScan.repoInfo(box.at("signed"), relative: "signed", identity: ["Potter"]).hasOwnCommits, true, "Organize still sees whose commits a repo has")
    expectEqual(ran(), [], "without checking who signed them")

    // The notes page looks at `.claude`, which can be a link to such a folder in the same repo.
    try box.folder("looksLikeOne/.git")
    try box.link("looksLikeOne/.claude", to: "inside")
    check(NotesSetting.problem(in: box.at("looksLikeOne"), for: box.url.appendingPathComponent("notes")) != nil, "a .claude that leads to a repo's insides isn't written in")
    expectEqual(ran(), [], "and nothing its settings name starts")
}

// MARK: - A data folder that came with links in it

/// A data folder can come with someone's repo, or be shared. Graphitree writes and clears away its own
/// files there, and a link in place of one must never lead it to anything else.
func dataFolderLinksChecks() throws {
    let box = try Sandbox("links")
    defer { box.remove() }
    let out = try DataFolder.create(in: box.url), data = out.lastPathComponent + "/"
    var book = Playbook()
    book.libraries = [PlaybookLibrary(name: "Toasty\n'\ntouch ran\n", url: "", task: "Toasts")]
    book.skills = [PlaybookSkill(name: "write-spec", description: "Writes the spec.", body: "Write it.")]
    var workflow = Workflow.standard
    workflow.stations[0].skills = ["write-spec"]
    book.workflow = workflow
    try PlaybookFile.save(book, to: out)

    // The guide.
    try box.write("mine\n", "profile")
    try box.link(data + AgentGuide.fileName, to: "../profile")
    let workspace = try Workspace(source: GraphSource(outDirectory: out), cacheDirectory: box.url.appendingPathComponent("cache"))
    let text = try workspace.agentGuideText(findings: [:], overview: workspace.snapshot().overview)
    try workspace.writeAgentGuide(text)
    expectEqual(box.text("profile"), "mine\n", "writing the guide leaves the file a link leads to as it was")
    check(box.target(data + AgentGuide.fileName) == nil && box.text(data + AgentGuide.fileName) == text, "and the guide is a file of its own from then on")
    check(text.contains("Toasty ' touch ran"), "a library's name stays on its line in the guide")

    // The skills repos are served.
    try box.folder("shop")
    var record = WorkflowServing.Book()
    record.repos[box.at("shop")] = WorkflowServing.Repo(servedAt: .now)
    try WorkflowServing.save(record, to: out)
    let served = data + "served", skills = served + "/skills"
    for (name, link, target) in [("the folder of served skills", skills, "../../mine"), ("the folder it's in", served, "../mine")] {
        try box.write("never pushed\n", "mine/work.txt")
        try box.write("never pushed\n", "mine/skills/draft/work.txt")
        try? FileManager.default.removeItem(atPath: box.at(served))
        try box.link(link, to: target)
        WorkflowServing.refreshStore(outDirectory: out)
        check(box.text("mine/work.txt") != nil && box.text("mine/skills/draft/work.txt") != nil, "with a link for \(name), what it leads to stays")
        check(box.data("mine/write-spec/SKILL.md") == nil && box.data("mine/skills/write-spec/SKILL.md") == nil, "and nothing is written there")
        check(failure { try WorkflowServing.writeStore(workflow: workflow, playbook: book, outDirectory: out) }?.contains("is a link") == true, "and serving says why it stopped")
    }
    try FileManager.default.removeItem(atPath: box.at(served))

    // A link for one skill is only replaced.
    try box.write("never pushed\n", "mine/work.txt")
    for name in ["write-spec", "gone"] { try box.link(skills + "/" + name, to: "../../../mine") }
    try WorkflowServing.writeStore(workflow: workflow, playbook: book, outDirectory: out)
    check(box.text("mine/work.txt") != nil && box.data("mine/SKILL.md") == nil, "a link for one skill never leads to what's replaced")
    check(box.target(skills + "/write-spec") == nil && box.data(skills + "/write-spec/SKILL.md") != nil, "the skill takes its place")
    check(box.target(skills + "/gone") == nil, "and a link for a skill that isn't served goes")

    // A data folder that's a link itself is someone's own choice, such as one kept in a synced folder.
    try box.folder("Code")
    try box.link("Code/" + DataFolder.name, to: "../" + out.lastPathComponent)
    try WorkflowServing.writeStore(workflow: workflow, playbook: book, outDirectory: box.url.appendingPathComponent("Code/" + DataFolder.name))
    check(box.data(skills + "/write-spec/SKILL.md") != nil, "a data folder behind a link works as before")
}

// MARK: - Files that can't be read

func unreadableFileChecks() throws {
    let box = try Sandbox("unreadable")
    defer { box.remove() }
    let out = try DataFolder.create(in: box.url), data = out.lastPathComponent + "/"
    // One word that doesn't fit, in a file that's otherwise whole.
    let broken = Data(#"{"version": 1, "folders": "none", "repos": "none", "graphs": "none", "skipped": 4}"#.utf8)

    func staysAsItWas(_ name: String, _ what: String, _ save: () throws -> Void) throws {
        try box.write(broken, data + name)
        check(failure(save)?.contains("\(data)\(name) can't be read") == true, "\(what) that can't be read stops the save, which says where it is")
        expectEqual(box.data(data + name), broken, "and \(name) stays as it was")
        try FileManager.default.removeItem(atPath: box.at(data + name))
        expectEqual(failure(save), nil, "with no \(name) there, it saves")
        expectEqual(failure(save), nil, "and saves again over one it can read")
        try FileManager.default.removeItem(atPath: box.at(data + name))
    }
    try staysAsItWas(FolderFile.fileName, "a list of labels") { try FolderFile.save(FolderMap(), to: out) }
    try staysAsItWas(GraphPlans.fileName, "a list of graphs") { try GraphPlans.save([], to: out) }
    try staysAsItWas(WorkflowServing.recordName, "a record of served repos") { try WorkflowServing.save(WorkflowServing.Book(), to: out) }
    try staysAsItWas(Seeds.recordName, "a record of starters") { try Seeds.save(Seeds.Book(), to: out) }
    var edited = Workflow.standard
    edited.stations[0].skills = ["write-spec"]
    try staysAsItWas(WorkflowDraft.fileName, "workflow changes that wait") { try WorkflowDraft.keep(WorkflowDraft(from: nil, to: edited), in: out) }
    try box.write(broken, data + WorkflowDraft.fileName)
    check(failure { try WorkflowDraft.clear(nil, in: out) } != nil && box.data(data + WorkflowDraft.fileName) == broken, "and with nothing to keep, they aren't cleared away either")

    // Nothing is half done: it's found before a folder moves, is made, or gets links.
    let root = box.url.path
    try box.folder("work/shop")
    try box.folder("personal")
    let request = MoveRequest(item: "work/shop", newParent: "personal")
    for name in [FolderFile.fileName, GraphPlans.fileName, FolderMoves.fileName, WorkflowServing.recordName] {
        try box.write(broken, data + name)
        check(failure { try FolderMoves.perform(request, root: root, outDirectory: out, arrangement: nil) }?.contains(name) == true, "\(name) that can't be read stops a move")
        check(FileManager.default.fileExists(atPath: box.at("work/shop")), "before the folder has gone anywhere")
        expectEqual(box.data(data + name), broken, "and \(name) stays as it was")
        if [FolderFile.fileName, GraphPlans.fileName].contains(name) {
            check(failure { try FolderMoves.newFolder("clients", purpose: .work, root: root, outDirectory: out) }?.contains(name) == true, "it stops a new folder too")
            check(!FileManager.default.fileExists(atPath: box.at("clients")), "before it's made")
        }
        try FileManager.default.removeItem(atPath: box.at(data + name))
    }

    try box.folder("work/shop")
    _ = try box.git("work/shop", "init", "-q")
    try box.write(broken, data + WorkflowServing.recordName)
    let asked = WorkflowServing.Request(path: box.at("work/shop"), project: "work/shop", purpose: .personal)
    check(failure { _ = try WorkflowServing.serve([asked], workflow: .standard, playbook: Playbook(), outDirectory: out) }?.contains(WorkflowServing.recordName) == true, "a record that can't be read stops serving")
    check(!FileManager.default.fileExists(atPath: box.at("work/shop/AGENTS.md")), "before a repo gets anything")
    check(WorkflowServing.unreadable(in: out)?.contains(WorkflowServing.recordName) == true, "and Workflow can say why it lists no repos")
    try FileManager.default.removeItem(atPath: box.at(data + WorkflowServing.recordName))
    expectEqual(WorkflowServing.unreadable(in: out), nil, "with no record there's nothing to say")

    try box.write(broken, data + Seeds.recordName)
    let starter = Seeds.Item(path: "AGENTS.md", kind: .file("# Shop\n"), isTaken: false)
    check(failure { _ = try Seeds.write([starter], project: "work/shop", folder: "work", tools: [], root: root, outDirectory: out) }?.contains(Seeds.recordName) == true, "a record that can't be read stops a starter")
    check(!FileManager.default.fileExists(atPath: box.at("work/shop/AGENTS.md")), "before the repo gets anything")

    try box.write(broken, data + GraphPlans.fileName)
    for ifDue in [false, true] {
        check(failure { _ = try BackupJob.run(outDirectory: out, options: .init(ifDue: ifDue), store: box.url.appendingPathComponent("store"), confirmed: [:]) }?.contains(GraphPlans.fileName) == true,
              "graphs that can't be read aren't taken for none to back up\(ifDue ? ", on a schedule either" : "")")
    }

    // The Playbook opens with whatever can be read, so what can't is kept before it's saved over.
    func copies() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: out.path).filter { $0.hasPrefix("playbook.unreadable-") } }
    var whole = Playbook(libraries: [PlaybookLibrary(name: "Vaul", task: "Drawers", purpose: "Small.", verified: true)]), checker = PlaybookSkill(name: "check")
    checker.files = [SkillFile(path: "scripts/check.sh", text: "true\n")]
    (whole.skills, whole.workflow, whole.rules) = ([checker], .standard, [PlaybookRule(text: "", category: "")])
    (whole.stack, whole.folderStacks) = (["web": StackAnswer(choices: ["Next.js"])], ["work": ["web": StackAnswer(choices: ["Astro"])]])
    try PlaybookFile.save(whole, to: out)
    try PlaybookFile.save(PlaybookFile.load(from: out), to: out)
    expectEqual(try copies(), [], "a Playbook that's read whole needs no copy")
    for odd in [#"{"stack": {"ui": "SwiftUI", "web": {"choices": ["Next.js"]}}}"#, #"{"skills": {"plan": "Slices"}}"#, #"{"libraries": [{"name": "Vaul"}, "Sonner"]}"#,
                #"{"workflow": {"stations": {"plan": "Slices"}}}"#, #"{"workflow": {"stations": [{"id": "plan", "steps": ["Slice it"]}]}}"#, #"{"skills": [{"name": "plan", "files": [{"path": "a.sh"}]}]}"#] {
        try box.write(odd, data + PlaybookFile.jsonName)
        try PlaybookFile.save(PlaybookFile.load(from: out), to: out)
        expectEqual(try copies().map { box.text(data + $0) }, [odd], "what a hand edit gave another shape is kept in a copy")
        try PlaybookFile.save(PlaybookFile.load(from: out), to: out)
        expectEqual(try copies().count, 1, "once")
        for copy in try copies() { try FileManager.default.removeItem(atPath: box.at(data + copy)) }
    }
}

// MARK: - Files in a repo

/// "Café" as an older editor saves it, which isn't UTF-8.
private let latin = Data("# Caf".utf8) + Data([0xE9]) + Data("\n\nBe kind.\n".utf8)

func repoFileChecks() throws {
    let box = try Sandbox("repo-files")
    defer { box.remove() }
    let block = RepoPointer.startMarker + "\npicks\n" + RepoPointer.endMarker

    // Another encoding.
    try box.write(latin, "old/AGENTS.md")
    check(failure { try RepoPointer.write(block, repo: box.at("old")) }?.contains("AGENTS.md can't be read as text") == true, "an AGENTS.md in another encoding stops the pointer, and is named")
    expectEqual(box.data("old/AGENTS.md"), latin, "and stays as it was")

    try box.folder("listed")
    _ = try box.git("listed", "init", "-q")
    let ignored = Data("# Caf".utf8) + Data([0xE9]) + Data("\n/keys.env\n".utf8)
    try box.write(ignored, "listed/.git/info/exclude")
    try box.write("KEY=made-up\n", "listed/keys.env")
    check(failure { try WorkflowServing.setExcluded([".agents/skills/plan"], previous: [], repo: box.at("listed")) }?.contains("can't be read as text") == true, "an ignore list in another encoding isn't added to")
    expectEqual(box.data("listed/.git/info/exclude"), ignored, "and stays as it was")
    expectEqual(try box.git("listed", "status", "--porcelain"), "", "so what it kept out of git stays out")

    // Links.
    try box.write("# Shop\n", "linked/CLAUDE.md")
    try box.link("linked/AGENTS.md", to: "CLAUDE.md")
    try RepoPointer.write(block, repo: box.at("linked"))
    expectEqual(box.target("linked/AGENTS.md"), "CLAUDE.md", "an AGENTS.md that's a link stays one")
    expectEqual(box.text("linked/CLAUDE.md"), "# Shop\n\n\(block)\n", "and the pointer goes in the file it links to")
    expectEqual(RepoPointer.status(repo: box.at("linked"), block: block), .current, "where it's found")
    try RepoPointer.remove(repo: box.at("linked"))
    expectEqual(box.target("linked/AGENTS.md"), "CLAUDE.md", "taking it out leaves the link")
    expectEqual(box.text("linked/CLAUDE.md"), "# Shop\n", "and the rest of the file")

    try box.write("# Mine\n", "elsewhere/rules.md")
    try box.folder("outside")
    try box.link("outside/AGENTS.md", to: "../elsewhere/rules.md")
    check(failure { try RepoPointer.write(block, repo: box.at("outside")) }?.contains("outside this repo") == true, "a link to a file outside the repo is refused")
    expectEqual(box.text("elsewhere/rules.md"), "# Mine\n", "and that file stays as it was")
    expectEqual(box.target("outside/AGENTS.md"), "../elsewhere/rules.md", "with the link")

    try box.folder("dangling")
    try box.link("dangling/AGENTS.md", to: "gone.md")
    check(failure { try RepoPointer.write(block, repo: box.at("dangling")) }?.contains("isn't there") == true, "a link to nothing is refused too")
    expectEqual(box.target("dangling/AGENTS.md"), "gone.md", "and stays")

    try box.write("", "empty/CLAUDE.md")
    try box.link("empty/AGENTS.md", to: "CLAUDE.md")
    try RepoPointer.write(block, repo: box.at("empty"))
    try RepoPointer.remove(repo: box.at("empty"))
    check(box.text("empty/CLAUDE.md")?.trimmingCharacters(in: .whitespacesAndNewlines) == "", "a file that was empty before the pointer is still there after it")

    // Serving a repo whose AGENTS.md links to nothing, and one whose ignore list can't be read any more.
    let out = try DataFolder.create(in: box.url)
    var spec = PlaybookSkill(name: "write-spec"), book = Playbook(), workflow = Workflow.standard
    (spec.description, spec.body) = ("Write the design before building.", "Say the problem first.")
    book.skills = [spec]
    for index in workflow.stations.indices { workflow.stations[index].skills = index == 0 ? ["write-spec"] : [] }
    book.workflow = workflow
    func serve(_ repo: String) throws -> String? {
        try WorkflowServing.serve([WorkflowServing.Request(path: box.at(repo), project: repo, purpose: .personal)], workflow: workflow, playbook: book, outDirectory: out).problems[box.at(repo)]
    }
    func stop(_ repo: String) { if let record = WorkflowServing.load(from: out).repos[box.at(repo)] { _ = WorkflowServing.stop(record, repo: box.at(repo)) } }
    _ = try box.git("dangling", "init", "-q")
    let nowhere = try serve("dangling")
    check(nowhere?.contains("AGENTS.md") == true, "serving says that the notice has nowhere to go")
    expectEqual(box.target("dangling/AGENTS.md"), "gone.md", "and leaves the link")
    stop("dangling")
    expectEqual(box.target("dangling/AGENTS.md"), "gone.md", "and so does stopping")

    let exclude = "listed/.git/info/exclude"
    try box.write("/keys.env\n", exclude)
    expectEqual(try serve("listed"), nil, "a repo with an ignore list is served")
    let listed = box.data(exclude) ?? Data()
    try box.write(listed + latin, exclude)
    let unlisted = try serve("listed")
    check(unlisted?.contains("exclude") == true, "serving again says when the list can't be read")
    try box.write(listed, exclude)
    stop("listed")
    expectEqual(box.text(exclude), "/keys.env\n", "and once it can, stopping still takes its own lines out")
}

// MARK: - Folders that came with someone else's code

func trustedFolderChecks() throws {
    let box = try Sandbox("trusted")
    defer { box.remove() }
    try box.folder("Code/work/shop/src")
    try box.folder("Code/work/theirs/src")
    try box.folder("home/Documents/GitHub/tool/src")
    let mine = try DataFolder.create(in: box.url.appendingPathComponent("Code"))
    let theirs = try DataFolder.create(in: box.url.appendingPathComponent("Code/work/theirs"))
    func find(_ cwd: String, opened: [String] = [], saved: String? = nil) -> (folder: String?, passedOver: String?) {
        let found = GraphLocator.find(cwd: box.at(cwd), home: box.at("home"), saved: { $0 == DataFolder.settingsKey ? saved.map(box.at) : nil }, mapped: { opened.map(box.at) })
        func short(_ url: URL?) -> String? { url.map { String($0.path.dropFirst(box.url.path.count + 1)) } }
        return (short(found.folder), short(found.passedOver))
    }
    let own = "Code/" + mine.lastPathComponent, planted = "Code/work/theirs/" + theirs.lastPathComponent

    expectEqual(find("Code/work/shop/src", opened: ["Code"]).folder, own, "a folder that's been opened in Graphitree is found from inside a project")
    let passed = find("Code/work/theirs/src", opened: ["Code"])
    expectEqual(passed.folder, own, "one that came with a repo doesn't answer for the owner")
    expectEqual(passed.passedOver, planted, "and it's told that it was passed over")
    expectEqual(find("Code/work/shop/src", opened: ["Code"]).passedOver, nil, "with none in the way, there's nothing to tell")
    expectEqual(find("Code/work/theirs/src", opened: ["Code", "Code/work/theirs"]).folder, planted, "once it's been opened there, the nearer one is used")
    expectEqual(find("Code/work/theirs/src", saved: own).folder, own, "the one that's open counts, with nothing on the list yet")
    expectEqual(find("Code/work/theirs/src").folder, nil, "when nothing was ever opened, there's no guessing")

    // The app asks before it opens one this Mac has never opened.
    func knows(_ folder: String, opened: [String] = [], saved: String? = nil) -> Bool {
        GraphLocator.knows(URL(fileURLWithPath: box.at(folder), isDirectory: true), home: box.at("home"), saved: { $0 == DataFolder.settingsKey ? saved.map(box.at) : nil }, mapped: { opened.map(box.at) })
    }
    check(!knows(planted, opened: ["Code"]), "one that came with a repo isn't known, though the folder above it is")
    check(knows(planted, opened: ["Code/work/theirs"]), "it is once it's been opened")
    check(knows(own, saved: own), "and so is the open one, with nothing on the list yet")
    // A repo with that file at its top would be such a folder itself.
    try box.write(#"{"version": 1}"#, "Code/posing/graphitree.json")
    check(!knows("Code/posing", opened: ["Code"]), "a repo that is one itself isn't known, with the folder it's in opened")
    check(knows("Code/posing", saved: "Code/posing"), "unless it's the one that's open")
    check(knows("Code/posing", opened: ["Code", "Code/posing"]), "or was opened before")
    // What was opened there is the folder inside it, and a later pull can bring the file.
    try box.write(#"{"version": 1}"#, "Code/work/theirs/graphitree.json")
    check(!knows("Code/work/theirs", opened: ["Code", "Code/work/theirs"]), "a repo whose own folder was opened isn't known as one itself")
    check(knows(planted, opened: ["Code", "Code/work/theirs"]), "and that folder still is")
    expectEqual(GraphLocator.remembered(URL(fileURLWithPath: box.at("Code/posing"))), box.at("Code/posing"), "one with a name of its own is remembered as itself, not as the folder around it")
    expectEqual(GraphLocator.remembered(URL(fileURLWithPath: box.at(planted))), box.at("Code/work/theirs"), "any other as the folder it's in")
    try FileManager.default.removeItem(atPath: box.at("Code/work/theirs/graphitree.json"))

    // The usual place needs no opening, even when another folder is the open one.
    let usual = try DataFolder.create(in: box.url.appendingPathComponent("home/Documents/GitHub"))
    expectEqual(find("home/Documents/GitHub/tool/src", saved: own).folder, "home/Documents/GitHub/" + usual.lastPathComponent, "the folder in Documents/GitHub is the owner's")
    let inUsual = "home/Documents/GitHub/" + usual.lastPathComponent
    check(knows(inUsual), "so it's known")
    // Opened through a link, and asked from the real path.
    try box.link("shortcut", to: "Code")
    expectEqual(find("Code/work/shop/src", opened: ["shortcut"], saved: "home/Documents/GitHub").folder, own, "a folder opened through a link is the same folder")
    check(knows(own, opened: ["shortcut"]), "and it's known by either path")
}

// MARK: - Secrets in what's sent

func secretsChecks() {
    func hides(_ secret: String, in text: String, _ what: String) {
        let sent = SessionDigest.redacted(text)
        check(!sent.contains(secret) && sent.contains("[redacted]"), "\(what) \(sent.contains(secret) ? "is still in: \(sent)" : "is taken out")")
    }
    hides("hunter2", in: "spring.datasource.hikari.production.primary.password=hunter2", "one after a setting with a long name")
    hides("hunter2", in: String(repeating: "a", count: 90) + "_password_" + "for_the_staging_database: hunter2", "one with a longer name still")
    hides("hunter2", in: "DB_PASSWORD=hunter2 npm start", "a password in a setting's name")
    hides("hunter2", in: "POSTGRES_PASSWORD: hunter2", "one in a YAML setting")
    hides("abc123", in: "export STRIPE_SECRET_KEY=abc123", "a key with words around it")
    hides("hunter2", in: #"{"user": "ann", "password": "hunter2"}"#, "a password in JSON")
    hides("correct horse", in: #"{"password": "correct horse battery"}"#, "one with spaces")
    hides("battery", in: "passphrase = 'correct horse battery'", "one in single quotes")
    hides("hunter2", in: #"{\"password\":\"hunter2\",\"user\":\"ann\"}"#, "one in JSON inside a string")
    hides("hunter2", in: "clientSecret: \"hunter2\"", "one in a name written as one word")
    hides("hunter2", in: "postgres://ann:hunter2@db.example.com:5432/shop", "a password in a database address")
    hides("p@ss/w", in: "mysql://ann:p@ss/w@db.example.com/shop", "one with signs in it")
    hides("hunter2", in: "redis://:hunter2@cache.example.com", "one with no user")
    // Put together here, so that GitHub's own search for secrets doesn't take the made-up ones for real.
    let made = "4eC39HqLyjWDarjtT1zdp7dc"
    for (start, what) in [("sk_live_", "a Stripe key"), ("rk_test_", "a restricted one"), ("whsec_", "a webhook's"), ("glpat-", "a GitLab token"), ("npm_", "an npm token")] {
        hides(start + made, in: "charge with \(start + made) please", what)
    }
    hides("abc.def-123", in: "-H 'Authorization: Bearer abc.def-123'", "a bearer token")
    hides("hunter2", in: "mycli login --password hunter2 --verbose", "a password after a flag")
    hides("hunter2", in: "curl -u ann:hunter2 https://example.com", "curl's")
    hides("hunter2", in: "the password is hunter2", "one in a sentence")
    hides("hunter2", in: "the password is: hunter2", "one after a colon in a sentence")
    hides("hunter2", in: "**Password:** hunter2", "one after a name in bold")
    hides("hunter2", in: "DB_PASS=hunter2", "one in a shortened name")
    hides("hunter2", in: #"{"user":"ann","pass":"hunter2"}"#, "one in JSON with a shortened name")
    hides("hunter2", in: "smtpPass: hunter2", "one in a shortened name written as one word")
    hides("hunter2", in: "<password>hunter2</password>", "one in XML")
    hides("hunter2", in: "CREATE USER ann WITH PASSWORD 'hunter2'", "one in SQL")
    hides("abc123def", in: "API key: abc123def", "a key whose name has a space")
    hides("wJalrXUtnFEMI/K7MDENG/bPxRfiCY", in: "Secret access key: wJalrXUtnFEMI/K7MDENG/bPxRfiCY", "one from AWS")
    hides("abc123def", in: "my api key is abc123def", "a key in a sentence")
    hides("ter2", in: #"PASSWORD='hun'\''ter2'"#, "the end of one with a quote in it")
    hides("ter2", in: #"password="hun"ter2""#, "the end of one with a double quote in it")
    hides("horse", in: #"password = """correct horse""""#, "one in three quotes")
    hides("horse", in: #"password: "correct horse"#, "one whose quote never closes")
    hides("abc123", in: #"let apiKey: String = "abc123""#, "one in Swift, after its type")
    hides("abc123", in: "const API_KEY: string = 'abc123'", "one in TypeScript")
    hides("hunter2", in: #"password: Optional[str] = "hunter2""#, "one in Python")
    hides("bWFkZSB1cA", in: "-----BEGIN PGP PRIVATE KEY BLOCK-----\n\nbWFkZSB1cA\n-----END PGP PRIVATE KEY BLOCK-----", "a PGP key")

    let kept = "DB_PASSWORD=hunter2 npm start"
    expectEqual(SessionDigest.redacted(kept), "DB_PASSWORD=[redacted] npm start", "what's around it stays")
    expectEqual(SessionDigest.redacted("postgres://ann:hunter2@db.example.com/shop"), "postgres://ann:[redacted]@db.example.com/shop", "and so does the address")
    expectEqual(SessionDigest.redacted(#"{"password":"hunter2","user":"ann"}"#), #"{"password":"[redacted]","user":"ann"}"#.replacingOccurrences(of: #""[redacted]""#, with: "[redacted]"), "and the rest of the JSON")
    // Whatever quotes are in it, all of a value without spaces goes, as it always has.
    var dice = Dice(state: 7)
    let odd = (0..<400).map { _ in (0...Int(dice.next() % 8)).map { _ in dice.pick(["a", "7", "'", "\"", "\\", "`"]) }.joined() }
        .filter { SessionDigest.redacted("password=" + $0) != "password=[redacted]" }
    expectEqual(odd, [], "a value goes whole, whatever quotes are in it")
    for ordinary in [
        "Look at http://localhost:3000/login and https://example.com/a:b", "Use git@github.com:ann/shop.git, not https",
        "The password field needs a label, and the token count is off", "basic layout first, then the bearer of bad news",
        "The label 'Password:' is misaligned. Use the shared field, and don't touch the schema", #"Change "API key:" to "Key:" in the form"#,
        "Rename secretary to assistant in work/shop/src/roles.ts", "Mail ann@example.com about ssh://git@example.com/shop",
    ] { expectEqual(SessionDigest.redacted(ordinary), ordinary, "ordinary words stay") }

    // A note has long names and numbers of its own, and still no key.
    for ordinary in ["Design tokens: colours live in one file", "max_tokens: 4096", "commit 4f9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a", "notes/2026-12-24-phase2-step3-of-the-ipv6-and-sha256-work-v2.md", "originSessionId: 1b9d6bcd-bbfd-4b2d-9b5d-ab8dfbbd4bed", "See 2026-12-24-notes-in-the-data-folder-design-v2.md", "/var/folders/xq/T/made-up-notes-1B9D6BCD-BBFD-4B2D-9B5D-AB8DFBBD4BED/a.ts", "Fixed in f863fde", "internationalizationconfigurationloader",
                     "Call getPresignedS3UploadUrl", "createEC2InstanceProfile", "handleOAuth2RedirectCallback", "Output tokens: 35k of 1.2M", "input_tokens=4,096", "Design tokens = `--accent`"] {
        check(!SessionDigest.hasSecret(ordinary), "a note can have this: \(ordinary)")
    }
    for secret in ["HOSTING_API_KEY=01234567-89ab-cdef-0123-456789abcdef", "password: 01234567-89ab-cdef-0123-456789abcdef", "A3-ASWWYB-798JRY-LJVD4-23DC2-86TVM-H43EB", "ABC12-DEF34-GHJ56-KLM78-NPQ90-RST12", "DB_PASSWORD=hunter2", "Bearer abc123def456", "sk-ant-api03-hunter2AbCdEf0123456789", "Use 4f9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c", "-----BEGIN PRIVATE KEY-----\nabc", "it is aB3xY9kL2mN8pQ4rS7tV1wZ6",
                   "access_tokens=4f9a8b7c6d5e", "Auth tokens: 4f9a8b7c6d5e", "The password `hunter2x` works"] {
        check(SessionDigest.hasSecret(secret), "a note can't have this: \(secret.prefix(12))…")
    }
    // Made-up tokens of the kind that can go in a link, which have dashes in them.
    var throwing = Dice(state: 7)
    let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
    let missedKeys = (0..<5000).filter { _ in !SessionDigest.hasSecret("It's a1" + String((0..<20).map { _ in throwing.pick(Array(letters.dropLast(2))) }) + " now") }.count
    check(missedKeys < 25, "a note can't have a key of 22 letters and digits, \(missedKeys) of 5000 got through")
    for length in [32, 40, 43] {
        let missed = (0..<2000).filter { _ in !SessionDigest.hasSecret("It's " + String((0..<length).map { _ in throwing.pick(letters) }) + " now") }.count
        check(missed < 100, "a note can't have a token of \(length), \(missed) of 2000 got through")
    }

    // A long message is cut, and what's left of a secret at the cut may not look like one.
    for secret in ["postgres://ann:hunter2@db.example.com/shop", "sk-ant-api03-hunter2AbCdEf0123456789"] {
        for end in 0...50 {
            let text = SessionReader.typedText(String(repeating: "word ", count: 160).dropLast(end) + " " + secret) ?? ""
            if SessionDigest.redacted(text).contains("hunt") { check(false, "a secret cut short is still in: \(SessionDigest.redacted(text).suffix(40))"); break }
        }
    }

    for end in ["\n", "\r\n", "\r"] {
        var pasted = SessionScan()
        pasted.messages = [SessionMessage(date: .now, cwd: "/r/shop", text: ["Use this:", "-----BEGIN PRIVATE KEY-----", "bWFkZSB1cA", "bW9yZQ", "-----END PRIVATE KEY-----"].joined(separator: end))]
        let sent = SessionDigest.make(pasted, root: "/r", scheme: ProjectScheme(singleRepoName: nil))
        check(!sent.contains("bWFkZSB1cA") && !sent.contains("bW9yZQ"), "a private key goes whole, whichever line ends it has (\(end.debugDescription))")
    }

    var scan = SessionScan()
    scan.messages = [SessionMessage(date: .now, cwd: "/r/shop", text: "Install it with the token in the address")]
    scan.installs = [InstalledPackage(name: "git+https://ann:hunter2@example.com/kit.git", cwd: "/r/shop", date: .now)]
    check(!SessionDigest.make(scan, root: "/r", scheme: ProjectScheme(singleRepoName: nil)).contains("hunter2"), "the list of installed packages is cleaned too")

    // Long pasted text takes no longer than it should.
    let long = String(repeating: "a-b.c_", count: 10_000), started = Date.now
    _ = SessionDigest.redacted(long)
    check(Date.now.timeIntervalSince(started) < 5, "a very long message is cleaned in \(Date.now.timeIntervalSince(started).formatted(.number.precision(.fractionLength(1)))) s")
}

// MARK: - Backups and the person's own git settings

func backupSettingsChecks() throws {
    let box = try Sandbox("git-settings")
    defer { box.remove() }
    // Signs everything with a program that fails, runs hooks that refuse, ignores what a backup writes,
    // refuses Unix line ends, and runs every file through a program that isn't there.
    for hook in ["pre-commit", "commit-msg", "pre-push"] {
        try box.write("#!/bin/sh\necho \"\(hook) says no\" >&2\nexit 1\n", "hooks/\(hook)")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.at("hooks/\(hook)"))
    }
    try box.write("*.md\n", "ignored")
    try box.write("*.json\n", "template/info/exclude")
    try box.write("* filter=gone\n", "attributes")
    try box.write("""
    [commit]
    \tgpgSign = true
    [push]
    \tgpgSign = true
    [gpg]
    \tprogram = /usr/bin/false
    [core]
    \thooksPath = \(box.at("hooks"))
    \texcludesFile = \(box.at("ignored"))
    \tattributesFile = \(box.at("attributes"))
    \tautocrlf = true
    \tsafecrlf = true
    [filter "gone"]
    \tclean = /made-up/gone
    \trequired = true
    [merge]
    \tverifySignatures = true
    [init]
    \ttemplateDir = \(box.at("template"))
    [url "git@github.com:"]
    \tinsteadOf = https://github.com/
    \tpushInsteadOf = https://github.com/
    """, "gitconfig")
    let before = getenv("GIT_CONFIG_GLOBAL").map { String(cString: $0) }
    setenv("GIT_CONFIG_GLOBAL", box.at("gitconfig"), 1)
    defer { if let before { setenv("GIT_CONFIG_GLOBAL", before, 1) } else { unsetenv("GIT_CONFIG_GLOBAL") } }

    _ = try ProcessRunner.run("/usr/bin/git", ["init", "-q", "--bare", "-b", "main", box.at("remote.git")], timeout: 30)
    let mirror = try GitMirror(directory: box.url.appendingPathComponent("copy"), remote: box.at("remote.git"), login: nil)
    let backUp = {
        try mirror.prepare()
        try mirror.catchUp()
        try mirror.replaceContents(with: ["README.md": Data("Made up.\n".utf8), "folders.json": Data("{}".utf8)])
        _ = try mirror.commit(message: "Back up", identity: GitIdentity(name: "Ann", email: "ann@example.com"))
        try mirror.push()
    }
    expectEqual(failure(backUp), nil, "a backup goes through whatever the person's git signs with, or their hooks say")
    let held = try ProcessRunner.run("/usr/bin/git", ["--git-dir", box.at("remote.git"), "ls-tree", "--name-only", "main"], timeout: 30).output
    expectEqual(held, "README.md\nfolders.json\n", "and holds every file, also ones their git ignores everywhere")

    // Another Mac pushes a backup, which this one takes in before its next.
    let other = try GitMirror(directory: box.url.appendingPathComponent("other"), remote: box.at("remote.git"), login: nil)
    try other.prepare()
    try other.replaceContents(with: ["README.md": Data("Made up elsewhere.\n".utf8), "folders.json": Data("{}".utf8)])
    _ = try other.commit(message: "Back up", identity: GitIdentity(name: "Bea", email: "bea@example.com"))
    try other.push()
    expectEqual(failure(backUp), nil, "a backup from another Mac is taken in, signed or not")

    // With an account picked, the address stays the one that account's sign-in is for.
    let address = "https://github.com/ann/kb.git"
    for push in [[], ["--push"]] {
        _ = try mirror.git(["remote", "set-url", "origin", address])
        expectEqual(try mirror.git(GitMirror.signedIn(to: address, gh: "/made-up/gh") + ["remote", "get-url"] + push + ["origin"]).output, address + "\n", "a rewritten address doesn't change which account \(push.isEmpty ? "reads" : "pushes")")
    }
}

// MARK: - Repos with one folder of skills

func oneSkillsFolderChecks() throws {
    var spec = PlaybookSkill(name: "write-spec"), pass = PlaybookSkill(name: "review-pass")
    (spec.description, spec.body) = ("Write the design before building.", "Say the problem first.")
    (pass.description, pass.body, pass.claudeOnly) = ("Review a change before merging.", "Read the diff.", true)
    var book = Playbook(), workflow = Workflow.standard
    book.skills = [spec, pass]
    for index in workflow.stations.indices { workflow.stations[index].skills = [] }
    workflow.stations[0].skills = ["write-spec", "review-pass"]
    book.workflow = workflow

    // One folder is a link to the other, with a skill of the repo's own in it, or with nothing there yet.
    for (link, target, real, isThere) in [
        (".claude/skills", "../.agents/skills", ".agents/skills", true), (".agents/skills", "../.claude/skills", ".claude/skills", true),
        (".claude/skills", "../.agents/skills", ".agents/skills", false), (".agents/skills", "../.claude/skills", ".claude/skills", false),
        (".claude", ".agents", ".agents/skills", true), (".claude", ".agents", ".agents/skills", false), (".agents", ".claude", ".claude/skills", false),
    ] {
        let box = try Sandbox("one-folder")
        defer { box.remove() }
        let what = "\(link) to \(target)\(isThere ? "" : ", which isn't there yet")"
        let out = try DataFolder.create(in: box.url), repo = box.at("shop")
        try PlaybookFile.save(book, to: out)
        try box.folder("shop")
        _ = try box.git("shop", "init", "-q")
        if isThere { try box.write("---\nname: ours\ndescription: Ours.\n---\n\nOurs.\n", "shop/\(real)/ours/SKILL.md") }
        try box.link("shop/\(link)", to: target)
        let links = ["\(real)/write-spec", "\(real)/review-pass"]
        func there() -> [String] { links.filter { box.target("shop/" + $0) != nil } }
        func record() -> WorkflowServing.Repo? { WorkflowServing.load(from: out).repos[repo] }

        let result = try WorkflowServing.serve([WorkflowServing.Request(path: repo, project: "shop", purpose: .personal)], workflow: workflow, playbook: book, outDirectory: out)
        expectEqual(result.problems, [:], "\(what): serving goes cleanly")
        expectEqual(record()?.links ?? [], links, "\(what): each skill is linked once, in the folder that's there")
        for save in 1...3 {
            WorkflowServing.refreshStore(outDirectory: out)
            expectEqual(there(), links, "\(what): after save \(save) they're still there")
        }
        let seen = try box.git("shop", "status", "--porcelain", "--untracked-files=all")
        check(!seen.contains("write-spec") && !seen.contains("review-pass"), "\(what): and git doesn't see them")
        if let record = record() { expectEqual(WorkflowServing.stop(record, repo: repo), [], "\(what): stopping goes cleanly") }
        expectEqual(there(), [], "\(what): and takes them away")
        expectEqual(box.target("shop/" + link), target, "\(what): the repo's own link stays")
    }

    // A folder of skills that isn't in the repo is someone's own, and other repos can share it.
    for link in [".claude/skills", ".agents/skills", ".claude"] {
        let box = try Sandbox("elsewhere")
        defer { box.remove() }
        let out = try DataFolder.create(in: box.url)
        try PlaybookFile.save(book, to: out)
        try box.folder("shop")
        try box.folder("mine/skills")
        _ = try box.git("shop", "init", "-q")
        try box.link("shop/\(link)", to: box.at(link == ".claude" ? "mine" : "mine/skills"))
        let plan = WorkflowServing.plan(workflow: workflow, playbook: book, repo: box.at("shop"), project: "shop", purpose: .personal, own: [], covers: [:], store: WorkflowServing.storeURL(out))
        // Other tools read `.agents/skills`, so where only Claude Code's folder is elsewhere they still get theirs.
        let others = link == ".agents/skills" ? [] : [".agents/skills/write-spec"]
        expectEqual(plan.links.map(\.path), others, "a \(link) outside the repo is left alone")
        expectEqual(plan.skipped.filter { $0.reason.contains("outside this repo") }.map(\.skill), ["write-spec", "review-pass"], "and said")
        _ = try WorkflowServing.serve([WorkflowServing.Request(path: box.at("shop"), project: "shop", purpose: .personal)], workflow: workflow, playbook: book, outDirectory: out)
        for _ in 1...2 { WorkflowServing.refreshStore(outDirectory: out) }
        expectEqual(WorkflowServing.load(from: out).repos[box.at("shop")]?.links ?? [], others, "also after the next saves")
        expectEqual(try FileManager.default.contentsOfDirectory(atPath: box.at("mine/skills")), [], "with nothing put in it")
    }

    // Served when they were two folders, then made one.
    let box = try Sandbox("became-one")
    defer { box.remove() }
    let out = try DataFolder.create(in: box.url), repo = box.at("shop")
    try PlaybookFile.save(book, to: out)
    try box.folder("shop")
    _ = try box.git("shop", "init", "-q")
    _ = try WorkflowServing.serve([WorkflowServing.Request(path: repo, project: "shop", purpose: .personal)], workflow: workflow, playbook: book, outDirectory: out)
    try FileManager.default.removeItem(atPath: box.at("shop/.claude/skills"))
    try box.link("shop/.claude/skills", to: "../.agents/skills")
    for _ in 1...2 { WorkflowServing.refreshStore(outDirectory: out) }
    expectEqual(WorkflowServing.load(from: out).repos[repo]?.links ?? [], [".agents/skills/write-spec", ".agents/skills/review-pass"], "a repo that joined its two folders later has each skill once")
    check(box.text("shop/.claude/skills/write-spec/SKILL.md") == spec.skillText, "and Claude Code still reads it")

    // The other way round, the folder that's left holds Graphitree's own links to the one that went.
    try box.folder("till")
    _ = try box.git("till", "init", "-q")
    _ = try WorkflowServing.serve([WorkflowServing.Request(path: box.at("till"), project: "till", purpose: .personal)], workflow: workflow, playbook: book, outDirectory: out)
    try FileManager.default.removeItem(atPath: box.at("till/.agents/skills"))
    try box.link("till/.agents/skills", to: "../.claude/skills")
    for save in 1...2 {
        WorkflowServing.refreshStore(outDirectory: out)
        check(box.text("till/.agents/skills/write-spec/SKILL.md") == spec.skillText, "joined the other way, it's there after save \(save)")
    }
}

// MARK: - Asking servers

func networkChecks() throws {
    let session = URLSession.uncached
    check(session.configuration.urlCache == nil, "what a server answers is never written to a cache")
    check(session.configuration.httpCookieStorage !== HTTPCookieStorage.shared, "nor its cookies")
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    var saving: [String] = []
    for folder in ["App", "CLI", "Shared", "Widget"] {
        for case let path as String in FileManager.default.enumerator(atPath: root.appendingPathComponent(folder).path) ?? .init() where path.hasSuffix(".swift") {
            let text = try String(contentsOf: root.appendingPathComponent(folder + "/" + path), encoding: .utf8)
            if text.contains("URLSession.shared") { saving.append(folder + "/" + path) }
        }
    }
    expectEqual(saving.sorted(), [], "nothing asks a server through the shared session, which keeps answers in a file")
}
