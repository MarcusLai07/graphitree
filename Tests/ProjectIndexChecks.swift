import Foundation
import GRDB

// Checks for keeping one project's index current, and for the list of what's left out of it. The
// stand-in answers for codegraph, and every project is made up, in a temporary folder. Called from
// main.swift.

func projectIndexChecks() throws {
    let manager = FileManager.default
    let base = try checkFolder("refresh")
    defer { try? manager.removeItem(at: base) }
    func folder(_ path: String) throws -> URL {
        let url = base.appendingPathComponent(path, isDirectory: true)
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: What's left out

    func reading(_ text: String, _ projects: String...) -> [LeftOut.Line] {
        LeftOut.reading(graphifyIgnore: text, projects: projects).lines
    }
    expectEqual(reading("# note\n/work/shop/vendor/\n/home/old/\n*.min.js\n", "work/shop", "home/old"),
                [.init(project: "work/shop", pattern: "/vendor/"), .init(project: "home/old", pattern: ""), .init(project: "*", pattern: "*.min.js")], "graphify's list carries over")
    expectEqual(reading("generated/\nvendor\n**/dist/\n", "work/shop"),
                [.init(project: "*", pattern: "**/generated/"), .init(project: "*", pattern: "**/vendor/"), .init(project: "*", pattern: "**/dist/")], "a folder's name alone means that folder at any depth")
    expectEqual(reading("static/lib/\nwork/shop/src/gen/\n", "work/shop"),
                [.init(project: "*", pattern: "**/static/lib/"), .init(project: "work/shop", pattern: "/src/gen/")], "a path that starts in no project means that path in any of them")
    expectEqual(reading("/archive/\n/home/\n", "work/shop", "home/notes", "home/old"),
                [.init(project: "archive", pattern: ""), .init(project: "home", pattern: "")], "a folder of projects is left out as one, so a new project in it is too")
    expectEqual(reading("old/\n", "work/shop", "home/old"),
                [.init(project: "*", pattern: "**/old/"), .init(project: "home/old", pattern: "")], "a name that's also a project's leaves out that project")
    expectEqual(reading("/work/*/dist/\n/*/shop/*.gen.ts\n/work/**/tmp/\n", "work/shop", "work/till", "home/notes"),
                [.init(project: "work/shop", pattern: "/dist/"), .init(project: "work/till", pattern: "/dist/"), .init(project: "work/shop", pattern: "/*.gen.ts"),
                 .init(project: "work/shop", pattern: "**/tmp/"), .init(project: "work/till", pattern: "**/tmp/")], "stars in a path reach each project they match")
    expectEqual(reading("/work/shop/src/app/[[]id]/page.tsx\n/work/shop/vendor\n/home/old\n", "work/shop", "home/old"),
                [.init(project: "work/shop", pattern: "/src/app/[id]/page.tsx"), .init(project: "work/shop", pattern: "/vendor/"), .init(project: "home/old", pattern: "")], "a bracket graphify needed escaped is itself again, and a folder needs no slash after it")
    expectEqual(reading("/*\n!/work/\n*.min.js\n*.min.js\r\n", "work/shop", "home/old"),
                [.init(project: "home", pattern: ""), .init(project: "*", pattern: "*.min.js")], "a line that starts with ! takes back an earlier one, and nothing is listed twice")

    let away = LeftOut.reading(graphifyIgnore: "/work/gone/out/\nwork/gone/tmp/\n/work/gone/\n/solo/out/\nstatic/lib/\n/work/\n", projects: ["home/old"], groups: ["work"]).lines
    expectEqual(away, [.init(project: "work/gone", pattern: "/out/"), .init(project: "work/gone", pattern: "/tmp/"), .init(project: "work/gone", pattern: ""), .init(project: "solo", pattern: "/out/"),
                       .init(project: "*", pattern: "**/static/lib/"), .init(project: "work", pattern: "")], "a path in a project that isn't on this Mac now is still about that project")

    let list = LeftOut(lines: [.init(project: "*", pattern: "*.min.js"), .init(project: "work/shop", pattern: "/vendor/"), .init(project: "work/till", pattern: "/gen/"),
                               .init(project: "work/shop", pattern: "*.min.js"), .init(project: "home/old", pattern: ""), .init(project: "archive", pattern: "")])
    expectEqual(list.patterns(for: "work/shop"), ["*.min.js", "/vendor/"], "a project's patterns are its own and the ones for every project, each once")
    expectEqual(list.patterns(for: "home/old"), ["*.min.js"], "leaving out a whole project isn't a pattern")
    check(list.isLeftOut("home/old") && list.isLeftOut("archive/kite"), "a project is left out by its own line, or its folder's")
    check(!list.isLeftOut("work/shop") && !list.isLeftOut("home/older") && !list.isLeftOut("home"), "and by nothing less")

    let data = try folder("data")
    expectEqual(LeftOut.load(from: data).lines, [], "nothing is left out to start with")
    try list.save(to: data)
    expectEqual(LeftOut.load(from: data), list, "the list comes back as it was saved")
    let saved = data.appendingPathComponent("left-out.json")
    try "{ half a file".write(to: saved, atomically: true, encoding: .utf8)
    check((try? list.save(to: data)) == nil, "a list that can't be read isn't written over")
    expectEqual(try String(contentsOf: saved, encoding: .utf8), "{ half a file", "so what's in it can still be put right")

    // MARK: Refreshing one project

    let standIn = StandIn()
    let locks = base.appendingPathComponent("locks", isDirectory: true)
    let firstIndex = ["init", "--local-only", "--yes", "."]
    let update = ["sync", "."]
    func index(_ project: URL) -> ProjectIndex { ProjectIndex(folder: project, program: standIn.program, locks: locks) }
    /// A project whose only code is one function in one file.
    func project(_ path: String, holding name: String) throws -> URL {
        let url = try folder(path)
        standIn.code[url.path] = MadeUpCode(files: ["src/\(name).ts"], items: [("function", name, "src/\(name).ts", 1)], links: [])
        return url
    }
    /// The functions in a project's own index, or none when it has no index that can be read.
    func itemNames(_ project: URL) -> [String] {
        (try? ProjectDatabase(folder: project).read { try String.fetchAll($0, sql: "SELECT name FROM nodes WHERE kind = 'function' ORDER BY name") }) ?? []
    }
    /// Refreshes, and says what codegraph was asked to do.
    func refresh(_ project: URL, rebuild: Bool = false) -> (result: ProjectIndex.Refresh, commands: [[String]]) {
        standIn.forget()
        let result = index(project).refresh(leftOut: [], rebuild: rebuild)
        return (result, standIn.calls.map(\.arguments))
    }
    func damage(_ project: URL) throws {
        try manager.createDirectory(at: project.appendingPathComponent(".graphitree"), withIntermediateDirectories: true)
        try "not a database".write(to: ProjectDatabase.url(in: project), atomically: true, encoding: .utf8)
    }

    let shop = try project("work/shop", holding: "addToCart")
    check(index(shop).refreshedAt == nil, "a project that was never indexed has no date")
    let started = Date.now
    let fresh = refresh(shop)
    expectEqual(fresh.result, .ready, "a first refresh indexes the project")
    expectEqual(fresh.commands, [firstIndex], "with codegraph's first index, hidden from git")
    check((index(shop).refreshedAt ?? .distantPast) >= started, "and its date is kept")
    var beganBy = Date.distantPast
    standIn.onCall = { _, _ in
        beganBy = .now
        Thread.sleep(forTimeInterval: 0.01)
    }
    _ = refresh(shop)
    standIn.onCall = nil
    check((index(shop).refreshedAt ?? .distantFuture) <= beganBy, "it's when the refresh began, because codegraph may have read past an edit made since")
    standIn.code[shop.path]?.items.append(("function", "emptyCart", "src/addToCart.ts", 9))
    let later = refresh(shop)
    expectEqual(later.result, .ready, "a later refresh works too")
    expectEqual(later.commands, [update], "and only updates the index")
    expectEqual(itemNames(shop), ["addToCart", "emptyCart"], "which then has what changed")

    // codegraph climbs to the main checkout's index when a worktree's can't be read, and says it
    // worked. Nothing may take that for the worktree's own.
    let worktree = try project("work/shop/.claude/worktrees/fix", holding: "onlyInWorktree")
    let firstInWorktree = refresh(worktree)
    expectEqual(firstInWorktree.result, .ready, "a worktree is indexed by itself")
    expectEqual(firstInWorktree.commands, [firstIndex], "and the main checkout's index isn't taken for its own")
    try damage(worktree)
    let mended = refresh(worktree)
    expectEqual(mended.result, .ready, "a damaged index is thrown away and made again")
    expectEqual(mended.commands, [firstIndex], "rather than updated")
    expectEqual(itemNames(worktree), ["onlyInWorktree"], "from the worktree, never the main checkout")
    standIn.onCall = { _, project in try? damage(project) }
    let climbed = refresh(worktree)
    standIn.onCall = nil
    expectEqual(climbed.commands, [update], "an index can be damaged while it's being updated")
    expectEqual(climbed.result, .failed("codegraph finished, but the index here can't be read."), "and then codegraph saying it worked counts for nothing")
    expectEqual(refresh(worktree).result, .ready, "the next refresh makes it again")

    let till = try project("work/till", holding: "openDrawer")
    try writeMadeUpDatabase(MadeUpCode(files: ["old.ts"], items: [], links: []), in: till, layout: 16)
    let relaid = refresh(till)
    expectEqual(relaid.result, .ready, "an index of another layout is made again")
    expectEqual(relaid.commands, [firstIndex], "from the start")
    expectEqual(itemNames(till), ["openDrawer"], "and holds what's there now")
    let newer = CodegraphProgram { _, project, _ in
        try writeMadeUpDatabase(MadeUpCode(files: ["new.ts"], items: [], links: []), in: project, layout: 18)
        return CodegraphRun(status: 0, output: "Done\n", errors: "", timedOut: false, isStillRunning: false)
    }
    expectEqual(ProjectIndex(folder: till, program: newer, locks: locks).refresh(leftOut: [], rebuild: true),
                .failed("codegraph wrote its index in layout 18, which this version of Graphitree can't read."), "a layout Graphitree doesn't know is refused, and said so")

    // Something else may be writing an unfinished index, so it's finished and never deleted.
    let halfway = try project("home/notes", holding: "findNote")
    try writeMadeUpDatabase(MadeUpCode(files: [], items: [], links: []), in: halfway, state: "indexing")
    let kept = halfway.appendingPathComponent(".graphitree/kept")
    try "still here".write(to: kept, atomically: true, encoding: .utf8)
    // It may be most of a first index, so it gets as long as one.
    standIn.slow[halfway.path] = 60
    let finished = refresh(halfway)
    standIn.slow[halfway.path] = nil
    expectEqual(finished.result, .ready, "an index that was stopped halfway is finished")
    expectEqual(finished.commands, [update], "by updating it")
    check(manager.fileExists(atPath: kept.path), "and it isn't deleted first")
    let rebuilt = refresh(halfway, rebuild: true)
    expectEqual(rebuilt.result, .ready, "a project can be indexed again from the start")
    expectEqual(rebuilt.commands, [firstIndex], "with a first index")
    check(!manager.fileExists(atPath: kept.path), "and nothing of the last one stays")

    let readmeOnly = try folder("home/readme-only")
    expectEqual(refresh(readmeOnly).result, .noCode, "a project with no code isn't a failure")
    check(index(readmeOnly).refreshedAt != nil, "and it was refreshed all the same")
    expectEqual(refresh(readmeOnly).commands, [update], "so it isn't started over each time")

    // Only `.graphitree` itself is ever deleted, and not what a link there points at.
    let linked = try project("work/till-linked", holding: "pay")
    let elsewhere = try folder("elsewhere")
    try "mine".write(to: elsewhere.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
    try "not a database".write(to: elsewhere.appendingPathComponent("codegraph.db"), atomically: true, encoding: .utf8)
    try manager.createSymbolicLink(at: linked.appendingPathComponent(".graphitree"), withDestinationURL: elsewhere)
    expectEqual(refresh(linked).result, .ready, "an index folder that's a link is replaced")
    check(manager.fileExists(atPath: elsewhere.appendingPathComponent("notes.txt").path), "and what it pointed at is left alone")

    // MARK: When a refresh doesn't work

    guard let lastRefresh = index(shop).refreshedAt else { return check(false, "the project was refreshed before") }
    standIn.fails[shop.path] = "Sync could not acquire the file lock"
    expectEqual(refresh(shop).result, .old(lastRefresh, why: "codegraph said “Failed to sync: Sync could not acquire the file lock”"), "a project that can't be updated keeps its last index, with what codegraph said")
    expectEqual(index(shop).refreshedAt, lastRefresh, "and its date stays the last one that worked")
    expectEqual(itemNames(shop), ["addToCart", "emptyCart"], "and it still answers")
    standIn.fails[shop.path] = nil
    standIn.slow[shop.path] = 60
    expectEqual(index(shop).refresh(leftOut: [], wait: 0.2), .old(lastRefresh, why: "it took too long"), "a slow refresh keeps it too")
    standIn.slow[shop.path] = nil
    let gone = CodegraphProgram { _, _, _ in throw PlaybookError(message: "codegraph isn't there any more.") }
    expectEqual(ProjectIndex(folder: shop, program: gone, locks: locks).refresh(leftOut: []), .old(lastRefresh, why: "codegraph isn't there any more"), "so does a codegraph that can't be started")

    // An AI tool in a sandbox can read a project and not write to it.
    let shopIndex = shop.appendingPathComponent(".graphitree")
    try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: shopIndex.path)
    let readOnly = refresh(shop).result
    try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shopIndex.path)
    expectEqual(readOnly, .old(lastRefresh, why: "codegraph said “Failed to sync: Sync could not acquire the file lock”"), "a project that can't be written keeps its last index")
    expectEqual(refresh(shop).result, .ready, "once it can be written, it's refreshed")
    check((index(shop).refreshedAt ?? .distantPast) > lastRefresh, "and the date moves on")

    // As with a full disk, or a drive that gives an error for a moment.
    let shopDatabase = ProjectDatabase.url(in: shop).path
    standIn.fails[shop.path] = "disk is full"
    try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: shopDatabase)
    expectEqual(refresh(shop).result, .failed("Failed to sync: disk is full"), "an index that can't be opened isn't taken for a damaged one")
    try? manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: shopDatabase)
    expectEqual(itemNames(shop), ["addToCart", "emptyCart"], "so it's still there afterwards")
    standIn.fails[shop.path] = nil

    let stuck = try project("work/till-stuck", holding: "pay")
    try damage(stuck)
    try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stuck.appendingPathComponent(".graphitree").path)
    let unmended = refresh(stuck)
    try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stuck.appendingPathComponent(".graphitree").path)
    if case .failed(let why) = unmended.result { check(!why.isEmpty, "a damaged index that can't be deleted is a failure that says why") } else { check(false, "a damaged index that can't be deleted is a failure: got \(unmended.result)") }
    expectEqual(unmended.commands, [], "and codegraph isn't run, because it would use the index of a folder above")

    let broken = try project("work/till-broken", holding: "pay")
    standIn.fails[broken.path] = "disk is full"
    expectEqual(refresh(broken).result, .failed("Failed to sync: disk is full"), "with no index at all, it's codegraph's own last line")
    check(index(broken).refreshedAt == nil, "and it doesn't count as refreshed")
    expectEqual(ProjectIndex(folder: broken, program: gone, locks: locks).refresh(leftOut: []), .failed("codegraph isn't there any more."), "or why codegraph couldn't be started")
    // Such as a first index that was left to finish, which nobody has seen work.
    try writeMadeUpDatabase(MadeUpCode(files: ["a.ts"], items: [], links: []), in: broken)
    expectEqual(refresh(broken).result, .failed("Failed to sync: disk is full"), "an index with no date can't be called old")

    // MARK: A first index that takes long

    let big = try project("work/shop-big", holding: "pay")
    // codegraph writes its database from the start, and marks it finished at the end.
    standIn.onCall = { arguments, project in
        if arguments.first == "init" { try? writeMadeUpDatabase(MadeUpCode(files: [], items: [], links: []), in: project, state: "indexing") }
    }
    let large = try project("work/shop-large", holding: "pay")
    for project in [big, large] {
        standIn.slow[project.path] = 600
        expectEqual(index(project).refresh(leftOut: [], firstWait: 0.2), .stillIndexing, "a first index that takes long carries on by itself")
        standIn.slow[project.path] = nil
    }
    standIn.onCall = nil
    expectEqual(refresh(large).result, .ready, "once it's done, the project is refreshed like any other")
    standIn.fails[large.path] = "disk is full"
    try writeMadeUpDatabase(MadeUpCode(files: [], items: [], links: []), in: large, state: "indexing")
    expectEqual(refresh(large).result, .failed("Failed to sync: disk is full"), "and an update that breaks later isn't taken for that first index")
    standIn.fails[big.path] = "Sync could not acquire the file lock"
    expectEqual(refresh(big).result, .stillIndexing, "asked again meanwhile, it's still that, and not a failure")
    expectEqual(refresh(big, rebuild: true).commands, [update], "and starting over doesn't delete it from under codegraph")
    /// Makes everything in a project's index look hours old.
    func age(_ project: URL) throws {
        let folder = project.appendingPathComponent(".graphitree")
        for name in try manager.contentsOfDirectory(atPath: folder.path) {
            try manager.setAttributes([.modificationDate: Date.now.addingTimeInterval(-7200)], ofItemAtPath: folder.appendingPathComponent(name).path)
        }
    }
    try age(big)
    expectEqual(refresh(big).result, .failed("Failed to sync: Sync could not acquire the file lock"), "two hours later nothing is still at it, so it's a failure")
    expectEqual(refresh(big, rebuild: true).commands, [firstIndex], "and it can be started over")
    standIn.fails[big.path] = nil
    expectEqual(refresh(big).result, .ready, "which works once codegraph does")
    let takingLong = CodegraphProgram { _, _, _ in CodegraphRun(status: -1, output: "Scanning\n", errors: "", timedOut: true, isStillRunning: false) }
    try writeMadeUpDatabase(MadeUpCode(files: [], items: [], links: []), in: big, state: "indexing")
    expectEqual(ProjectIndex(folder: big, program: takingLong, locks: locks).refresh(leftOut: []), .failed("codegraph took too long, so it was stopped."), "an index that can't be finished in time is a failure, not one that's still going")

    // MARK: Two refreshes at once

    /// How many times this process has a file in a folder open. The checks before these leave
    /// thousands of pipes open, so it looks at every number there can be.
    func openFiles(in folder: URL) -> Int {
        (0..<getdtablesize()).filter { descriptor in
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            return fcntl(descriptor, F_GETPATH, &path) == 0 && String(cString: path).hasPrefix(folder.path + "/")
        }.count
    }
    /// Starts other refreshes while codegraph is busy with the first, which goes on once they're
    /// all waiting for it. Gives every result, the first one's first.
    func atOnce(_ project: URL, others: Int = 1, rebuild: Bool = false) -> [ProjectIndex.Refresh] {
        standIn.forget()
        let rest = Results(), ended = DispatchGroup()
        let isStarted = Results()
        standIn.onCall = { _, _ in
            guard isStarted.all.isEmpty else { return }
            isStarted.add(.ready)
            for _ in 1...others { DispatchQueue.global().async(group: ended) { rest.add(index(project).refresh(leftOut: [], rebuild: rebuild)) } }
            check(eventually { openFiles(in: locks) == 1 + others }, "a second refresh waits for the first")
        }
        let first = index(project).refresh(leftOut: [])
        ended.wait()
        standIn.onCall = nil
        return [first] + rest.all
    }
    expectEqual(atOnce(shop), [.ready, .ready], "two refreshes of one project at once both work")
    expectEqual(standIn.calls.map(\.arguments), [update, update], "and the second runs codegraph itself, because the first may have read past an edit made since")
    expectEqual(atOnce(shop, others: 4), Array(repeating: .ready, count: 5), "so do five")
    expectEqual(standIn.calls.map(\.arguments), [update, update], "and all that waited share one run")
    expectEqual(atOnce(readmeOnly, others: 2), [.noCode, .noCode, .noCode], "with no code, each says so")
    guard let beforeFailing = index(shop).refreshedAt else { return check(false, "the project was refreshed before") }
    standIn.fails[shop.path] = "disk is full"
    let fullDisk = ProjectIndex.Refresh.old(beforeFailing, why: "codegraph said “Failed to sync: disk is full”")
    expectEqual(atOnce(shop, others: 2), [fullDisk, fullDisk, fullDisk], "those that waited for a refresh that failed")
    expectEqual(standIn.calls.map(\.arguments), [update, update, update], "each try for themselves")
    standIn.fails[shop.path] = nil

    let heldLocks = base.appendingPathComponent("held-locks", isDirectory: true)
    func refreshWhileHeld(_ project: URL) -> ProjectIndex.Refresh { ProjectIndex(folder: project, program: standIn.program, locks: heldLocks).refresh(leftOut: [], wait: 0.2, firstWait: 0.2) }
    /// Keeps the lock of a project, as another process would, while `work` runs.
    func holding(_ project: URL, _ work: () throws -> Void) throws {
        try? manager.removeItem(at: heldLocks)
        _ = refreshWhileHeld(project)
        let names = try manager.contentsOfDirectory(atPath: heldLocks.path)
        expectEqual(names.count, 1, "a project has one lock")
        let descriptor = open(heldLocks.appendingPathComponent(names.first ?? "").path, O_RDWR)
        check(flock(descriptor, LOCK_EX | LOCK_NB) == 0, "which is let go after a refresh")
        defer { close(descriptor) }
        standIn.forget()
        try work()
    }
    try holding(shop) {
        guard let date = index(shop).refreshedAt else { return check(false, "the project was refreshed before") }
        expectEqual(refreshWhileHeld(shop), .old(date, why: "it took too long"), "a project someone else is still refreshing answers from its last index")
        let sameShop = URL(fileURLWithPath: shop.path.replacingOccurrences(of: "/private/var/", with: "/var/"), isDirectory: true)
        expectEqual(refreshWhileHeld(sameShop), .old(date, why: "it took too long"), "whichever way its path is written")
        expectEqual(standIn.calls.count, 0, "without running codegraph")
        expectEqual(refreshWhileHeld(till), .ready, "another project doesn't wait for it")
    }
    for rebuild in [false, true] {
        let asking = DispatchGroup()
        try holding(shop) {
            DispatchQueue.global().async(group: asking) { _ = ProjectIndex(folder: shop, program: standIn.program, locks: heldLocks).refresh(leftOut: [], rebuild: rebuild) }
            check(eventually { openFiles(in: heldLocks) == 2 }, "a refresh waits for whoever has the project")
            try Data().write(to: shop.appendingPathComponent(".graphitree/refreshed"))
        }
        asking.wait()
        expectEqual(standIn.calls.map(\.arguments), rebuild ? [firstIndex] : [], rebuild ? "but starting over isn't skipped for it" : "one that began after it was asked for is enough")
    }
    let unseen = try project("work/shop-new", holding: "pay")
    standIn.fails[unseen.path] = "disk is full"
    try holding(unseen) {
        expectEqual(refreshWhileHeld(unseen), .stillIndexing, "a project someone else is indexing for the first time is called that")
    }

    let noFolder = base.appendingPathComponent("a-file")
    try "not a folder".write(to: noFolder, atomically: true, encoding: .utf8)
    expectEqual(ProjectIndex(folder: shop, program: standIn.program, locks: noFolder).refresh(leftOut: []), .ready, "where a lock can't be made, the refresh goes on without one")

    // MARK: Paths that are left out

    @discardableResult
    func git(_ repo: URL, _ arguments: String...) throws -> String {
        let result = try ProcessRunner.run("/usr/bin/git", ["-C", repo.path] + arguments, environment: ["GIT_CONFIG_GLOBAL": "/dev/null"], timeout: 60)
        if result.status != 0 { check(false, "made-up repo: git \(arguments.joined(separator: " ")): \(result.errors)") }
        return result.output
    }
    /// A project with one file to keep and one to leave out, committed in a repo of its own.
    func repo(_ path: String) throws -> URL {
        let url = try folder(path)
        let files = ["src/cart.ts", "src/gen/a.ts"]
        standIn.code[url.path] = MadeUpCode(files: files, items: [], links: [])
        for file in files {
            try manager.createDirectory(at: url.appendingPathComponent(file).deletingLastPathComponent(), withIntermediateDirectories: true)
            try "// made up\n".write(to: url.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        try git(url, "init", "-q", "-b", "main")
        for (key, value) in [("user.name", "Potter"), ("user.email", "potter@example.com"), ("commit.gpgsign", "false")] { try git(url, "config", key, value) }
        try git(url, "add", "-A")
        try git(url, "commit", "-q", "-m", "start")
        return url
    }
    func gitStatus(_ repo: URL) -> String { (try? git(repo, "status", "--porcelain", "--untracked-files=all")) ?? "no status" }
    func files(_ project: URL) -> [String] { (try? ProjectDatabase(folder: project).files()) ?? [] }
    func settings(_ project: URL) -> String? { try? String(contentsOf: project.appendingPathComponent("codegraph.json"), encoding: .utf8) }
    func leavingOut(_ patterns: [String], _ project: URL) -> (result: ProjectIndex.Refresh, commands: [[String]]) {
        standIn.forget()
        let result = index(project).refresh(leftOut: patterns)
        return (result, standIn.calls.map(\.arguments))
    }

    let tracked = try repo("work/shop-in-git")
    let gitExclude = tracked.appendingPathComponent(".git/info/exclude")
    let ownExclude = "# mine\n*.local\n"
    try ownExclude.write(to: gitExclude, atomically: true, encoding: .utf8)
    let without = leavingOut(["/src/gen/"], tracked)
    expectEqual(without.result, .ready, "a project with something left out is refreshed")
    expectEqual(files(tracked), ["src/cart.ts"], "and a left-out path isn't indexed")
    expectEqual(without.commands, [firstIndex, update], "which takes one more update the first time")
    expectEqual(settings(tracked), """
        {
          "_graphitree" : "\(ProjectIndex.author)",
          "exclude" : [
            "/src/gen/"
          ]
        }
        """, "codegraph's settings say what, and who wrote them")
    expectEqual(gitStatus(tracked), "", "and git never sees any of it")
    let excluded = try String(contentsOf: gitExclude, encoding: .utf8)
    check(excluded.hasPrefix(ownExclude) && excluded != ownExclude, "the lines already in git's exclude file stay")
    expectEqual(leavingOut(["/src/gen/"], tracked).commands, [update], "later it takes one update")

    expectEqual(leavingOut(["src/cart.ts"], tracked).commands, [update], "a changed list is taken up in one update")
    expectEqual(files(tracked), ["src/gen/a.ts"], "with what it leaves out now, and what it doesn't any more")
    check(settings(tracked)?.contains("\"/src/cart.ts\"") == true, "a path is written from the project's folder, so it can't mean one further down")
    let putBack = leavingOut([], tracked)
    expectEqual(putBack.commands, [update], "with nothing left out any more, one update")
    expectEqual(files(tracked), ["src/cart.ts", "src/gen/a.ts"], "brings everything back")
    check(settings(tracked) == nil, "and the settings go")
    expectEqual(try String(contentsOf: gitExclude, encoding: .utf8), ownExclude, "with their line in git's exclude file")

    expectEqual(leavingOut(["/vendor/", "*.min.js"], tracked).commands, [update], "a project the list doesn't touch is updated once")
    check(settings(tracked) == nil, "and gets no settings file")

    // A refresh that waited for another one may know of a newer list.
    let lists = Results(), listsEnded = DispatchGroup()
    var isSecondStarted = false
    standIn.forget()
    standIn.onCall = { _, _ in
        guard !isSecondStarted else { return }
        isSecondStarted = true
        DispatchQueue.global().async(group: listsEnded) { lists.add(index(tracked).refresh(leftOut: ["/src/gen/"])) }
        check(eventually { openFiles(in: locks) == 2 }, "a second refresh with another list waits for the first")
    }
    _ = index(tracked).refresh(leftOut: [])
    listsEnded.wait()
    standIn.onCall = nil
    expectEqual(lists.all, [.ready], "it works")
    expectEqual(files(tracked), ["src/cart.ts"], "and its list is followed, rather than skipped")

    // The index holds a path that should be out until the second update works.
    let halfDone = try repo("work/till-in-git")
    standIn.onCall = { arguments, project in if arguments == update { standIn.fails[project.path] = "disk is full" } }
    expectEqual(leavingOut(["/src/gen/"], halfDone).result, .failed("Failed to sync: disk is full"), "a left-out path that's still in the index isn't called ready")
    check(index(halfDone).refreshedAt == nil, "or refreshed")
    standIn.onCall = nil
    standIn.fails[halfDone.path] = nil
    expectEqual(leavingOut(["/src/gen/"], halfDone).result, .ready, "the next refresh puts it right")
    expectEqual(files(halfDone), ["src/cart.ts"], "without the path")

    // A repo's own settings are never changed, whatever they say.
    for (name, own) in [("kite", "{ \"exclude\": [\"tests/\"] }\n"), ("kite-unreadable", "{ half a file"), ("kite-other", "{ \"_graphitree\": \"mine\" }")] {
        let kite = try repo("home/\(name)")
        try own.write(to: kite.appendingPathComponent("codegraph.json"), atomically: true, encoding: .utf8)
        let before = gitStatus(kite)
        let result = leavingOut(["/src/gen/"], kite)
        expectEqual(result.result, .ready, "a repo with its own codegraph.json is indexed (\(name))")
        expectEqual(result.commands, [firstIndex], "by its own settings (\(name))")
        expectEqual(leavingOut([], kite).result, .ready, "with nothing left out too (\(name))")
        try index(kite).remove()
        expectEqual(settings(kite), own, "and that file is never changed or removed (\(name))")
        expectEqual(gitStatus(kite), before, "or hidden from git (\(name))")
    }

    // One Graphitree wrote is the repo's from the moment someone changes it.
    let taken = try repo("home/kite-taken")
    _ = leavingOut(["/src/gen/"], taken)
    for own in ["{ \"_graphitree\": \"\(ProjectIndex.author)\", \"exclude\": [\"/src/gen/\"], \"include\": [\"docs/\"] }\n", "{ \"exclude\": [\"/src/gen/\", \"tests/\"] }\n"] {
        try own.write(to: taken.appendingPathComponent("codegraph.json"), atomically: true, encoding: .utf8)
        expectEqual(leavingOut(["/src/pay/"], taken).result, .ready, "settings that someone added to are followed")
        expectEqual(settings(taken), own, "and not written over")
        expectEqual(gitStatus(taken), "?? codegraph.json\n", "git sees the file from then on")
    }
    try index(taken).remove()
    check(settings(taken) != nil, "and it stays when the index goes")

    let linking = try repo("home/notes-linked")
    try manager.createSymbolicLink(atPath: linking.appendingPathComponent("codegraph.json").path, withDestinationPath: "../not-here.json")
    expectEqual(leavingOut(["/src/gen/"], linking).result, .ready, "a codegraph.json that links to a missing file is the repo's own too")
    expectEqual(try? manager.destinationOfSymbolicLink(atPath: linking.appendingPathComponent("codegraph.json").path), "../not-here.json", "so the link stays")

    let latin = try repo("home/notes-latin")
    let latinExclude = latin.appendingPathComponent(".git/info/exclude")
    let latinLines = Data("# caf".utf8) + [0xE9] + Data("\n*.local\n".utf8)
    try latinLines.write(to: latinExclude)
    expectEqual(leavingOut(["/src/gen/"], latin).result, .ready, "a repo whose exclude file isn't UTF-8 is refreshed")
    expectEqual(try Data(contentsOf: latinExclude), latinLines, "and the lines in that file aren't lost")

    // Where git can't be told to look away, the file isn't written.
    let sealed = try repo("work/till-sealed")
    let sealedInfo = sealed.appendingPathComponent(".git/info")
    try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sealedInfo.path)
    let inSealed = leavingOut(["/src/gen/"], sealed)
    try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sealedInfo.path)
    expectEqual(inSealed.result, .ready, "a repo whose exclude file can't be written is still refreshed")
    check(settings(sealed) == nil && gitStatus(sealed).isEmpty, "with no settings file for git to find")
    let lost = try project("work/till-lost", holding: "pay")
    try "gitdir: \(base.path)/nowhere\n".write(to: lost.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    expectEqual(leavingOut(["/src/"], lost).result, .ready, "so is a worktree whose repo has gone")
    check(settings(lost) == nil, "with no settings file either")
    let plain = try project("home/notes-plain", holding: "pay")
    expectEqual(leavingOut(["/src/"], plain).result, .noCode, "outside git there's nothing to hide it from, so the path is left out")
    check(settings(plain) != nil, "by a settings file")

    // Next.js names folders like this, and git would read the brackets as one letter.
    let routes = try repo("work/shop-routes")
    standIn.code[routes.path] = MadeUpCode(files: ["app/[id]/page.ts", "app/i/page.ts"], items: [], links: [])
    expectEqual(leavingOut(["/app/[id]/"], routes).result, .ready, "a path with brackets in it can be left out")
    expectEqual(files(routes), ["app/i/page.ts"], "and it means those brackets")
    expectEqual(leavingOut(["/app/[id]/"], routes).commands, [update], "the list is known again the next time")

    let monorepo = try repo("work/shops")
    let part = try folder("work/shops/apps/[web]")
    standIn.code[part.path] = MadeUpCode(files: ["page.ts", "gen/a.ts"], items: [], links: [])
    expectEqual(leavingOut(["/gen/"], part).result, .ready, "a project can be a folder inside a repo")
    expectEqual(files(part), ["page.ts"], "with paths from its own folder")
    expectEqual(gitStatus(monorepo), "", "and git doesn't see its settings either")

    // MARK: Removing an index

    // Worktrees share the main checkout's exclude file.
    let branch = base.appendingPathComponent("work/shop-fix", isDirectory: true)
    try git(tracked, "worktree", "add", "-q", "-b", "fix", branch.path)
    standIn.code[branch.path] = standIn.code[tracked.path]
    expectEqual(leavingOut(["/src/gen/"], branch).result, .ready, "a path is left out of a worktree too")
    expectEqual(files(branch), ["src/cart.ts"], "by its own settings")
    expectEqual(gitStatus(branch) + gitStatus(tracked), "", "which git doesn't see, there or in the main checkout")
    try index(branch).remove()
    check(settings(branch) == nil && !manager.fileExists(atPath: branch.appendingPathComponent(".graphitree").path), "removing a worktree's index takes its settings along")
    expectEqual(gitStatus(branch) + gitStatus(tracked), "", "and the main checkout's stay hidden")
    check(files(tracked) == ["src/cart.ts"] && settings(tracked) != nil, "and in use")

    try index(tracked).remove()
    check(index(tracked).refreshedAt == nil && !manager.fileExists(atPath: tracked.appendingPathComponent(".graphitree").path), "removing a project's index deletes it")
    check(settings(tracked) == nil, "with the settings Graphitree wrote")
    expectEqual(try String(contentsOf: gitExclude, encoding: .utf8), ownExclude, "and git's exclude file is as it was")
    expectEqual(gitStatus(tracked), "", "so nothing of it is left")
    try index(tracked).remove()
    check(manager.fileExists(atPath: tracked.appendingPathComponent("src/gen/a.ts").path), "removing it twice is fine, and the code is never touched")

    try holding(shop) {
        let held = ProjectIndex(folder: shop, program: standIn.program, locks: heldLocks)
        check((try? held.remove(wait: 0.2)) == nil, "an index someone is refreshing isn't removed")
        expectEqual(itemNames(shop), ["addToCart", "emptyCart"], "and it still answers")
    }
}

