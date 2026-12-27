import Foundation

// Checks for Usage › Running: made-up session files held against a made-up process
// list, so nothing here depends on what runs on this Mac. The last part reads this process itself.
// Called from main.swift.

private let mb: UInt64 = 1_048_576

private func process(_ pid: pid_t, under parent: pid_t = 1, _ name: String, _ megabytes: UInt64, cpu: TimeInterval = 0,
                     started: String = "2026-11-17T09:30:05Z", from responsible: pid_t? = nil) -> ProcessReading {
    ProcessReading(pid: pid, parent: parent, responsible: responsible, name: name, started: utc(started), memory: megabytes * mb, cpu: cpu)
}

private func table(_ at: String, _ processes: [ProcessReading]) -> ProcessTable {
    ProcessTable(at: utc(at), processes: Dictionary(uniqueKeysWithValues: processes.map { ($0.pid, $0) }))
}

/// Writes made-up session files to a folder that's removed after.
private func withSessionFiles(_ files: [String: String], _ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-running-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for (name, text) in files { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
    try body(folder)
}

private let hostID = "local_0a1b2c3d-1111-4222-8333-444455556666"

func runningSessionsChecks() throws {
    // MARK: Which sessions are running

    let files = [
        "111.json": #"{"pid": 111, "sessionId": "aaaa-1", "hostSessionId": "\#(hostID)", "name": "Kiln glaze chart", "cwd": "/Users/sam/Code/kiln", "status": "busy", "procStart": "Tue Nov 17 09:30:05 2026", "bridgeSessionId": "session_1"}"#,
        "121.json": #"{"pid": 121, "sessionId": "bbbb-2", "name": "Shop stock list", "cwd": "/Users/sam/Code/shop", "status": "idle", "procStart": "Tue Nov 17 09:30:05 2026", "bridgeSessionId": null}"#,
        "131.json": #"{"pid": 131, "sessionId": "cccc-3", "name": "Closed", "procStart": "Tue Nov 17 09:30:05 2026"}"#,
        "141.json": #"{"pid": 141, "sessionId": "dddd-4", "name": "Number used again", "procStart": "Tue Nov 17 09:30:05 2026"}"#,
        "142.json": #"{"pid": 142, "sessionId": "dddd-5", "name": "Start time in another shape", "procStart": "Tue Nov 17 17:30:05 2026"}"#,
        "143.json": #"{"pid": 143, "sessionId": "dddd-6", "name": "Number used again within a minute", "procStart": "Tue Nov 17 09:30:05 2026"}"#,
        "151.json": #"{"pid": 151, "procStart": "Tue Dec  1 08:00:00 2026"}"#,
        "161.json": #"{"pid": 161, "sessionId": "eeee-5", "name": "No start time"}"#,
        "171.json": "{not json",
        "181.json": "{not json, and its process is gone",
        // A private file that would pass for a session, if it were ever read.
        "1910.key": #"{"pid": 191, "sessionId": "ffff-6", "name": "Private", "procStart": "Tue Nov 17 09:30:05 2026"}"#,
        "notes.json": #"{"pid": 191, "sessionId": "gggg-7", "name": "Not named after a process", "procStart": "Tue Nov 17 09:30:05 2026"}"#,
    ]
    let alive = table("2026-12-01T12:00:00Z", [
        process(111, "claude", 120), process(121, "claude", 130),
        process(141, "Notes", 90, started: "2026-11-30T10:00:00Z"), process(142, "claude", 90),
        process(143, "Notes", 90, started: "2026-11-17T09:31:05Z"),
        process(151, "claude", 110, started: "2026-12-01T08:00:00Z"),
        process(161, "claude", 100), process(171, "claude", 100), process(191, "claude", 100),
    ])
    try withSessionFiles(files) { folder in
        let now = RunningSessions.now(folder: folder, apps: [], table: alive, before: nil)
        expectEqual(now?.sessions.map(\.id), [121, 111, 151], "running: sessions whose process is alive and started when the file says, most memory first")
        let busy = now?.sessions.first { $0.id == 111 }
        expectEqual(busy?.title, "Kiln glaze chart", "running: the title is read")
        expectEqual(busy?.folder, "/Users/sam/Code/kiln", "running: the folder is read")
        expectEqual(busy?.state, .busy, "running: a busy session says so")
        expectEqual(busy?.sessionID, "aaaa-1", "running: Claude Code's own ID is kept, for tokens and cost")
        expectEqual(busy?.remoteControl, true, "running: Remote Control is on with a bridge")
        expectEqual(busy?.link?.absoluteString, "claude://claude.ai/epitaxy/\(hostID)", "running: the link opens that session")

        let idle = now?.sessions.first { $0.id == 121 }
        expectEqual(idle?.state, .idle, "running: an idle session says so")
        expectEqual(idle?.remoteControl, false, "running: Remote Control isn't on with an empty bridge")
        check(idle != nil && idle?.link == nil, "running: a session the Claude app didn't start has no link")

        let bare = now?.sessions.first { $0.id == 151 }
        check(bare != nil && bare?.title == nil && bare?.folder == nil && bare?.state == nil && bare?.sessionID == nil && bare?.link == nil && bare?.remoteControl == false,
              "running: a file with only a process and its start time is listed, with nothing made up")

        expectEqual(now?.unread, 3, "running: live sessions whose file can't be read or checked are counted, not listed")
    }
    try withSessionFiles([:]) { folder in
        check(RunningSessions.now(folder: folder, apps: [], table: alive, before: nil)?.sessions.isEmpty == true, "running: an empty folder means no sessions")
        check(RunningSessions.now(folder: folder.appendingPathComponent("gone"), apps: [111], table: alive, before: nil) == nil, "running: without Claude's folder there's nothing to show")
    }

    // MARK: The link

    for bad in ["local_../../settings", "local_", "aaaa-1", hostID + "?x=1", hostID + "\n", ""] {
        check(RunningSessions.link(hostSessionID: bad) == nil, "running: \(bad.debugDescription) makes no link")
    }

    // MARK: Whose process is whose

    // The Claude app (100) runs one session (111) through a launcher; another (121) runs in a
    // terminal and its shell started a third (124).
    let grouped = [
        "111.json": #"{"pid": 111, "sessionId": "aaaa-1", "procStart": "Tue Nov 17 09:30:05 2026"}"#,
        "121.json": #"{"pid": 121, "sessionId": "bbbb-2", "procStart": "Tue Nov 17 09:30:05 2026"}"#,
        "124.json": #"{"pid": 124, "sessionId": "cccc-3", "procStart": "Tue Nov 17 09:30:05 2026"}"#,
    ]
    let before = table("2026-12-01T12:00:00Z", [
        process(100, "Claude", 500, cpu: 50), process(101, under: 100, "Claude Helper", 200, cpu: 100), process(110, under: 100, "disclaimer", 1),
        process(111, under: 110, "claude", 120, cpu: 10), process(112, under: 111, "node", 60, cpu: 5),
        process(120, "zsh", 3), process(121, under: 120, "claude", 130, cpu: 7), process(123, under: 121, "zsh", 2), process(124, under: 123, "claude", 110, cpu: 1),
        process(200, "Safari", 900, cpu: 1),
    ])
    let after = table("2026-12-01T12:00:04Z", [
        process(100, "Claude", 500, cpu: 52),
        // 101 ended, and its number went to a new helper that has used a second so far.
        process(101, under: 100, "Claude Helper", 200, cpu: 1, started: "2026-12-01T12:00:02Z"), process(110, under: 100, "disclaimer", 1),
        process(111, under: 110, "claude", 120, cpu: 11), process(112, under: 111, "node", 60, cpu: 5),
        process(113, under: 112, "node", 40, cpu: 2, started: "2026-12-01T12:00:01Z"),
        process(120, "zsh", 3), process(121, under: 120, "claude", 130, cpu: 7), process(123, under: 121, "zsh", 2), process(124, under: 123, "claude", 110, cpu: 1.4),
        process(200, "Safari", 900, cpu: 5),
    ])
    try withSessionFiles(grouped) { folder in
        let now = RunningSessions.now(folder: folder, apps: [100], table: after, before: before)
        expectEqual(now?.sessions.map(\.id), [111, 121, 124], "running: the sessions, most memory first, helpers counted")
        let app = now?.sessions.first
        expectEqual(app?.load.memory, 220 * mb, "running: a session's memory is its own and its helpers', to any depth")
        expectEqual(app?.load.count, 3, "running: its processes are counted")
        expectEqual(app?.load.processor, 75, "running: its processor is a share of one core, with a helper that started since")
        expectEqual(app?.load.parts.map(\.name), ["claude", "node"], "running: the breakdown starts with the session itself, then its helpers")
        expectEqual(app?.load.parts.map(\.count), [1, 2], "running: helpers with one name share a line")
        expectEqual(app?.load.parts.map(\.memory), [120 * mb, 100 * mb], "running: the breakdown says what each takes")
        expectEqual(app?.load.parts.map(\.processor), [25, 50], "running: the breakdown says how busy each is")
        expectEqual(now?.sessions[1].load.memory, 132 * mb, "running: a session another one started isn't counted in it")
        expectEqual(now?.sessions[2].load.count, 1, "running: the session it started has its own row")
        expectEqual(now?.app?.memory, 701 * mb, "running: the Claude app's row leaves its sessions out")
        expectEqual(now?.app?.count, 3, "running: the Claude app's processes are counted")
        expectEqual(now?.app?.processor, 75, "running: a number used again isn't measured against the process that had it")
        expectEqual(now?.memory, 1163 * mb, "running: the total is every row's memory")
        expectEqual(now?.count, 9, "running: the total counts every row's processes")
        expectEqual(now?.processor.map { Int($0.rounded()) }, 160, "running: the total is every row's processor")

        expectEqual(now?.sessions(inOrder: nil).map(\.id), [111, 121, 124], "running: most memory first, unless an order is held")
        expectEqual(now?.sessions(inOrder: [124, 99, 111]).map(\.id), [124, 111, 121], "running: a held order stays, without a session that ended and with a new one last")

        let first = RunningSessions.now(folder: folder, apps: [100], table: before, before: nil)
        check(first?.sessions.first != nil && first?.sessions.allSatisfy { $0.load.processor == nil && $0.load.parts.allSatisfy { $0.processor == nil } } == true && first?.processor == nil,
              "running: one reading can't say how busy anything is, so nothing says 0%")
        expectEqual(first?.memory, 1123 * mb, "running: one reading is enough for memory")

        let closed = RunningSessions.now(folder: folder, apps: [], table: after, before: before)
        check(closed != nil && closed?.app == nil, "running: no row for the Claude app when it's closed")
        let quit = RunningSessions.now(folder: folder, apps: [999], table: after, before: before)
        check(quit != nil && quit?.app == nil, "running: no row for a Claude app that quit just before the reading")
        expectEqual(after.processor(of: process(300, "node", 1, cpu: 500), since: before), 0, "running: an old process the earlier reading missed isn't given all its time at once")

        // A shell that ended leaves what it started under launchd (1). macOS still knows whose it was.
        let loose = table("2026-12-01T12:00:04Z", Array(after.processes.values) + [
            process(130, "grep", 2_000, cpu: 9, started: "2026-12-01T11:00:00Z", from: 111),
            process(131, "sh", 1, started: "2026-12-01T11:00:00Z", from: 111), process(132, under: 131, "grep", 1_000, started: "2026-12-01T11:00:00Z", from: 111),
            process(133, "SandboxHelper", 4, started: "2026-12-01T11:00:00Z", from: 100),
            // Named after numbers that a session and a helper have now, but hadn't when these started.
            process(134, "backupd", 700, started: "2026-11-01T00:00:00Z", from: 121), process(137, "mdworker", 50, started: "2026-12-01T11:00:00Z", from: 113),
            process(135, "Finder", 300, from: 135), process(136, "cfprefsd", 5, from: 777),
        ])
        let whole = RunningSessions.now(folder: folder, apps: [100], table: loose, before: nil)
        expectEqual(whole?.sessions.first { $0.id == 111 }?.load.memory, 3_221 * mb, "running: a helper whose parent ended still counts for its session")
        expectEqual(whole?.sessions.first { $0.id == 111 }?.load.count, 6, "running: and so does what's under it, once")
        expectEqual(whole?.app?.memory, 705 * mb, "running: the Claude app keeps its loose helpers too")
        expectEqual(whole?.sessions.first { $0.id == 121 }?.load.memory, 132 * mb, "running: a process older than the session it's named after isn't its")
        expectEqual(whole?.count, 13, "running: what belongs to neither stays out of the total")
    }

    try runningSessionsRandomChecks()

    // MARK: Tokens and cost

    func call(_ session: String, _ input: Int, _ output: Int, cost: Double?) -> TokenSample {
        TokenSample(id: UUID().uuidString, ts: utc("2026-11-17T10:00:00Z"), model: cost == nil ? "Unknown 1" : "Opus 5.5", input: input, output: output,
                    cacheRead: 1_000, cacheWrite: 0, cacheWrite1h: 0, thinking: 0, sessionID: session, project: "/Users/sam/Code/kiln", app: "claude-desktop",
                    effort: nil, isSidechain: false, agent: nil, error: nil, durationMs: nil, cost: cost)
    }
    let spent = RunningSessions.spent([call("aaaa-1", 10, 5, cost: 0.5), call("other", 900, 900, cost: 9), call("aaaa-1", 20, 5, cost: 0.25), call("bbbb-2", 7, 1, cost: nil)],
                                      by: ["aaaa-1", "bbbb-2", "cccc-3"])
    expectEqual(spent["aaaa-1"], SessionSpend(tokens: 40, cost: 0.75, unpriced: 0), "running: a session's tokens are in and out, as the Sessions page counts them")
    expectEqual(spent["bbbb-2"]?.unpriced, 1, "running: calls without a price are counted")
    check(spent["cccc-3"] == nil && spent["other"] == nil, "running: a session with no calls has none, and others are left out")

    // MARK: This Mac's own processes

    var work = 0.0
    for step in 0..<3_000_000 { work += Double(step).squareRoot() }
    let mine = ProcessTable.read().processes[getpid()]
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    let used = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    var info = task_vm_info_data_t()
    var size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size) } }
    expectEqual(mine?.parent, getppid(), "running: a process's parent is read")
    check((mine?.responsible ?? 0) > 0, "running: macOS says which process this one is there for")
    check(work > 0 && abs((mine?.cpu ?? 0) - used) < 0.1 + used * 0.05, "running: a process's CPU time agrees with getrusage")
    check(abs(Double(mine?.memory ?? 0) - Double(info.phys_footprint)) < Double(info.phys_footprint) * 0.2, "running: a process's memory agrees with its footprint")
    check(mine.map { $0.started < Date() && $0.started > Date().addingTimeInterval(-3600) } == true, "running: a process's start time is read")
}

