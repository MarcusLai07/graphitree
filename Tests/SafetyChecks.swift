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

// MARK: - Files that can't be read

func unreadableFileChecks() throws {
    let box = try Sandbox("unreadable")
    defer { box.remove() }
    let out = try DataFolder.create(in: box.url), data = out.lastPathComponent + "/"
    // One word that doesn't fit, in a file that's otherwise whole.
    let broken = Data(#"{"version": 1, "folders": "none", "repos": "none", "graphs": "none", "skipped": 4}"#.utf8)

    func staysAsItWas(_ name: String, _ what: String, _ save: () throws -> Void) throws {
        try box.write(broken, data + name)
        check(failure(save)?.contains("\(name) can't be read") == true, "\(what) that can't be read stops the save, and is named")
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

    // Nothing is half done: it's found before a folder moves, is made, or gets links.
    let root = box.url.path
    try box.folder("work/shop")
    try box.folder("personal")
    let request = MoveRequest(item: "work/shop", newParent: "personal")
    for name in [FolderFile.fileName, GraphPlans.fileName, FolderMoves.fileName] {
        try box.write(broken, data + name)
        check(failure { try FolderMoves.perform(request, root: root, outDirectory: out, arrangement: nil) }?.contains(name) == true, "\(name) that can't be read stops a move")
        check(FileManager.default.fileExists(atPath: box.at("work/shop")), "before the folder has gone anywhere")
        expectEqual(box.data(data + name), broken, "and \(name) stays as it was")
        if name != FolderMoves.fileName {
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

    // The usual place needs no opening, even when another folder is the open one.
    let usual = try DataFolder.create(in: box.url.appendingPathComponent("home/Documents/GitHub"))
    expectEqual(find("home/Documents/GitHub/tool/src", saved: own).folder, "home/Documents/GitHub/" + usual.lastPathComponent, "the folder in Documents/GitHub is the owner's")
    // Opened through a link, and asked from the real path.
    try box.link("shortcut", to: "Code")
    expectEqual(find("Code/work/shop/src", opened: ["shortcut"], saved: "home/Documents/GitHub").folder, own, "a folder opened through a link is the same folder")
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

    let kept = "DB_PASSWORD=hunter2 npm start"
    expectEqual(SessionDigest.redacted(kept), "DB_PASSWORD=[redacted] npm start", "what's around it stays")
    expectEqual(SessionDigest.redacted("postgres://ann:hunter2@db.example.com/shop"), "postgres://ann:[redacted]@db.example.com/shop", "and so does the address")
    for ordinary in [
        "Look at http://localhost:3000/login and https://example.com/a:b", "Use git@github.com:ann/shop.git, not https",
        "The password field needs a label, and the token count is off", "basic layout first, then the bearer of bad news",
        "Rename secretary to assistant in work/shop/src/roles.ts", "Mail ann@example.com about ssh://git@example.com/shop",
    ] { expectEqual(SessionDigest.redacted(ordinary), ordinary, "ordinary words stay") }

    var scan = SessionScan()
    scan.messages = [SessionMessage(date: .now, cwd: "/r/shop", text: "Install it with the token in the address")]
    scan.installs = [InstalledPackage(name: "git+https://ann:hunter2@example.com/kit.git", cwd: "/r/shop", date: .now)]
    check(!SessionDigest.make(scan, root: "/r", scheme: ProjectScheme(singleRepoName: nil)).contains("hunter2"), "the list of installed packages is cleaned too")

    // Long pasted text takes no longer than it should.
    let long = String(repeating: "a-b.c_", count: 20_000), started = Date.now
    _ = SessionDigest.redacted(long)
    check(Date.now.timeIntervalSince(started) < 5, "a very long message is cleaned in \(Date.now.timeIntervalSince(started).formatted(.number.precision(.fractionLength(1)))) s")
}

// MARK: - Backups and the person's own git settings

func backupSettingsChecks() throws {
    let box = try Sandbox("git-settings")
    defer { box.remove() }
    // Signs everything with a program that fails, runs hooks that refuse, and ignores what a backup writes.
    for hook in ["pre-commit", "commit-msg", "pre-push"] {
        try box.write("#!/bin/sh\necho \"\(hook) says no\" >&2\nexit 1\n", "hooks/\(hook)")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.at("hooks/\(hook)"))
    }
    try box.write("*.md\n", "ignored")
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
    """, "gitconfig")
    let before = getenv("GIT_CONFIG_GLOBAL").map { String(cString: $0) }
    setenv("GIT_CONFIG_GLOBAL", box.at("gitconfig"), 1)
    defer { if let before { setenv("GIT_CONFIG_GLOBAL", before, 1) } else { unsetenv("GIT_CONFIG_GLOBAL") } }

    _ = try ProcessRunner.run("/usr/bin/git", ["init", "-q", "--bare", "-b", "main", box.at("remote.git")], timeout: 30)
    let mirror = try GitMirror(directory: box.url.appendingPathComponent("copy"), remote: box.at("remote.git"), login: nil)
    let backUp = {
        try mirror.prepare()
        try mirror.replaceContents(with: ["README.md": Data("Made up.\n".utf8), "folders.json": Data("{}".utf8)])
        _ = try mirror.commit(message: "Back up", identity: GitIdentity(name: "Ann", email: "ann@example.com"))
        try mirror.push()
    }
    expectEqual(failure(backUp), nil, "a backup goes through whatever the person's git signs with, or their hooks say")
    let held = try ProcessRunner.run("/usr/bin/git", ["--git-dir", box.at("remote.git"), "ls-tree", "--name-only", "main"], timeout: 30).output
    expectEqual(held, "README.md\nfolders.json\n", "and holds every file, also ones their git ignores everywhere")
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
        (".claude", ".agents", ".agents/skills", true),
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
