import Foundation
import GRDB

// Checks for what the app does behind its screens: refreshing every project, noticing when
// something else wrote to the index, which folder it opens, leaving code out, and what it carries
// along after a move. Everything is made up. Called from main.swift.

func refreshRoundChecks() throws {
    let base = try checkFolder("round")
    defer { try? FileManager.default.removeItem(at: base) }
    let bench = try AnswerBench(base)
    var round = RefreshRound(source: bench.made.source, program: bench.standIn.program, cacheDirectory: bench.cache, locks: bench.locks)
    func states() throws -> [String: ProjectState] { Dictionary(uniqueKeysWithValues: try bench.combined().projectStatuses().map { ($0.project, $0.state) }) }

    // MARK: Every project

    var steps: [String] = []
    round.onStart = { steps.append("\($0) \($1)/\($2)") }
    round.onEach = { steps.append("\($0) \($1)") }
    try round.run()
    expectEqual(steps, ["home/notes 0/3", "home/notes noCode", "work/shop 1/3", "work/shop ready", "work/till 2/3", "work/till ready"], "every project is refreshed, one at a time, and each says how it went")
    expectEqual(try states(), ["home/notes": .noCode, "work/shop": .ready, "work/till": .ready], "into the combined index")
    check(!bench.standIn.calls.contains { $0.project.hasSuffix("home/old") }, "what's left out is never read")

    // Review focus: a project that fails doesn't stop the others.
    bench.standIn.fails[bench.made.at("work/shop")] = "disk full"
    try round.run()
    expectEqual(try states(), ["home/notes": .noCode, "work/shop": .failed, "work/till": .ready], "one that fails doesn't stop the rest")
    expectEqual(try bench.combined().searchItems("submitOrder", in: ["work/shop"]).count, 1, "and its last copy stays")
    bench.standIn.fails = [:]

    // MARK: One project

    steps = []
    bench.standIn.forget()
    try round.run("shop")
    expectEqual(steps, ["work/shop 0/1", "work/shop ready"], "one can be refreshed, by its last name")
    expectEqual(bench.standIn.calls.map(\.arguments.first), ["sync"], "which is an update")
    expectEqual(try states()["work/till"], .ready, "and the others stay")
    bench.standIn.forget()
    try round.run("work/shop", rebuild: true)
    expectEqual(bench.standIn.calls.map(\.arguments.first), ["init"], "or rebuilt from nothing")
    expectEqual(problem { try round.run("home/old") }, "home/old is left out of the index in Graphitree, so there's nothing to ask.", "one that's left out says so")
    expectEqual(problem { try round.run("nowhere") }, "There's no project called nowhere. list_folders shows the folders.", "and so does one that isn't there")

    // What `graphitree index` prints for each.
    let said: [(ProjectIndex.Refresh, String)] = [
        (.ready, "work/shop: up to date"), (.noCode, "work/shop: no code codegraph can read"), (.stillIndexing, "work/shop: being indexed by something else right now"),
        (.failed("disk full"), "work/shop: failed, disk full"), (.old(anOldDate, why: "disk full"), "work/shop: failed, disk full. What's there is from 2026-12-14"),
    ]
    for (result, line) in said { expectEqual(RefreshRound.line("work/shop", result), line, "a line says how it went") }

    // MARK: Decisions that match nothing

    // Build offers to remove these, so they mustn't be found while projects are still to be read.
    let gone = RuleSet(entries: [CurationEntry(id: "r1", at: "2026-12-14T09:20:00Z", op: CurationEntry.Op.hideNode, node: "work/shop|src/gone.ts|function|gone")])
    func matchesNothing(in cache: URL? = nil) throws -> Bool { try !bench.combined(in: cache).orphanedRules(gone).isEmpty }
    expectEqual(try matchesNothing(), true, "once every project has been read, a decision about something that's gone is found")
    let newCache = base.appendingPathComponent("new-cache")
    expectEqual(try matchesNothing(in: newCache), false, "an index that's made again, as after some updates, says nothing yet")
    var again = RefreshRound(source: bench.made.source, program: bench.standIn.program, cacheDirectory: newCache, locks: bench.locks)
    let halfway = again.stop
    again.onEach = { _, _ in halfway.now() }
    try again.run()
    expectEqual(try matchesNothing(in: newCache), false, "nor when the round was stopped")
    bench.standIn.fails[bench.made.at("work/shop")] = "disk full"
    try FileManager.default.removeItem(atPath: bench.made.at("work/shop/.graphitree"))
    again = RefreshRound(source: bench.made.source, program: bench.standIn.program, cacheDirectory: newCache, locks: bench.locks)
    try again.run()
    expectEqual(try matchesNothing(in: newCache), false, "nor when a project couldn't be read")
    bench.standIn.fails = [:]
    try again.run()
    expectEqual(try matchesNothing(in: newCache), true, "only once they all were")
    try bench.made.repo("work/new")
    bench.standIn.fails[bench.made.at("work/new")] = "disk full"
    try again.run()
    expectEqual(try matchesNothing(in: newCache), false, "and a project that's new, or was moved or put back, has to be read first")
    bench.standIn.fails = [:]
    try FileManager.default.removeItem(atPath: bench.made.at("work/new"))
    let another = base.appendingPathComponent("another-cache")
    again = RefreshRound(source: bench.made.source, program: bench.standIn.program, cacheDirectory: another, locks: bench.locks)
    try again.run("shop")
    expectEqual(try matchesNothing(in: another), false, "one project's refresh says nothing about the others")
    try LeftOut(lines: [.init(project: LeftOut.everyProject, pattern: "")]).save(to: bench.made.out)
    try again.run()
    expectEqual(try matchesNothing(in: another), false, "and with no project at all, nothing was read")
    try bench.made.leftOut.save(to: bench.made.out)

    // MARK: Stopping

    let stop = RefreshRound.Stop()
    round.stop = stop
    steps = []
    round.onEach = { project, _ in
        steps.append(project)
        stop.now()
    }
    try round.run()
    expectEqual(steps.filter { !$0.contains("/3") }, ["home/notes"], "stopping lets the project it's on finish, and starts no other")
    round.stop = RefreshRound.Stop()

    // MARK: Decisions made while it runs

    bench.standIn.code[bench.made.at("work/till")]?.items.append(("function", "countCoins", "src/drawer.ts", 20))
    round.onEach = { _, _ in }
    round.onStart = { project, _, _ in
        guard project == "work/shop", var log = try? CurationLog(url: bench.made.out.appendingPathComponent("curation.jsonl")) else { return }
        try? log.append(log.entries(for: [.hidePath(glob: "work/till/**", note: "till")]))
    }
    try round.run()
    expectEqual(try bench.combined().searchItems("countCoins", in: ["work/till"]).count, 0, "a decision made while it runs counts for the projects still to come")

    // MARK: Projects that are gone

    round.onStart = { _, _, _ in }
    try FileManager.default.removeItem(atPath: bench.made.at("work/till"))
    try round.run()
    expectEqual(try states().keys.sorted(), ["home/notes", "work/shop"], "a project that's gone leaves the index")
    let index = try bench.combined()
    let away = base.appendingPathComponent("away")
    try FileManager.default.moveItem(at: bench.made.root, to: away)
    check(problem { try round.run() } != nil, "when the projects' folder itself can't be read, that's a problem")
    expectEqual(try index.projectStatuses().map(\.project), ["home/notes", "work/shop"], "and nothing is taken out, because they may only be out of reach")
}

