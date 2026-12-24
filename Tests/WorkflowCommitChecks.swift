import Foundation

// Checks for committing and pushing a served repo's notice. Every repo is made up, in a temporary
// folder, and pushes to a bare repo beside it. Nothing leaves this Mac. Called from main.swift.

func workflowCommitChecks() throws {
    let manager = FileManager.default
    let base = manager.temporaryDirectory.appendingPathComponent("graphitree-commit-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: base) }
    let out = base.appendingPathComponent("graphify-out")
    try manager.createDirectory(at: out, withIntermediateDirectories: true)
    let store = WorkflowServing.storeURL(out)
    let notice = WorkflowServing.noticeText

    @discardableResult
    func git(_ repo: String, _ arguments: String..., allowFailure: Bool = false) throws -> String {
        let result = try ProcessRunner.run("/usr/bin/git", ["-C", repo] + arguments, timeout: 60)
        if result.status != 0 && !allowFailure { check(false, "made-up repo: git \(arguments.joined(separator: " ")): \(result.errors)") }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func write(_ text: String, _ path: String) throws {
        try manager.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
    /// The files on a made-up remote's main.
    func pushed(_ name: String) -> String { (try? git(bare(name), "ls-tree", "--name-only", "main")) ?? "" }
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    func bare(_ name: String) -> String { base.appendingPathComponent("remotes/\(name).git").path }
    /// A repo with one commit, pushed to a bare repo beside it unless `remote` is false.
    func makeRepo(_ name: String, files: [String: String] = ["README.md": "# Made up\n"], remote: Bool = true) throws -> String {
        let repo = WorkflowServing.standard(base.appendingPathComponent("personal/\(name)").path)
        try manager.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try git(repo, "init", "-q", "-b", "main")
        for (key, value) in [("user.name", "Potter"), ("user.email", "potter@example.com"), ("commit.gpgsign", "false"), ("core.hooksPath", ".git/hooks")] { try git(repo, "config", key, value) }
        for (path, text) in files { try write(text, repo + "/" + path) }
        try git(repo, "add", "-A")
        try git(repo, "commit", "-q", "-m", "start")
        if remote {
            try manager.createDirectory(atPath: bare(name), withIntermediateDirectories: true)
            try git(bare(name), "init", "-q", "--bare", "-b", "main")
            try git(repo, "remote", "add", "origin", bare(name))
            try git(repo, "push", "-q", "-u", "origin", "main")
        }
        return repo
    }
    @discardableResult
    func serve(_ repo: String, isShared: Bool = false) throws -> WorkflowServing.Repo {
        let plan = WorkflowServing.plan(workflow: .standard, playbook: Playbook(), repo: repo, project: "personal/x", purpose: .personal, own: [], covers: [:], store: store, isShared: isShared)
        let record = try WorkflowServing.apply(plan, repo: repo, covers: [:], previous: nil).record
        var book = WorkflowServing.load(from: out)
        book.repos[repo] = record
        try WorkflowServing.save(book, to: out)
        return record
    }
    func hook(_ folder: String, _ name: String, _ script: String) throws {
        try write("#!/bin/sh\n" + script + "\n", folder + "/hooks/" + name)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder + "/hooks/" + name)
    }
    let agents = "AGENTS.md"

    // In step with its remote, with other work under way.
    let kiln = try makeRepo("kiln", files: ["README.md": "# Kiln\n", "a.txt": "1\n", "b.txt": "1\n"])
    expectEqual(WorkflowCommit.step(WorkflowCommit.look(agents, repo: kiln)).text, "Commits AGENTS.md on main and pushes", "before serving, a repo in step says it commits and pushes")
    try serve(kiln)
    try write("2\n", kiln + "/a.txt")
    try git(kiln, "add", "a.txt")
    try write("2\n", kiln + "/b.txt")
    var look = WorkflowCommit.look(agents, repo: kiln)
    check(look.state == .notCommitted && look.isDirty && look.isConnected && !look.hasOtherChanges, "a notice just written isn't committed, and other work is seen")
    expectEqual(WorkflowCommit.step(look).text, "Commits AGENTS.md on main and pushes. Your other changes stay as they are", "and the sheet says it stays")
    var sent = WorkflowCommit.send(agents, repo: kiln)
    check(sent.didCommit && sent.didPush && sent.state == .ready && sent.text == "Committed and pushed", "it's committed and pushed: \(sent.text)")
    expectEqual(try git(kiln, "show", "--format=", "--name-only", "HEAD"), agents, "the commit holds only the notice's file")
    expectEqual(try git(bare("kiln"), "show", "main:AGENTS.md"), notice, "the remote's main has the notice")
    expectEqual(try git(kiln, "status", "--porcelain"), "M  a.txt\n M b.txt", "what was staged is still staged, and what wasn't isn't")

    // Served by an earlier version, then stopped and served again for the newer notice.
    let engobe = try makeRepo("engobe", files: [agents: "# Engobe\n\nBe kind.\n\n" + WorkflowServing.earlierNotices[0] + "\n"])
    var engobeRecord = try serve(engobe)
    // As the version that wrote it left it on record.
    engobeRecord.notice = agents
    check(WorkflowCommit.look(agents, repo: engobe).state == .ready, "a repo that still has its earlier notice has nothing to commit")
    _ = WorkflowServing.stop(engobeRecord, repo: engobe)
    // The Serve sheet says what will happen before the newer notice is in the folder.
    expectEqual(WorkflowCommit.step(WorkflowCommit.look([(repo: engobe, file: agents)], serving: true)[engobe]!).text, "Commits AGENTS.md on main and pushes", "before serving it again, the sheet says the newer notice will be pushed")
    check(WorkflowCommit.look(agents, repo: engobe).state == .ready, "while a notice someone took out by hand isn't something to commit")
    try serve(engobe)
    var newer = WorkflowCommit.look(agents, repo: engobe)
    check(read(engobe + "/" + agents)?.contains(notice) == true && newer.state == .notCommitted, "the newer notice in the folder isn't the earlier one in the commit")
    expectEqual(WorkflowCommit.step(newer).text, "Commits AGENTS.md on main and pushes", "so there's something to commit")
    expectEqual(WorkflowCommit.step(newer, wanting: false).commits, true, "and taking it out again would be a commit too")
    try hook(bare("engobe"), "pre-receive", "exit 1")
    let refused = WorkflowCommit.send(agents, repo: engobe)
    check(refused.didCommit && WorkflowCommit.look(agents, repo: engobe).state == .notPushed, "a refused push of it waits, though the remote has the earlier one")
    try manager.removeItem(atPath: bare("engobe") + "/hooks/pre-receive")
    let renewed = WorkflowCommit.send(agents, repo: engobe)
    check(renewed.didPush && renewed.state == .ready, "it goes through once it may: \(renewed.text)")
    let there = try git(bare("engobe"), "show", "main:AGENTS.md")
    check(there.contains(notice), "and the remote's main has the newer one")
    expectEqual(try git(engobe, "log", "-1", "--format=%s"), "Update the workflow notice in AGENTS.md", "under a message that says it was there before")
    newer = WorkflowCommit.look(agents, repo: engobe)
    check(newer.state == .ready && !newer.hasOtherChanges, "after which there's nothing left to do")

    // The same without stopping: the notice is updated where it stands, here at the top.
    let sgraffito = try makeRepo("sgraffito", files: [agents: WorkflowServing.earlierNotices[1] + "\n\n# Sgraffito\n\nBe quick.\n"])
    try serve(sgraffito)
    let sgraffitoRecord = WorkflowServing.load(from: out).repos[sgraffito]
    var older = WorkflowCommit.look(agents, repo: sgraffito)
    check(older.isNoticeOlder && older.state == .ready, "a repo with an earlier notice can be updated, and is ready as it is")
    expectEqual(try WorkflowServing.updateNotice(in: sgraffito), agents, "it's updated")
    older = WorkflowCommit.look(agents, repo: sgraffito)
    check(!older.isNoticeOlder && older.state == .notCommitted && !older.hasOtherChanges, "then it's something to commit, with nothing else in it")
    expectEqual(WorkflowServing.load(from: out).repos[sgraffito], sgraffitoRecord, "what's on record for the repo stays: its links, and when it was set up")
    let updated = WorkflowCommit.send(agents, repo: sgraffito)
    check(updated.didPush && updated.state == .ready, "commit and push takes it from there: \(updated.text)")
    expectEqual(try git(bare("sgraffito"), "show", "main:AGENTS.md"), notice + "\n\n# Sgraffito\n\nBe quick.", "and only the notice changed")
    // Updated on another Mac and not pulled here yet.
    try git(sgraffito, "reset", "-q", "--hard", "HEAD~1")
    older = WorkflowCommit.look(agents, repo: sgraffito)
    check(!older.isNoticeOlder, "a repo whose remote has today's notice needs a pull, not an update")
    // Stopped and served again by 0.14.0, which left the gap where the notice was, and put the newer
    // one at the end. It's Graphitree's gap, so the notice can still go.
    let sigillata = try makeRepo("sigillata", files: [agents: "# Sigillata\n\n" + WorkflowServing.earlierNotices[0] + "\n\n## Slips\n\nRed.\n"])
    try serve(sigillata)
    try write("# Sigillata\n\n\n\n## Slips\n\nRed.\n\n" + notice + "\n", sigillata + "/" + agents)
    check(!WorkflowCommit.look(agents, repo: sigillata).hasOtherChanges, "a gap an earlier version left isn't the person's change")
    try git(sigillata, "commit", "-q", "-am", "Newer notice")
    expectEqual(WorkflowCommit.send(agents, repo: sigillata).didPush, true, "nor is it once committed, so it can be pushed")
    let crlf = try makeRepo("terrazzo", files: [agents: "# Terrazzo\r\n\r\nBe quick.\r\n"])
    try write("# Terrazzo\n\nBe quick.\n\n" + notice + "\n", crlf + "/" + agents)
    check(WorkflowCommit.look(agents, repo: crlf).hasOtherChanges, "other line endings in the whole file are the person's change")
    try write("# Sigillata\n\n## Slips\n\nRed, and thin.\n\n" + notice + "\n", sigillata + "/" + agents)
    check(WorkflowCommit.look(agents, repo: sigillata).hasOtherChanges, "while a word of theirs is")
    // Taking out a notice in the middle is only that to git.
    let majolica = try makeRepo("majolica", files: [agents: "# Majolica\n\n" + notice + "\n\n## Glazes\n\nTin.\n"])
    var majolicaRecord = try serve(majolica)
    majolicaRecord.notice = agents
    _ = WorkflowServing.stop(majolicaRecord, repo: majolica)
    expectEqual(read(majolica + "/" + agents), "# Majolica\n\n## Glazes\n\nTin.\n", "a notice in the middle leaves no gap")
    check(!WorkflowCommit.look(agents, repo: majolica).hasOtherChanges, "and taking it out isn't mistaken for the person's own change")
    expectEqual(WorkflowCommit.send(agents, repo: majolica, wanting: false).didPush, true, "so it can be committed and pushed")

    expectEqual(try git(kiln, "log", "-1", "--format=%an <%ae> %s"), "Potter <potter@example.com> Add the workflow notice to AGENTS.md", "the commit is the repo's owner's, by the repo's own settings")
    look = WorkflowCommit.look(agents, repo: kiln)
    check(look.state == .ready && !WorkflowCommit.step(look).doesSomething, "then there's nothing left to do")
    let head = try git(kiln, "rev-parse", "HEAD")
    _ = WorkflowCommit.send(agents, repo: kiln)
    expectEqual(try git(kiln, "rev-parse", "HEAD"), head, "and doing it again does nothing")

    // Stop serving takes the notice back out, there too.
    if let record = WorkflowServing.load(from: out).repos[kiln] { _ = WorkflowServing.stop(record, repo: kiln) }
    look = WorkflowCommit.look(agents, repo: kiln)
    check(look.state(wanting: false) == .notCommitted && WorkflowCommit.step(look, wanting: false).pushes, "once stopped, the notice is still on the remote")
    sent = WorkflowCommit.send(agents, repo: kiln, wanting: false)
    check(sent.didPush && sent.state == .ready, "taking it out is committed and pushed: \(sent.text)")
    check(!pushed("kiln").contains(agents), "the file Graphitree made is gone from the remote's main")
    expectEqual(try git(kiln, "status", "--porcelain"), "M  a.txt\n M b.txt", "and the other work is still as it was")

    // A repo's own agent file, with the notice at its end.
    let rules = "# Glaze\n\nRun the tests before you push.\n"
    let glaze = try makeRepo("glaze", files: ["CLAUDE.md": rules])
    try serve(glaze)
    sent = WorkflowCommit.send("CLAUDE.md", repo: glaze)
    check(sent.didPush, "a notice added to the repo's own file is committed and pushed: \(sent.text)")
    expectEqual(try git(bare("glaze"), "show", "main:CLAUDE.md"), rules + "\n" + notice, "with the repo's own text as it was")
    if let record = WorkflowServing.load(from: out).repos[glaze] { _ = WorkflowServing.stop(record, repo: glaze) }
    sent = WorkflowCommit.send("CLAUDE.md", repo: glaze, wanting: false)
    check(sent.didPush, "and so is taking it out")
    expectEqual(try git(glaze, "diff", "HEAD~2", "HEAD"), "", "which leaves the file just as it was before serving")

    // The agent file has changes of the person's own.
    let slip = try makeRepo("slip", files: [agents: rules])
    try write(rules + "\nA line of mine.\n", slip + "/" + agents)
    try serve(slip)
    var step = WorkflowCommit.step(WorkflowCommit.look(agents, repo: slip))
    check(!step.doesSomething && step.isWarning && step.text == "Not committed: AGENTS.md has other changes of yours in it", "an agent file with other changes is left for the person")
    try git(slip, "add", agents)
    try write(rules + "\n" + notice + "\n", slip + "/" + agents)
    check(WorkflowCommit.look(agents, repo: slip).hasOtherChanges, "staged ones count too")
    let before = try git(slip, "rev-parse", "HEAD")
    check(!WorkflowCommit.send(agents, repo: slip).didCommit, "so nothing is committed")
    expectEqual(try git(slip, "rev-parse", "HEAD"), before, "and its last commit is the same")

    // Hidden from git, as 0.9.0 did everywhere and shared repos still get.
    let cone = try makeRepo("cone")
    let hidden = try serve(cone, isShared: true)
    check(hidden.excluded.contains(agents), "a shared repo's new file is listed in .git/info/exclude")
    expectEqual(try git(cone, "status", "--porcelain"), "", "so git shows no change")
    check(WorkflowCommit.look(agents, repo: cone).state == .notCommitted, "but Graphitree still knows it isn't committed")
    sent = WorkflowCommit.send(agents, repo: cone)
    check(sent.didPush, "a hidden file is committed and pushed when asked for: \(sent.text)")
    try WorkflowServing.showNotice(repo: cone, outDirectory: out)
    let coneExclude = read(try WorkflowServing.excludeURL(repo: cone).path) ?? ""
    check(WorkflowServing.load(from: out).repos[cone]?.excluded.contains(agents) == false && !coneExclude.contains(agents), "and then it's off the exclude list")

    // No remote.
    let ember = try makeRepo("ember", remote: false)
    expectEqual(WorkflowCommit.step(WorkflowCommit.look(agents, repo: ember)).text, "Commits AGENTS.md. It has no remote, so there's nothing to push to", "a repo with no remote says so")
    try serve(ember)
    sent = WorkflowCommit.send(agents, repo: ember)
    check(sent.didCommit && !sent.didPush && sent.state == .ready && WorkflowCommit.look(agents, repo: ember).state == .ready, "with no remote, committed is enough")

    // A remote main doesn't follow.
    let ash = try makeRepo("ash", remote: false)
    try git(ash, "remote", "add", "origin", "git@github.com:potter/ash.git")
    try serve(ash)
    sent = WorkflowCommit.send(agents, repo: ash)
    check(sent.didCommit && !sent.didPush && sent.state == .notPushed, "a main that follows nothing is committed, and not pushed")
    expectEqual(sent.text, "Committed, not pushed: main isn't connected to a branch on GitHub", "and says why")

    // Commits of the person's own waiting.
    let wheel = try makeRepo("wheel")
    try write("mine\n", wheel + "/mine.txt")
    try git(wheel, "add", "-A")
    try git(wheel, "commit", "-q", "-m", "not ready to share")
    try serve(wheel)
    step = WorkflowCommit.step(WorkflowCommit.look(agents, repo: wheel))
    expectEqual(step.text, "Commits AGENTS.md, no push: a commit of yours is waiting on main and would go with it", "a waiting commit stops the push")
    sent = WorkflowCommit.send(agents, repo: wheel)
    expectEqual(sent.text, "Committed, not pushed: a commit of yours is waiting on main. Push when you're ready, and it goes along", "and the outcome says what's left")
    check(!pushed("wheel").contains("mine"), "the person's commit stays on this Mac")
    step = WorkflowCommit.step(WorkflowCommit.look(agents, repo: wheel))
    check(!step.doesSomething && step.text.hasPrefix("Committed, no push: 2 commits"), "after that there's nothing more for Graphitree to do: \(step.text)")

    // The remote moved on since the last fetch.
    let lathe = try makeRepo("lathe")
    let other = base.appendingPathComponent("other").path
    try git(base.path, "clone", "-q", bare("lathe"), other)
    try write("newer\n", other + "/newer.txt")
    try git(other, "add", "-A")
    try git(other, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "newer")
    try git(other, "push", "-q")
    try serve(lathe)
    check(WorkflowCommit.step(WorkflowCommit.look(agents, repo: lathe)).pushes, "until it fetches, it can't know the remote moved on")
    sent = WorkflowCommit.send(agents, repo: lathe)
    expectEqual(sent.text, "Not committed: its remote has newer commits. Pull first", "so it fetches first, and stops")
    check(!sent.didCommit && sent.state == .notCommitted, "with nothing committed")
    try git(lathe, "pull", "-q", "--ff-only")
    check(WorkflowCommit.send(agents, repo: lathe).didPush, "and goes through after a pull")

    // Another branch, a half-done merge, no commits, no branch, a link.
    let bisque = try makeRepo("bisque")
    try serve(bisque)
    try git(bisque, "switch", "-q", "-c", "new-labels")
    expectEqual(WorkflowCommit.step(WorkflowCommit.look(agents, repo: bisque)).text, "Not committed: it's on new-labels, not main", "another branch is left alone")
    check(!WorkflowCommit.send(agents, repo: bisque).didCommit, "with nothing committed there")
    try git(bisque, "switch", "-q", "--detach")
    expectEqual(WorkflowCommit.step(WorkflowCommit.look(agents, repo: bisque)).text, "Not committed: no branch is checked out", "and so is no branch at all")
    try git(bisque, "switch", "-q", "main")
    try write("0", bisque + "/.git/MERGE_HEAD")
    expectEqual(WorkflowCommit.step(WorkflowCommit.look(agents, repo: bisque)).text, "Not committed: a merge or rebase is under way", "and a half-done merge")
    try manager.removeItem(atPath: bisque + "/.git/MERGE_HEAD")

    let empty = base.appendingPathComponent("personal/empty").path
    try manager.createDirectory(atPath: empty, withIntermediateDirectories: true)
    try git(empty, "init", "-q", "-b", "main")
    expectEqual(WorkflowCommit.step(WorkflowCommit.look(agents, repo: empty)).text, "Not committed: it has no commits yet", "a repo with no commits is left for its first one")

    let linked = try makeRepo("linked", files: ["CLAUDE.md": rules])
    try manager.createSymbolicLink(atPath: linked + "/" + agents, withDestinationPath: "CLAUDE.md")
    try git(linked, "add", "-A")
    try git(linked, "commit", "-q", "-m", "link")
    try git(linked, "push", "-q")
    let linkRecord = try serve(linked)
    check((try? manager.destinationOfSymbolicLink(atPath: linked + "/" + agents)) == "CLAUDE.md", "serving writes to the file a link points at, and leaves the link")
    expectEqual(linkRecord.notice, "CLAUDE.md", "and the record names the file itself")
    sent = WorkflowCommit.send("CLAUDE.md", repo: linked)
    check(sent.didPush && read(linked + "/CLAUDE.md") == rules + "\n" + notice + "\n", "which is what's committed: \(sent.text)")
    expectEqual(WorkflowCommit.step(WorkflowCommit.look(agents, repo: linked)).text, "Not committed: AGENTS.md is a link to another file", "the link itself is never committed")
    _ = WorkflowServing.stop(linkRecord, repo: linked)
    check(read(linked + "/CLAUDE.md") == rules && WorkflowServing.exists(linked + "/" + agents), "stopping takes the notice out of it, and the link stays")

    let away = try makeRepo("away")
    try write("# Everywhere\n", base.appendingPathComponent("shared-rules.md").path)
    try manager.createSymbolicLink(atPath: away + "/" + agents, withDestinationPath: "../../shared-rules.md")
    let awayPlan = WorkflowServing.plan(workflow: .standard, playbook: Playbook(), repo: away, project: "personal/away", purpose: .personal, own: [], covers: [:], store: store)
    let awayServed = try WorkflowServing.apply(awayPlan, repo: away, covers: [:], previous: nil)
    check(awayServed.problems.first?.contains("outside this repo") == true && awayServed.record.notice == nil, "a link to a file outside the repo gets no notice, and says so")
    check(read(base.appendingPathComponent("shared-rules.md").path) == "# Everywhere\n" && WorkflowServing.exists(away + "/" + agents), "and neither that file nor the link changes")

    // The remote refuses, then doesn't.
    let raku = try makeRepo("raku")
    try hook(bare("raku"), "pre-receive", "echo 'main is protected' >&2\nexit 1")
    try serve(raku)
    sent = WorkflowCommit.send(agents, repo: raku)
    check(sent.didCommit && !sent.didPush && sent.state == .notPushed && sent.text.contains("didn't take it") && sent.text.contains("main is protected"), "a refused push keeps the commit and says why: \(sent.text)")
    look = WorkflowCommit.look(agents, repo: raku)
    check(look.state == .notPushed && look.aheadIsOnlyNotice, "the commit waiting is known as Graphitree's")
    expectEqual(WorkflowCommit.step(look).text, "Pushes the commit with the notice", "so trying again only pushes")
    try manager.removeItem(atPath: bare("raku") + "/hooks/pre-receive")
    sent = WorkflowCommit.send(agents, repo: raku)
    check(!sent.didCommit && sent.didPush && sent.text == "Pushed", "and it goes through once it may")

    // Served and stopped while the remote refused: both commits go, as they're only the notice.
    try hook(bare("raku"), "pre-receive", "exit 1")
    if let record = WorkflowServing.load(from: out).repos[raku] { _ = WorkflowServing.stop(record, repo: raku) }
    check(WorkflowCommit.send(agents, repo: raku, wanting: false).state == .notPushed, "a refused removal waits too")
    try serve(raku)
    try manager.removeItem(atPath: bare("raku") + "/hooks/pre-receive")
    sent = WorkflowCommit.send(agents, repo: raku)
    check(sent.didCommit && sent.didPush && WorkflowCommit.look(agents, repo: raku).ahead == 0, "commits that only add or take out the notice go together: \(sent.text)")

    // The remote can't be reached.
    let dune = try makeRepo("dune")
    try serve(dune)
    try manager.moveItem(atPath: bare("dune"), toPath: bare("dune") + ".away")
    sent = WorkflowCommit.send(agents, repo: dune)
    check(!sent.didCommit && sent.state == .notCommitted && sent.text.hasPrefix("Not committed: couldn't reach its remote."), "a remote that can't be reached stops it before the commit: \(sent.text)")

    // The repo's own hooks: one says no, one adds a file.
    let flux = try makeRepo("flux")
    try serve(flux)
    try hook(flux + "/.git", "pre-commit", "echo 'lint failed' >&2\nexit 1")
    sent = WorkflowCommit.send(agents, repo: flux)
    check(!sent.didCommit && sent.text == "Not committed: lint failed", "a commit hook's no is passed on: \(sent.text)")
    expectEqual(try git(flux, "status", "--porcelain"), "?? AGENTS.md", "and the file isn't left staged")
    try hook(flux + "/.git", "pre-commit", "exit 0")
    try hook(flux + "/.git", "post-commit", "[ -f extra.txt ] && exit 0\necho x > extra.txt\ngit add extra.txt\ngit commit -q -m extra")
    sent = WorkflowCommit.send(agents, repo: flux)
    check(sent.didCommit && !sent.didPush && sent.text.contains("something else was committed"), "when a hook commits more, it isn't pushed: \(sent.text)")
    check(!pushed("flux").contains("extra"), "so the remote never sees it")

    // Many at once.
    let many = WorkflowCommit.look([(kiln, agents), (ember, agents), (bisque, agents), (dune, agents)])
    check(many.count == 4 && many[ember]?.state == .ready && many[bisque]?.state == .notCommitted, "several repos are looked at together")

    // What a push may start.
    let runs: [(String, Bool, String)] = [
        ("on: push\njobs: {}\n", true, "on: push"), ("on: [pull_request, push]\n", true, "a list in brackets"), ("\"on\":\n  push:\n    branches: [main]\n", true, "main by name"),
        ("on:\n  push:\n    branches:\n    - 'release/*'\n    - main\n", true, "a list of branches"), ("on:\n- push\n- pull_request\n", true, "a list of events"),
        ("on:\n  push:\n    branches: [trunk]\n  pull_request:\n", false, "another branch"), ("on:\n  push:\n    tags: ['v*']\n", false, "tags only"),
        ("on:\n  workflow_dispatch:\n    inputs:\n      push:\n        type: boolean\n", false, "an input called push"), ("on: pull_request # not push\n", false, "a comment"),
        ("name: push\non:\n  schedule:\n    - cron: '0 0 * * *'\n", false, "a name"),
        ("on: [\n  pull_request,\n  push,\n]\njobs: {}\n", true, "a list in brackets over several lines"), ("on: [pull_request, # both\n     push]\n", true, "a list that goes on to the next line"),
        ("on: {\n  pull_request: {},\n  push: {}\n}\n", true, "braces over several lines"), ("on: [\n  pull_request\n]\njobs:\n  push:\n    steps: []\n", false, "a job called push after the list"),
        ("on:\n  [pull_request,\n   push]\n", true, "a list that starts on the next line"), ("on:\n  push:\n    branches:\n      [trunk]\n", false, "another branch, in a list of its own"),
        ("on: [\n  pull_request,\n", true, "a list that never closes, so it can't tell"),
    ]
    for (yaml, expected, name) in runs { expectEqual(WorkflowCommit.runsOnPush(yaml, branch: "main"), expected, "GitHub Actions on a push to main: \(name)") }
    let studio = try makeRepo("studio", files: [".github/workflows/ci.yml": "on: push\n", "vercel.json": "{}\n"])
    step = WorkflowCommit.step(WorkflowCommit.look(agents, repo: studio))
    check(step.pushes && step.isWarning && step.text.hasSuffix("The push may start its GitHub Actions and deploy it to Vercel"), "a push that starts something says so first: \(step.text)")

    expectEqual(["git@github.com:a/b.git", "git@github-mine:a/b.git", "https://gitlab.com/a/b", bare("kiln")].map(WorkflowCommit.place), ["GitHub", "GitHub", "GitLab", "its remote"], "where it pushes, in words")
    expectEqual(["git@gitlab.com:studio/github-tools.git", "https://github-bot:s3cret@bitbucket.org/a/b.git", "ssh://git@github.com:22/gitlab/b.git", "../github-copy.git", "file:///Volumes/github/b.git"].map(WorkflowCommit.place),
                ["GitLab", "Bitbucket", "GitHub", "its remote", "its remote"], "the host names the place, not a folder, a repo or a sign-in")
    expectEqual(WorkflowCommit.reason(ProcessOutput(status: 1, output: "", errors: "remote: error: GH006\nhint: no\nfatal: no access to https://me:s3cret@host/x\n", timedOut: false)),
                "GH006 no access to https://host/x", "git's reason is passed on without its hints, or a password in an address")
}
