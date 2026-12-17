import Foundation
import GRDB

// Checks for what everything to do with codegraph shares: how an item is named, how codegraph is
// run, and which index a folder has. No codegraph is needed. Called from main.swift.

/// The path git and the shell give for a folder. Foundation shortens `/private/var`, where
/// temporary folders are, to `/var`, and they don't.
func truePath(_ folder: URL) -> String {
    guard let path = realpath(folder.path, nil) else { return folder.path }
    defer { free(path) }
    return String(cString: path)
}

/// A temporary folder, by its true path.
func checkFolder(_ name: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return URL(fileURLWithPath: truePath(folder), isDirectory: true)
}

/// Waits for something another process does, for up to ten seconds.
func eventually(_ condition: () -> Bool) -> Bool {
    let deadline = Date.now.addingTimeInterval(10)
    while !condition() {
        guard Date.now < deadline else { return false }
        Thread.sleep(forTimeInterval: 0.02)
    }
    return true
}

func codegraphShapeChecks() throws {
    let base = try checkFolder("shapes")
    defer { try? FileManager.default.removeItem(at: base) }

    // MARK: An item's id

    expectEqual(ProjectItems.id(project: "work/shop", file: "src/cart/cart.ts", kind: "function", name: "Cart::add"),
                "work/shop|src/cart/cart.ts|function|Cart::add", "an item's id has no line number in it")
    expectEqual(ProjectItems.id(project: "work/shop", file: "src/cart/cart.ts", kind: "function", name: "Cart::add", copy: 2, of: 3),
                "work/shop|src/cart/cart.ts|function|Cart::add|2/3", "one of several with the same name says which, and of how many, so that it never comes to mean another when one of them goes")

    // MARK: Running codegraph

    expectEqual(CodegraphProgram.environment["CODEGRAPH_DIR"], ".graphitree", "the index goes in .graphitree")
    expectEqual(CodegraphProgram.environment["DO_NOT_TRACK"], "1", "codegraph is told not to track")
    expectEqual(CodegraphProgram.environment["CODEGRAPH_NO_DAEMON"], "1", "and never to leave a process running")

    // A made-up program that says what it was given, and for `wait` holds on until it's let go.
    let script = base.appendingPathComponent("codegraph")
    try """
    #!/bin/sh
    case "$2" in
      wait)
        echo $$ > "$PWD/pid"
        while [ ! -f "$PWD/let-go" ]; do /bin/sleep 0.02; done
        echo finished > "$PWD/finished" ;;
      *)
        echo "$@ in $PWD, $CODEGRAPH_DIR, $DO_NOT_TRACK, options [$NODE_OPTIONS]"
        echo "a warning" >&2
        exit 3 ;;
    esac
    """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let program = CodegraphProgram.at(script.path)
    let project = base.appendingPathComponent("shop", isDirectory: true)
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

    setenv("NODE_OPTIONS", "--inspect", 1)
    let said = try program.run(["explore", "--", "where is the cart"], project, 10)
    unsetenv("NODE_OPTIONS")
    expectEqual(said.output, "explore -- where is the cart in \(project.path), .graphitree, 1, options []\n", "codegraph runs in the project, with Graphitree's settings and none of the shell's")
    expectEqual(said.errors, "a warning\n", "what it says goes to errors")
    expectEqual(said.status, 3, "and its exit code comes back")
    check(!said.timedOut && !said.isStillRunning, "a run that ended isn't still running")

    func isRunning(_ folder: URL) -> Bool {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("pid"), encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return kill(pid, 0) == 0
    }
    let slow = try program.run(["sync", "wait"], project, 0.5)
    check(slow.timedOut && !slow.isStillRunning, "a refresh that takes too long is stopped")
    check(eventually { !isRunning(project) }, "and nothing of it keeps running")

    let first = base.appendingPathComponent("first", isDirectory: true)
    try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
    let long = try program.run(["init", "wait"], first, 0.5)
    check(long.timedOut && long.isStillRunning, "a first index that takes too long is left to finish")
    FileManager.default.createFile(atPath: first.appendingPathComponent("let-go").path, contents: nil)
    check(eventually { FileManager.default.fileExists(atPath: first.appendingPathComponent("finished").path) }, "and it does finish")

    // MARK: Which index a folder has

    func problem(_ folder: URL) -> ProjectDatabase.Problem? {
        do {
            _ = try ProjectDatabase(folder: folder)
            return nil
        } catch { return error as? ProjectDatabase.Problem }
    }
    func folder(_ name: String) throws -> URL {
        let url = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    let code = MadeUpCode(files: ["src/cart/cart.ts", "main.ts"], items: [("class", "Cart", "src/cart/cart.ts", 3), ("method", "Cart::add", "src/cart/cart.ts", 12)], links: [])

    let shop = try folder("indexed")
    try writeMadeUpDatabase(code, in: shop)
    expectEqual(problem(shop), nil, "a finished index of the pinned layout opens")
    expectEqual(try ProjectDatabase(folder: shop).files(), ["main.ts", "src/cart/cart.ts"], "and lists the files it read")

    // Another process may refresh a project while this one reads it.
    let busy = try folder("busy")
    try writeMadeUpDatabase(code, in: busy)
    let reader = try ProjectDatabase(folder: busy)
    let writer = try DatabaseQueue(path: ProjectDatabase.url(in: busy).path)
    try writer.write { db in try db.execute(sql: "DELETE FROM files WHERE path = 'main.ts'") }
    expectEqual(try reader.files(), ["src/cart/cart.ts"], "an index someone else is refreshing is read as it is now")
    check((try? reader.read { db in try db.execute(sql: "DELETE FROM files") }) == nil, "and Graphitree can't write to it")
    try writer.close()

    let worktree = try folder("indexed/.claude/worktrees/fix")
    expectEqual(problem(worktree), .missing, "a folder without its own index has none, whatever its parent has")
    let newer = try folder("newer")
    try writeMadeUpDatabase(code, in: newer, layout: 18)
    expectEqual(problem(newer), .otherLayout(18), "an unknown layout is refused")
    let halfway = try folder("halfway")
    try writeMadeUpDatabase(code, in: halfway, state: "indexing")
    expectEqual(problem(halfway), .unfinished, "an index that was stopped halfway is called that")
    for (name, contents) in [("garbled", "not a database"), ("emptied", "")] {
        let damaged = try folder(name)
        try FileManager.default.createDirectory(at: damaged.appendingPathComponent(".graphitree"), withIntermediateDirectories: true)
        try contents.write(to: ProjectDatabase.url(in: damaged), atomically: true, encoding: .utf8)
        expectEqual(problem(damaged), .damaged, "a damaged index is called that (\(name))")
    }

    let held = try folder("held")
    try writeMadeUpDatabase(code, in: held)
    let holder = try DatabaseQueue(path: ProjectDatabase.url(in: held).path)
    try holder.writeWithoutTransaction { db in
        try db.execute(sql: "PRAGMA locking_mode = EXCLUSIVE")
        try db.execute(sql: "DELETE FROM files WHERE path = 'main.ts'")
    }
    expectEqual(problem(held), .unfinished, "an index something else is holding isn't taken for a damaged one, which would be deleted")
    try holder.close()

    // A tool in a sandbox can read a project and not write to it, and SQLite wants to write beside
    // a database like codegraph's even to read it.
    let locked = try folder("locked")
    try writeMadeUpDatabase(code, in: locked)
    let index = locked.appendingPathComponent(".graphitree")
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: index.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: index.path) }
    expectEqual(problem(locked), nil, "an index in a folder that can't be written still opens")

    // MARK: The stand-in does what codegraph 1.6.7 did when it was tried

    let standIn = StandIn()
    standIn.code[shop.path] = code
    standIn.code[worktree.path] = MadeUpCode(files: ["only-here.ts"], items: [], links: [])
    func run(_ arguments: String..., at folder: URL) throws -> Int32 { try standIn.program.run(arguments, folder, 5).status }
    let alone = try folder("alone")
    expectEqual(try run("sync", ".", at: alone), 1, "stand-in: a refresh with no index anywhere fails")
    expectEqual(try run("sync", ".", at: worktree), 0, "stand-in: in a worktree it climbs to the main checkout and reports success")
    expectEqual(problem(worktree), .missing, "stand-in: and the worktree still has no index")
    expectEqual(try run("init", "--local-only", "--yes", ".", at: worktree), 0, "stand-in: a first index works there")
    expectEqual(try ProjectDatabase(folder: worktree).files(), ["only-here.ts"], "stand-in: and holds the worktree's own files")
    expectEqual(standIn.calls.map(\.project), [alone.path, worktree.path, worktree.path], "stand-in: it keeps each call")
}