/// The app's window while the command or an AI tool refreshes projects.
func outsideChangeChecks() throws {
    let base = try checkFolder("outside")
    defer { try? FileManager.default.removeItem(at: base) }
    let bench = try AnswerBench(base)
    let round = RefreshRound(source: bench.made.source, program: bench.standIn.program, cacheDirectory: bench.cache, locks: bench.locks)
    try round.run()
    let workspace = try Workspace(source: bench.made.source, cacheDirectory: bench.cache)
    let first = try workspace.snapshot()
    expectEqual(try workspace.catchUp()?.isRedrawn, nil, "with nothing new, there's nothing to do")
    _ = try workspace.perform([.hidePath(glob: "work/shop/src/pay/**", note: "pay")])
    expectEqual(try workspace.catchUp()?.isRedrawn, nil, "its own decisions aren't news")

    bench.standIn.code[bench.made.at("work/till")]?.items.append(("function", "countCoins", "src/drawer.ts", 20))
    let tools = Answers(source: bench.made.source, cwd: bench.made.at("work/till"), program: bench.standIn.program, cacheDirectory: bench.cache, locks: bench.locks)
    _ = try tools.ask("coins", AskOptions())
    let changed = try workspace.catchUp()
    check(changed?.isRedrawn == true, "the app can tell when the command updated the index")
    expectEqual(changed?.snapshot.overview.nodes, first.overview.nodes + 1, "and shows what it found")
    expectEqual(changed?.snapshot.overview.hiddenNodes, 2, "with your decisions still in force")
    expectEqual(try workspace.catchUp()?.isRedrawn, nil, "once")

    _ = try tools.ask("coins", AskOptions())
    let dated = try workspace.catchUp()
    check(dated?.isRedrawn == false, "a refresh that found nothing new only moves its date, so the map isn't drawn again")
    check((dated?.snapshot.projects.first { $0.project == "work/till" }?.indexedAt ?? .distantPast) > (changed?.snapshot.projects.first { $0.project == "work/till" }?.indexedAt ?? .distantFuture), "which the app shows")
}