/// Made-up process trees from a fixed seed, with sessions at random places in them. Each process
/// belongs to the nearest session or app above it, found here by going down from each owner.
private func runningSessionsRandomChecks() throws {
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return state ^ (state >> 29) }
    }
    var random = Seeded(state: 28)
    var wrong = 0
    for _ in 0..<60 {
        let count = Int.random(in: 5...60, using: &random)
        let all = (1...count).map { n in process(pid_t(n + 1000), under: n == 1 ? 1 : pid_t(Int.random(in: 1000..<(n + 1000), using: &random)), "p\(n % 4)", UInt64.random(in: 1...50, using: &random)) }
        let owners = Set(all.map(\.pid).shuffled(using: &random).prefix(Int.random(in: 1...5, using: &random)))
        let app = owners.min()!
        var children: [pid_t: [ProcessReading]] = [:]
        for one in all { children[one.parent, default: []].append(one) }
        func below(_ pid: pid_t) -> UInt64 { (children[pid] ?? []).filter { !owners.contains($0.pid) }.reduce(0) { $0 + $1.memory + below($1.pid) } }
        let expected = Dictionary(uniqueKeysWithValues: owners.map { owner in (owner, all.first { $0.pid == owner }!.memory + below(owner)) })
        let files = Dictionary(uniqueKeysWithValues: owners.filter { $0 != app }.map { ("\($0).json", #"{"pid": \#($0), "procStart": "Tue Nov 17 09:30:05 2026"}"#) })
        try withSessionFiles(files) { folder in
            let now = RunningSessions.now(folder: folder, apps: [app], table: table("2026-12-01T12:00:00Z", all), before: nil)
            var got = Dictionary(uniqueKeysWithValues: (now?.sessions ?? []).map { ($0.id, $0.load.memory) })
            got[app] = now?.app?.memory
            let whole = (now?.sessions.map(\.load) ?? []) + [now?.app].compactMap { $0 }
            if got != expected || whole.contains(where: { $0.parts.reduce(0) { $0 + $1.memory } != $0.memory || $0.parts.reduce(0) { $0 + $1.count } != $0.count }) { wrong += 1 }
        }
    }
    expectEqual(wrong, 0, "running: in 60 made-up trees every process counts once, for the nearest session or app above it")
}

func runningFiguresChecks() {
    let mb: UInt64 = 1_048_576
    expectEqual(RunningFigures.memory(215 * mb), "215 MB", "running: memory under a gigabyte is in MB")
    expectEqual(RunningFigures.memory(1_731 * mb), "1.69 GB", "running: and over it in GB, in 1,024s as top counts")
    expectEqual(RunningFigures.memory(24_576 * mb), "24 GB", "running: a whole number of them has no decimals")
    expectEqual(RunningFigures.percent(0.52), "0.5%", "running: a small share keeps a decimal")
    expectEqual(RunningFigures.percent(9.96), "10%", "running: and never reads 10.0%")
    expectEqual(RunningFigures.percent(nil), "–", "running: no share before the second reading")

    func load(_ megabytes: UInt64) -> ProcessLoad {
        let one = process(9, "claude", megabytes)
        return ProcessLoad([one], main: [9], table: table("2026-12-01T12:00:00Z", [one]), before: nil)
    }
    func now(_ sessions: Int, app: Bool, unread: Int = 0) -> RunningNow {
        RunningNow(sessions: (0..<sessions).map { RunningSession(id: pid_t(10 + $0), sessionID: nil, title: nil, folder: nil, state: nil, remoteControl: false, link: nil, load: load(512)) },
                   app: app ? load(1_024) : nil, unread: unread)
    }
    expectEqual(RunningFigures.summary(now(3, app: true)), "3 sessions · 2.50 GB", "running: the menu says how many sessions and what Claude takes in all")
    expectEqual(RunningFigures.summary(now(1, app: false)), "1 session · 512 MB", "running: one session is one")
    expectEqual(RunningFigures.summary(now(0, app: true)), "Only the app · 1 GB", "running: the Claude app alone is named")
    expectEqual(RunningFigures.summary(now(0, app: false)), "Nothing running", "running: and nothing is nothing")
    expectEqual(RunningFigures.summary(now(0, app: false, unread: 2)), "Couldn't be read", "running: sessions it can't read aren't nothing")
    expectEqual(RunningFigures.summary(now(0, app: true, unread: 2)), "2 sessions · 1 GB", "running: nor is it only the app that runs when they're there")
    expectEqual(RunningFigures.summary(now(1, app: true, unread: 3)), "4 sessions · 1.50 GB", "running: the menu counts the ones it can't read too")
}
