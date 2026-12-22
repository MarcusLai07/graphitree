import Foundation

// Checks for getting codegraph: the download, its checksum and where it's kept. The archives are
// made up on the spot and the download is swapped for a copy, so nothing touches the network.
// Called from main.swift.

func setupChecks() throws {
    let files = FileManager.default
    let base = try checkFolder("codegraph-setup")
    defer { try? files.removeItem(at: base) }

    // MARK: Made-up archives

    /// What the made-up server holds.
    let shelf = base.appendingPathComponent("shelf", isDirectory: true)
    try files.createDirectory(at: shelf, withIntermediateDirectories: true)
    func run(_ program: String, _ arguments: String...) throws -> String {
        let result = try ProcessRunner.run(program, arguments)
        guard result.status == 0 else { throw PlaybookError(message: "\(program) failed: \(result.errors)") }
        return result.output
    }
    func onShelf(_ build: CodegraphSetup.Build) -> URL { shelf.appendingPathComponent(build.archive) }
    /// The archive as it is now, with a checksum worked out apart from the code being checked.
    func build(_ archive: String) throws -> CodegraphSetup.Build {
        let file = shelf.appendingPathComponent(archive)
        let sum = try run("/usr/bin/shasum", "-a", "256", file.path).prefix(64)
        return CodegraphSetup.Build(archive: archive, sha256: String(sum), bytes: try Data(contentsOf: file).count)
    }
    /// Packs a build the way codegraph's are: one folder named after the archive. The program goes
    /// in first, and what follows doesn't compress, so the archive takes several reads.
    func pack(_ name: String, program: String = "codegraph") throws -> CodegraphSetup.Build {
        let folder = shelf.appendingPathComponent(name, isDirectory: true)
        for part in ["bin", "lib"] { try files.createDirectory(at: folder.appendingPathComponent(part), withIntermediateDirectories: true) }
        let script = folder.appendingPathComponent("bin/\(program)")
        try "#!/bin/sh\necho \"\(name) was told to $1\"\n".write(to: script, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        var filler = Data(count: 3_000_000)
        filler.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
        try filler.write(to: folder.appendingPathComponent("lib/\(name).js"))
        _ = try run("/usr/bin/tar", "-czf", shelf.appendingPathComponent("\(name).tar.gz").path, "-C", shelf.path, "\(name)/bin", "\(name)/lib")
        return try build("\(name).tar.gz")
    }
    let good = try pack("codegraph-kite")
    let newer = try pack("codegraph-kite-again")
    let noProgram = try pack("codegraph-empty", program: "something-else")
    // One byte changed at the very end, so only reading the whole file finds it.
    let changed = try pack("codegraph-changed")
    var bytes = try Data(contentsOf: onShelf(changed))
    bytes[bytes.count - 1] ^= 1
    try bytes.write(to: onShelf(changed))
    // What a network's sign-in page would leave. Unpacking it first would give another error.
    let page = CodegraphSetup.Build(archive: "codegraph-page.tar.gz", sha256: good.sha256, bytes: good.bytes)
    try "<html>Sign in</html>".write(to: onShelf(page), atomically: true, encoding: .utf8)
    // The right checksum on an archive that stops halfway, after the program itself: unpacking
    // fails with the program already out, as it does on a full disk.
    let whole = onShelf(try pack("codegraph-cut"))
    try Data(contentsOf: whole).prefix(1_500_000).write(to: whole)
    let cut = try build("codegraph-cut.tar.gz")

    // MARK: Installing one

    var asked: [String] = []
    var steps: [CodegraphSetup.Step] = []
    var foundAtEachStep: [Bool] = []
    func copy(_ url: URL, to destination: URL) throws {
        asked.append(url.absoluteString)
        try files.copyItem(at: shelf.appendingPathComponent(url.lastPathComponent), to: destination)
    }
    func cutOff(_ url: URL, to destination: URL) throws {
        try Data("half".utf8).write(to: destination)
        throw PlaybookError(message: "No connection.")
    }
    /// What went wrong, or nil when it was installed.
    func install(_ build: CodegraphSetup.Build, in support: URL, download: (URL, URL) throws -> Void) -> String? {
        steps = []
        foundAtEachStep = []
        do {
            try CodegraphSetup.install(build, support: support, download: download) { step in
                steps.append(step)
                foundAtEachStep.append(CodegraphSetup.installed(support: support) != nil)
            }
            return nil
        } catch { return error.localizedDescription }
    }
    func list(_ folder: URL) -> [String] { ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    func kept(_ support: URL) -> [String] { list(support.appendingPathComponent("Graphitree/codegraph")) }
    /// What the installed program says when it's run, or nil when there's none.
    func says(_ support: URL) -> String? {
        try? CodegraphSetup.installed(support: support)?.run(["sync"], base, 10).output
    }
    let refused = "The download isn't the codegraph Graphitree expects, so it was thrown away. Try again, or check your network."

    // The real folder has a space in its name too.
    let support = base.appendingPathComponent("Application Support", isDirectory: true)
    let graphitree = support.appendingPathComponent("Graphitree", isDirectory: true)
    check(CodegraphSetup.installed(support: support) == nil, "nothing is installed to start with")
    expectEqual(CodegraphSetup.programPath(support: support), "\(support.path)/Graphitree/codegraph/1.6.7/bin/codegraph", "codegraph goes in Graphitree's own folder, by version")

    let older = graphitree.appendingPathComponent("codegraph/1.5.0/bin", isDirectory: true)
    try files.createDirectory(at: older, withIntermediateDirectories: true)
    try files.copyItem(at: shelf.appendingPathComponent("codegraph-kite/bin/codegraph"), to: older.appendingPathComponent("codegraph"))
    check(CodegraphSetup.installed(support: support) == nil, "an older version isn't used, because its index may have another layout")

    expectEqual(install(changed, in: support, download: copy), refused, "a changed file is refused")
    expectEqual(steps, [.downloading, .checking], "and it's never unpacked")
    check(CodegraphSetup.installed(support: support) == nil, "nor installed")
    expectEqual(kept(support), ["1.5.0"], "and nothing of it is left behind")
    expectEqual(install(page, in: support, download: copy), refused, "something that isn't an archive is refused before anything tries to open it")

    asked = []
    expectEqual(install(good, in: support, download: copy), nil, "a good download is installed")
    check(files.isExecutableFile(atPath: CodegraphSetup.programPath(support: support)), "and its program can be run")
    expectEqual(says(support), "codegraph-kite was told to sync\n", "what's found afterwards is that program")
    expectEqual(steps, [.downloading, .checking, .unpacking], "each step is reported")
    expectEqual(foundAtEachStep, [false, false, false], "and it isn't found before it's all there")
    expectEqual(list(graphitree.appendingPathComponent("codegraph/1.6.7")), ["bin", "lib"], "what's in the archive's folder is kept, without the folder itself")
    expectEqual(asked, ["https://github.com/colbymchenry/codegraph/releases/download/v1.6.7/codegraph-kite.tar.gz"], "it comes from codegraph's own release of that version")
    expectEqual(kept(support), ["1.6.7"], "an older version goes once the new one is in, and so does the download")

    // MARK: Installing over a copy that works

    expectEqual(install(good, in: support, download: cutOff), "No connection.", "a failed download says why")
    expectEqual(says(support), "codegraph-kite was told to sync\n", "and leaves a working copy alone")
    expectEqual(install(changed, in: support, download: copy), refused, "a changed file is refused then too")
    expectEqual(says(support), "codegraph-kite was told to sync\n", "and leaves a working copy alone (changed file)")
    check(install(cut, in: support, download: copy)?.hasPrefix("codegraph couldn't be unpacked. ") == true, "unpacking that fails halfway says so")
    expectEqual(says(support), "codegraph-kite was told to sync\n", "and leaves a working copy alone (halfway)")
    expectEqual(install(noProgram, in: support, download: copy), "The download has no codegraph program in it, so it wasn't installed.", "an archive without the program is refused")
    expectEqual(says(support), "codegraph-kite was told to sync\n", "and leaves a working copy alone (no program)")
    expectEqual(kept(support), ["1.6.7"], "none of them leaves anything behind")

    // What an install leaves when Graphitree is quit in the middle of it.
    try files.createDirectory(at: graphitree.appendingPathComponent("codegraph/.installing-before/codegraph-kite"), withIntermediateDirectories: true)
    expectEqual(install(newer, in: support, download: copy), nil, "installing again works")
    expectEqual(kept(support), ["1.6.7"], "and clears what an install that was cut off left")
    expectEqual(foundAtEachStep, [true, true, true], "with the old copy there to use until the new one is ready")
    expectEqual(says(support), "codegraph-kite-again was told to sync\n", "and then the new one is used")
    expectEqual(list(graphitree.appendingPathComponent("codegraph/1.6.7/lib")), ["codegraph-kite-again.js"], "with nothing of the old one mixed in")

    try? files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: CodegraphSetup.programPath(support: support))
    check(CodegraphSetup.installed(support: support) == nil, "a copy that can't be run doesn't count as installed")
    expectEqual(install(good, in: support, download: copy), nil, "and installing again")
    expectEqual(says(support), "codegraph-kite was told to sync\n", "puts it right")

    let fresh = base.appendingPathComponent("fresh", isDirectory: true)
    check(install(cut, in: fresh, download: copy) != nil && CodegraphSetup.installed(support: fresh) == nil, "a first install that fails halfway isn't found as a copy")
    check(install(good, in: fresh, download: cutOff) != nil && kept(fresh).isEmpty, "and a first download that's cut off leaves nothing behind")

    // MARK: Removing it

    try Data("an index".utf8).write(to: graphitree.appendingPathComponent("index.sqlite"))
    try CodegraphSetup.remove(support: support)
    check(CodegraphSetup.installed(support: support) == nil, "codegraph can be removed")
    expectEqual(list(graphitree), ["index.sqlite"], "and nothing else in Graphitree's folder goes with it")
    check((try? CodegraphSetup.remove(support: support)) != nil, "removing it when it isn't there is fine")

    // MARK: The real builds

    expectEqual(CodegraphSetup.version, "1.6.7", "the pinned version")
    expectEqual(CodegraphSetup.appleSilicon, CodegraphSetup.Build(archive: "codegraph-darwin-arm64.tar.gz", sha256: "76ed0835ec605ee7c3542325c33af358e53f75db9280eae1eea6636f62f7542e", bytes: 59_998_893), "the pinned build for Apple silicon")
    expectEqual(CodegraphSetup.intel, CodegraphSetup.Build(archive: "codegraph-darwin-x64.tar.gz", sha256: "7948dfea4a74d63bfb68c700091de89dbd372e76c47ba9ce56fecb021afa430e", bytes: 61_239_860), "the pinned build for Intel")
    let machine = try run("/usr/bin/uname", "-m").trimmingCharacters(in: .whitespacesAndNewlines)
    expectEqual(CodegraphSetup.thisMac.archive, machine == "arm64" ? "codegraph-darwin-arm64.tar.gz" : "codegraph-darwin-x64.tar.gz", "this Mac gets the build for its processor")

    // The real download, given an address it must refuse, so nothing is fetched.
    let target = base.appendingPathComponent("fetched")
    do {
        try CodegraphSetup.fetch(onShelf(good), to: target)
        check(false, "only a secure address is downloaded from")
    } catch {
        expectEqual(error.localizedDescription, "Couldn't download codegraph. Check the internet connection and try again.", "only a secure address is downloaded from")
    }
    check(!files.fileExists(atPath: target.path), "and nothing is saved from any other")
}

/// Starting a program leaves no file open. The background job may have 256 at once, and asks git a few
/// things about each project in one go.
func programsChecks() throws {
    func open() -> Int { (0 ..< 4096).filter { fcntl($0, F_GETFD) != -1 }.count }
    let before = open()
    for _ in 0 ..< 40 { _ = try ProcessRunner.run("/usr/bin/true", []) }
    check(open() - before < 10, "a program that has run leaves no files open: \(open() - before) more")

    // Foundation's own wait takes about ten times as long on the main thread, where these run.
    check(Thread.isMainThread, "this is the main thread")
    let started = Date()
    for _ in 0 ..< 40 { _ = try ProcessRunner.run("/usr/bin/true", []) }
    let each = Date().timeIntervalSince(started) / 40 * 1000
    check(each < 25, "a program that has ended isn't waited for on the main thread: \(Int(each)) ms each")
    let refused = try ProcessRunner.run("/bin/sh", ["-c", "echo said; echo wrong >&2; exit 3"])
    check(refused.status == 3 && refused.output == "said\n" && refused.errors == "wrong\n" && !refused.timedOut, "how a program ended, and what it said, are kept")
    let slow = try ProcessRunner.run("/bin/sleep", ["20"], timeout: 0.2)
    check(slow.timedOut, "a program that takes too long is stopped")
}