/// Refreshing projects into the combined index, which is what the map and searches read.
func projectRefresherChecks() throws {
    let manager = FileManager.default
    let base = try checkFolder("refresher")
    defer { try? manager.removeItem(at: base) }
    let standIn = StandIn()
    let root = base.appendingPathComponent("repos", isDirectory: true)
    let locks = base.appendingPathComponent("locks", isDirectory: true)
    let source = GraphSource(outDirectory: root.appendingPathComponent("graphitree-data", isDirectory: true))
    let combined = try GraphIndex.openCombined(source: source, cacheDirectory: base.appendingPathComponent("cache", isDirectory: true))
    var refresher = ProjectRefresher(index: combined, program: standIn.program, locks: locks, rules: RuleSet(entries: []), leftOut: LeftOut(lines: []))

    typealias Place = (project: String, folder: URL)
    /// A project whose only code is one function in one file.
    func project(_ path: String, holding name: String) throws -> Place {
        let url = root.appendingPathComponent(path, isDirectory: true)
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        standIn.code[url.path] = MadeUpCode(files: ["src/\(name).ts"], items: [("function", name, "src/\(name).ts", 1)], links: [])
        return (path, url)
    }
    func status(_ project: String) -> ProjectStatus? { try? combined.projectStatuses().first { $0.project == project } }
    /// The functions the combined index has for a project.
    func copied(_ project: String) -> [String] {
        (try? combined.queue.read { try String.fetchAll($0, sql: "SELECT label FROM nodes WHERE project = ? AND kind = 'function' ORDER BY label", arguments: [project]) }) ?? []
    }
    /// Changes the copy behind Graphitree's back, so that copying the project again would show.
    func mark(_ project: String) throws {
        try combined.queue.write { try $0.execute(sql: "UPDATE nodes SET label = 'marked' WHERE project = ? AND kind = 'function'", arguments: [project]) }
    }
    func refreshedDate(_ place: Place) -> Date? { ProjectIndex(folder: place.folder, program: standIn.program, locks: locks).refreshedAt }
    func age(_ place: Place, by seconds: TimeInterval) throws {
        try manager.setAttributes([.modificationDate: Date.now.addingTimeInterval(-seconds)], ofItemAtPath: place.folder.appendingPathComponent(".graphitree/refreshed").path)
    }

    // MARK: One project

    let shop = try project("work/shop", holding: "addToCart")
    expectEqual(refresher.refresh("work/shop", at: shop.folder), .ready, "a project is refreshed")
    expectEqual(copied("work/shop"), ["addToCart"], "into the combined index")
    expectEqual(status("work/shop")?.state, .ready, "which says it's up to date")
    expectEqual(status("work/shop")?.codegraphVersion, "1.6.7", "and which codegraph read it")
    check(abs((status("work/shop")?.indexedAt ?? .distantPast).timeIntervalSince(refreshedDate(shop) ?? .distantFuture)) < 0.01, "as of when that was")

    try mark("work/shop")
    let firstDate = status("work/shop")?.indexedAt ?? .distantFuture
    _ = eventually { Date.now.timeIntervalSince(firstDate) > 0.05 }
    expectEqual(refresher.refresh("work/shop", at: shop.folder), .ready, "a project whose files didn't change is refreshed too")
    expectEqual(copied("work/shop"), ["marked"], "but it isn't copied again")
    check((status("work/shop")?.indexedAt ?? .distantPast) > firstDate, "though its date moves on")
    expectEqual(status("work/shop")?.codegraphVersion, "1.6.7", "and nothing else about it changes")
    standIn.code[shop.folder.path]?.items.append(("function", "emptyCart", "src/addToCart.ts", 9))
    standIn.code[shop.folder.path]?.files.append("src/new.ts")
    _ = refresher.refresh("work/shop", at: shop.folder)
    expectEqual(copied("work/shop"), ["addToCart", "emptyCart"], "one whose files did change is copied")

    refresher.leftOut = LeftOut(lines: [.init(project: "work/shop", pattern: "/src/new.ts"), .init(project: "work/till", pattern: "/src/")])
    _ = refresher.refresh("work/shop", at: shop.folder)
    expectEqual(try ProjectDatabase(folder: shop.folder).files(), ["src/addToCart.ts"], "what's left out of a project is left out of its index")

    // A repo's own settings aren't changed, so codegraph reads what's left out all the same.
    let kiosk = try project("work/kiosk", holding: "openKiosk")
    standIn.code[kiosk.folder.path] = MadeUpCode(files: ["src/a.ts", "old/b.ts"], items: [("function", "openKiosk", "src/a.ts", 1), ("function", "oldKiosk", "old/b.ts", 1)], links: [("calls", "openKiosk", "oldKiosk", 2)])
    try "{}".write(to: kiosk.folder.appendingPathComponent("codegraph.json"), atomically: true, encoding: .utf8)
    refresher.leftOut.lines.append(.init(project: "work/kiosk", pattern: "/old/"))
    _ = refresher.refresh("work/kiosk", at: kiosk.folder)
    expectEqual(try ProjectDatabase(folder: kiosk.folder).files(), ["old/b.ts", "src/a.ts"], "where the repo has settings of its own, what's left out is in its index")
    expectEqual(copied("work/kiosk"), ["openKiosk"], "but not in the combined one")
    let whole = try ProjectDatabase(folder: kiosk.folder).items(project: "work/kiosk"), less = whole.leavingOut(["/old/"])
    expectEqual(less.files, ["src/a.ts"], "nor are its files")
    expectEqual(whole.links.count - less.links.count, 2, "or the links that lead there: the call, and the file that holds it")
    refresher.leftOut.lines.removeLast()
    _ = refresher.refresh("work/kiosk", at: kiosk.folder)
    expectEqual(copied("work/kiosk"), ["oldKiosk", "openKiosk"], "putting it back brings it back, with no file changed")
    refresher.leftOut = LeftOut(lines: [])
    refresher.rules = RuleSet(entries: [CurationEntry(id: "hide", at: "", op: CurationEntry.Op.hideNode, node: "work/shop|src/addToCart.ts|function|emptyCart")])
    _ = refresher.refresh("work/shop", at: shop.folder, rebuild: true)
    expectEqual(try combined.searchItems("cart", in: ["work/shop"]).map(\.label), ["addToCart", "addToCart.ts"], "what you've hidden stays hidden when a project is copied")
    refresher.rules = RuleSet(entries: [])

    let empty = root.appendingPathComponent("home/readme-only", isDirectory: true)
    try manager.createDirectory(at: empty, withIntermediateDirectories: true)
    expectEqual(refresher.refresh("home/readme-only", at: empty), .noCode, "a project with no code is refreshed")
    expectEqual(status("home/readme-only")?.state, .noCode, "and the combined index says so")

    // MARK: When one doesn't work

    let lastDate = status("work/shop")?.indexedAt
    standIn.fails[shop.folder.path] = "disk is full"
    if case .old = refresher.refresh("work/shop", at: shop.folder) { check(true, "a refresh that fails is an old answer") } else { check(false, "a refresh that fails is an old answer") }
    expectEqual(status("work/shop")?.state, .failed, "and the combined index says it failed")
    expectEqual(status("work/shop")?.problem, "codegraph said “Failed to sync: disk is full”", "and why")
    expectEqual(status("work/shop")?.indexedAt, lastDate, "with the date of what it still has")
    expectEqual(copied("work/shop"), ["addToCart", "emptyCart"], "which still answers")

    // Asking in a sandbox can update a project and not the combined index, which then is behind.
    standIn.fails[shop.folder.path] = nil
    standIn.code[shop.folder.path]?.items.append(("function", "countCart", "src/addToCart.ts", 20))
    standIn.code[shop.folder.path]?.files.append("src/count.ts")
    _ = ProjectIndex(folder: shop.folder, program: standIn.program, locks: locks).refresh(leftOut: [])
    expectEqual(copied("work/shop"), ["addToCart", "emptyCart"], "a project refreshed on its own isn't copied")
    standIn.fails[shop.folder.path] = "disk is full"
    _ = refresher.refresh("work/shop", at: shop.folder)
    expectEqual(copied("work/shop"), ["addToCart", "countCart", "emptyCart"], "until the next refresh, which copies it even when it fails")
    expectEqual(status("work/shop")?.state, .failed, "and still says it failed")
    standIn.fails[shop.folder.path] = nil

    // The index is there and finished, but its items can't be read.
    let till = try project("work/till", holding: "openDrawer")
    let gutted = CodegraphProgram { arguments, folder, timeout in
        let run = try standIn.program.run(arguments, folder, timeout)
        let queue = try DatabaseQueue(path: ProjectDatabase.url(in: folder).path)
        try queue.write { try $0.execute(sql: "ALTER TABLE nodes RENAME TO gone") }
        try queue.close()
        return run
    }
    let failing = ProjectRefresher(index: combined, program: gutted, locks: locks, rules: RuleSet(entries: []), leftOut: LeftOut(lines: []))
    _ = failing.refresh("work/till", at: till.folder)
    expectEqual(status("work/till")?.state, .failed, "a project that can't be copied isn't called up to date")
    expectEqual(status("work/till")?.problem, "Its index can't be read.", "and it says why")
    expectEqual(refresher.refresh("work/till", at: till.folder, rebuild: true), .ready, "starting over puts it right")
    expectEqual(copied("work/till"), ["openDrawer"], "and it's copied")

    let slow = try project("work/slow", holding: "wait")
    standIn.slow[slow.folder.path] = 600
    expectEqual(refresher.refresh("work/slow", at: slow.folder), .stillIndexing, "a first index that takes long goes on")
    check(status("work/slow") == nil, "and the combined index says nothing of it yet")

    // MARK: Many projects

    let broken = try project("work/broken", holding: "pay")
    let notes = try project("home/notes", holding: "findNote")
    standIn.fails[broken.folder.path] = "disk is full"
    /// Refreshes projects, and gives what came back for each and what codegraph was run in.
    func refreshAll(_ places: [Place], within: TimeInterval? = nil, fresherThan: TimeInterval? = nil) -> (results: [String: ProjectIndex.Refresh], ran: [String], notReached: [String]) {
        standIn.forget()
        var results: [String: ProjectIndex.Refresh] = [:]
        let notReached = refresher.refresh(places, within: within, fresherThan: fresherThan) { results[$0] = $1 }
        return (results, standIn.calls.map { String($0.project.dropFirst(root.path.count + 1)) }, notReached)
    }
    let all = refreshAll([shop, broken, till, notes])
    expectEqual(all.results, ["work/shop": .ready, "work/broken": .failed("Failed to sync: disk is full"), "work/till": .ready, "home/notes": .ready], "each project's result comes back")
    expectEqual(status("work/broken")?.problem, "Failed to sync: disk is full", "what went wrong is kept with the project")
    expectEqual(all.ran, ["work/shop", "work/broken", "work/till", "home/notes"], "in the order they were given")
    expectEqual(all.notReached, [], "and all of them were reached")
    check(status("work/broken")?.state == .failed && status("home/notes")?.state == .ready, "one failure doesn't stop the rest")

    expectEqual(refreshAll([shop, till, notes], fresherThan: 600).ran, [], "a project refreshed in the last 10 minutes is skipped")
    try age(till, by: 660)
    expectEqual(refreshAll([shop, till, notes], fresherThan: 600).ran, ["work/till"], "and one refreshed before that isn't")
    expectEqual(refreshAll([broken], fresherThan: 600).ran, ["work/broken"], "nor is one that has never worked")

    try age(till, by: -3600)
    expectEqual(refreshAll([till], fresherThan: 600).ran, ["work/till"], "nor one with a date in the future, as after the Mac's clock was put right")

    // The combined index is made again after some updates of Graphitree.
    try combined.keepOnly(["work/shop"])
    let again = refreshAll([shop, notes, (project: "home/readme-only", folder: empty)], fresherThan: 600)
    expectEqual(again.ran, [], "a project that's missing from the combined index isn't refreshed for that")
    expectEqual(copied("home/notes"), ["findNote"], "but it's copied")
    expectEqual(status("home/readme-only")?.state, .noCode, "or known to have no code")

    try age(till, by: 660)
    let out = refreshAll([shop, till, notes, (project: "home/readme-only", folder: empty)], within: 0, fresherThan: 600)
    expectEqual(out.notReached, ["work/till"], "what time ran out for is named, and what's fresh enough isn't")
    expectEqual(out.ran, [], "and nothing more is started")
    standIn.slow[till.folder.path] = 15
    let cut = refreshAll([slow, till, notes], within: 10)
    expectEqual(cut.notReached, ["work/slow", "work/till"], "so is what was cut off")
    expectEqual(cut.results["work/slow"], .stillIndexing, "and its result says how")
    expectEqual(cut.results["home/notes"], .ready, "and the rest still get their turn")
    expectEqual(refreshAll([till], within: 60).notReached, [], "one that had the time it needs isn't")
    let neverIndexed = try project("work/never", holding: "pay")
    let short = refreshAll([neverIndexed, notes], within: 3)
    expectEqual(short.notReached, ["work/never"], "a first index isn't started with only seconds left")
    expectEqual(short.ran, ["home/notes"], "though an update is")
}

/// Results from more than one thread.
private final class Results: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [ProjectIndex.Refresh] = []
    var all: [ProjectIndex.Refresh] { lock.withLock { results } }
    func add(_ result: ProjectIndex.Refresh) { lock.withLock { results.append(result) } }
}