func openedFolderChecks() throws {
    let base = try checkFolder("opened")
    defer { try? FileManager.default.removeItem(at: base) }
    let manager = FileManager.default
    func root(_ name: String) throws -> URL {
        let url = base.appendingPathComponent(name, isDirectory: true)
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func old(in root: URL) throws -> URL {
        let url = root.appendingPathComponent("graphify-out", isDirectory: true)
        try manager.createDirectory(at: url, withIntermediateDirectories: true)
        try "{}".write(to: url.appendingPathComponent("playbook.json"), atomically: true, encoding: .utf8)
        return url
    }
    func opened(_ saved: [String: String], home: String) -> String { DataFolder.opened(saved: { saved[$0] }, home: home).path }
    let home = try root("home").path

    let work = try root("work")
    let before = try old(in: work)
    expectEqual(opened(["graphOutDirectory": before.path], home: home), before.path, "until it has moved, the app opens the folder 0.11 had open")
    let after = try DataFolder.create(in: work)
    expectEqual(opened(["graphOutDirectory": before.path], home: home), after.path, "after that, the new one beside it, whatever is saved")
    expectEqual(opened(["graphOutDirectory": before.path, "dataDirectory": "/nowhere/graphitree-data"], home: home), after.path, "also when the new setting's folder has gone")
    expectEqual(opened([:], home: home), home + "/Documents/GitHub/graphitree-data", "with nothing saved and nothing there, it's where Graphitree would make one")
    let usual = try old(in: try root("home/Documents/GitHub"))
    expectEqual(opened([:], home: home), usual.path, "or the old one, where there is one")

    // Review focus: a folder that isn't Graphitree's yet is never indexed on its own.
    check(!DataFolder.isThere(base.appendingPathComponent("nothing/graphitree-data")), "a folder that isn't there yet has nothing to refresh")
    check(DataFolder.isThere(after) && DataFolder.isThere(before), "one that is does, moved or not")
}

func leavingOutChecks() throws {
    let base = try checkFolder("leaving-out")
    defer { try? FileManager.default.removeItem(at: base) }
    let bench = try AnswerBench(base)
    try madeUpGit(URL(fileURLWithPath: bench.made.at("work/shop")), "init", "-q")
    let round = RefreshRound(source: bench.made.source, program: bench.standIn.program, cacheDirectory: bench.cache, locks: bench.locks)
    try round.run()
    let pay = LeftOut.Line(project: "work/shop", pattern: "/src/pay/")
    func files(_ project: String) -> [String] { (try? ProjectDatabase(folder: URL(fileURLWithPath: bench.made.at(project))).files()) ?? [] }

    expectEqual(LeftOut.line(for: "work/shop/src/pay/", in: bench.made.source), pay, "a finding's folder, as a line of the list")
    expectEqual(LeftOut.line(for: "work/shop/src/pay/checkout.ts", in: bench.made.source), .init(project: "work/shop", pattern: "/src/pay/checkout.ts"), "or its file")
    expectEqual(LeftOut.line(for: "work/shop/", in: bench.made.source), .init(project: "work/shop", pattern: ""), "or a whole project")

    expectEqual(try LeftOut.change(in: bench.made.source, adding: [pay]), ["work/shop"], "leaving something out says which projects to read again")
    try round.run("work/shop")
    expectEqual(files("work/shop"), ["src/cart/cart.ts"], "and codegraph then skips it")
    expectEqual(try LeftOut.now(for: bench.made.source).lines, bench.made.leftOut.lines + [pay], "the list says so, beside what was there")
    expectEqual(try LeftOut.change(in: bench.made.source, adding: [pay]), [], "twice is once")
    expectEqual(try LeftOut.change(in: bench.made.source, removing: [pay]), ["work/shop"], "putting it back")
    try round.run("work/shop")
    expectEqual(files("work/shop"), ["src/cart/cart.ts", "src/pay/checkout.ts"], "brings it back")
    expectEqual(try LeftOut.change(in: bench.made.source, adding: [.init(project: "*", pattern: "*.min.js")]), ["home/notes", "work/shop", "work/till"], "a line for every project is about every project")
    expectEqual(try LeftOut.change(in: bench.made.source, adding: [.init(project: "work", pattern: "")]), [], "a project that's left out has nothing to read again")

    // The list is graphify's until something changes it.
    let root = base.appendingPathComponent("old", isDirectory: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("work/app"), withIntermediateDirectories: true)
    let out = try DataFolder.create(in: root)
    try "work/app/dist/\n".write(to: root.appendingPathComponent(".graphifyignore"), atomically: true, encoding: .utf8)
    _ = try LeftOut.change(in: GraphSource(outDirectory: out), adding: [.init(project: "work/app", pattern: "/gen/")])
    expectEqual(LeftOut.load(from: out).lines.map(\.pattern), ["/dist/", "/gen/"], "the first change keeps what graphify's list had")

    // A repo with codegraph settings of its own, which Graphitree never changes.
    try #"{"exclude":[]}"#.write(toFile: bench.made.at("work/till") + "/codegraph.json", atomically: true, encoding: .utf8)
    expectEqual(LeftOut.hiddenOnly(["work/shop", "work/till"], in: bench.made.source), ["work/till"], "where a repo has its own settings, what you leave out is only hidden")
}

func afterMoveChecks() throws {
    let base = try checkFolder("after-move")
    defer { try? FileManager.default.removeItem(at: base) }
    let root = base.appendingPathComponent("repos"), old = root.appendingPathComponent("graphify-out"), new = root.appendingPathComponent("graphitree-data")
    let backups = base.appendingPathComponent("Backups"), chats = base.appendingPathComponent("Chats")
    let defaults = checkSuite("after-move")
    var settings = PlaybookBackupSettings(github: true, account: "someone", repoName: "playbook", remote: "https://example.com/playbook.git", lastBackup: anOldDate)
    PlaybookBackupStore.save(settings, for: old, defaults: defaults)
    ScheduledBackups.update(outDirectory: old, plans: [GraphPlan(id: "w", name: "Work", areaIDs: ["work"], backup: BackupPlan(destination: .local, when: .daily))], in: backups)
    ScheduledBackups.update(outDirectory: base.appendingPathComponent("other/graphitree-data"), plans: [GraphPlan(id: "o", name: "Other", areaIDs: [], backup: BackupPlan(destination: .local, when: .daily))], in: backups)
    ChatStore.save([ChatTurn(role: .user, text: "Which toast library?")], for: old, in: chats)

    SavedByFolder.carry(from: old, to: new, defaults: defaults, backups: backups, chats: chats)
    expectEqual(PlaybookBackupStore.load(for: new, defaults: defaults), settings, "after a move, the Playbook still backs up where it did")
    expectEqual(ScheduledBackups.load(in: backups), [base.path + "/other/graphitree-data", new.path].sorted(), "scheduled backups go on, for the new folder")
    expectEqual(ChatStore.load(for: new, in: chats).map(\.text), ["Which toast library?"], "and the Playbook's chat is still there")
    expectEqual(PlaybookBackupStore.load(for: old, defaults: defaults), settings, "the old settings stay, as the old folder does")

    settings.remote = "https://example.com/another.git"
    PlaybookBackupStore.save(settings, for: new, defaults: defaults)
    ChatStore.save([ChatTurn(role: .user, text: "A newer one")], for: new, in: chats)
    SavedByFolder.carry(from: old, to: new, defaults: defaults, backups: backups, chats: chats)
    expectEqual(PlaybookBackupStore.load(for: new, defaults: defaults).remote, "https://example.com/another.git", "a second time, what's newer isn't overwritten")
    expectEqual(ChatStore.load(for: new, in: chats).map(\.text), ["A newer one"], "nor is the chat")
    expectEqual(ScheduledBackups.load(in: backups).count, 2, "and nothing is listed twice")
}

/// The move as the app runs it: every project is indexed first, so that decisions have something
/// to be matched with.
func wholeMoveChecks() throws {
    let base = try checkFolder("whole-move")
    defer { try? FileManager.default.removeItem(at: base) }
    let manager = FileManager.default
    let bench = try AnswerBench(base)
    let root = bench.made.root, new = bench.made.out, old = root.appendingPathComponent("graphify-out", isDirectory: true)
    // The same folders, as graphify and 0.11 left them.
    try? manager.removeItem(at: old)
    try manager.moveItem(at: new, to: old)
    for name in ["graphitree.json", "left-out.json"] { try? manager.removeItem(at: old.appendingPathComponent(name)) }
    try "home/old/\n".write(to: root.appendingPathComponent(".graphifyignore"), atomically: true, encoding: .utf8)
    try #"{"nodes":[{"id":"pay_checkout_submitorder","label":"submitOrder()","source_file":"work/shop/src/pay/checkout.ts"}],"links":[]}"#
        .write(to: old.appendingPathComponent("graph.json"), atomically: true, encoding: .utf8)
    var log = try CurationLog(url: old.appendingPathComponent("curation.jsonl"))
    try log.append(log.entries(for: [.hideNode(id: "pay_checkout_submitorder", label: "submitOrder()")]))

    let defaults = checkSuite("whole-move"), backups = base.appendingPathComponent("Backups"), chats = base.appendingPathComponent("Chats")
    ChatStore.save([ChatTurn(role: .user, text: "Which toast library?")], for: old, in: chats)
    var round = RefreshRound(source: GraphSource(outDirectory: old), program: bench.standIn.program, cacheDirectory: bench.cache, locks: bench.locks)
    func move(_ round: RefreshRound, onStep: @escaping (DataMove.Step) -> Void = { _ in }) throws -> (folder: URL, report: DataMove.Report) {
        try DataMove.runWhole(from: old, round: round, now: anOldDate, defaults: defaults, backups: backups, chats: chats, onStep: onStep)
    }

    // Stopped while it indexes.
    round.stop.now()
    expectEqual(problem { try move(round) }, "Stopped. Nothing was moved, and your old folder is still in use.", "stopped while it indexes, nothing moves")
    check(!manager.fileExists(atPath: new.path), "and there's no new folder")

    round.stop = RefreshRound.Stop()
    var order: [String] = []
    round.onStart = { project, _, _ in order.append(project) }
    let moved = try move(round) { order.append("\($0)") }
    expectEqual(Array(order.prefix(4)), ["home/notes", "work/shop", "work/till", "copying"], "every project is indexed before anything is moved")
    check(!bench.standIn.calls.contains { $0.project.hasSuffix("home/old") }, "except what .graphifyignore left out, which is never read")
    expectEqual(moved.folder.path, new.path, "the new folder is beside the projects")
    expectEqual(moved.report.lost, [], "no decision is lost")
    let after = try Workspace(source: GraphSource(outDirectory: new), cacheDirectory: bench.cache)
    expectEqual(try after.snapshot().overview.hiddenNodes, 1, "and the one item that was hidden still is")
    expectEqual(ChatStore.load(for: new, in: chats).count, 1, "what the app keeps elsewhere comes along")

    // A project that can't be indexed holds nothing up.
    try manager.removeItem(at: new)
    bench.standIn.fails[bench.made.at("work/till")] = "disk full"
    round.onEach = { _, _ in }
    check(problem { try move(round) } == nil && DataFolder.isOne(new), "a project that can't be indexed doesn't stop the move")
}
