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
