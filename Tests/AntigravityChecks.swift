import Foundation

// Checks for reading Antigravity's limits from agy, the Antigravity CLI. The answers follow the
// messages agy's own program describes (`exa.language_server_pb.GetUserQuotaSummaryResponse`, which
// wraps `google.internal.cloud.code.v1internal.RetrieveUserQuotaSummaryResponse`), in the JSON a
// Connect server writes. The daemon files follow the one agy writes in
// `~/.gemini/antigravity-cli/daemon`. Every pid, port, pass, group and figure here is made up.
// Nothing reads the real ~/.gemini or reaches the network: the process check and the request are
// fakes. Called from main.swift.

func antigravityChecks() throws {
    let now = utc("2026-12-19T12:00:00Z")
    let reset = utc("2026-12-22T00:00:00Z")

    // MARK: The answer into bars

    let answer = Data(#"""
    {"summary":{"response":{
      "groups":[
        {"displayName":"Gemini Models","description":"Models in this group share a weekly limit.",
         "buckets":[{"bucketId":"gemini-weekly","displayName":"Weekly Limit","window":"weekly",
                     "remainingFraction":0.25,"resetTime":"2026-12-22T00:00:00Z"}]},
        {"displayName":"Claude Models",
         "buckets":[{"bucketId":"claude-weekly","displayName":"Weekly Limit","window":"weekly",
                     "remainingFraction":1,"resetTime":"2026-12-22T00:00:00.123456789Z"},
                    {"bucketId":"claude-daily","window":"daily","remainingFraction":0.5,"disabled":true}]}
      ],
      "buckets":[{"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.25}],
      "description":"Within each group, models share a weekly limit."
    },"fromBusinessAiCode":false}}
    """#.utf8)
    let reading = try AntigravityUsage.reading(summary: answer, at: now).get()
    expectEqual(reading.windows.map(\.id), ["gemini-weekly", "claude-weekly"],
                "a bar per bucket, groups in agy's order; a disabled bucket and a group's bucket repeated outside it are left out")
    expectEqual(reading.windows.first, LimitWindow(id: "gemini-weekly", title: "Gemini Models · weekly", utilization: 75,
                                                   resetsAt: reset, span: 604800),
                "titled from its group and window, a quarter left is 75% used, resetting weekly")
    expectEqual(reading.windows.last?.utilization, 0, "all of it left is 0% used")
    expectEqual(reading.windows.last?.resetsAt, reset, "a reset time with nanoseconds is read to the second")
    expectEqual(reading.fetchedAt, now, "as of now")

    func one(_ bucket: String, group: String? = "Gemini Models") throws -> LimitWindow? {
        let body = group.map { #"{"summary":{"response":{"groups":[{"displayName":"\#($0)","buckets":[\#(bucket)]}]}}}"# }
            ?? #"{"summary":{"response":{"buckets":[\#(bucket)]}}}"#
        return try AntigravityUsage.reading(summary: Data(body.utf8), at: now).get().windows.first
    }
    expectEqual(try one(#"{"bucketId":"b","window":"weekly","remainingFraction":0}"#)?.utilization, 100,
                "none left is 100% used: a figure inside a oneof is written even when it's 0")
    let known = #"{"bucketId":"k","window":"daily","remainingFraction":0.5}"#
    let unknown = try one(#"{"bucketId":"b","window":"weekly","resetTime":"2026-12-22T00:00:00Z"},"# + known)
    check(unknown != nil && unknown?.utilization == nil,
          "a bucket with no remaining figure, beside one with a figure, gets a bar with no percent, neither 0% nor 100%")
    let amount = try one(#"{"bucketId":"b","window":"weekly","remainingAmount":"12"}"#)
    check(amount?.utilization == nil && amount?.detail == "12 left",
          "a count left with no fraction says how many are left, without a percent")
    expectEqual(AntigravityUsage.reading(summary: Data(#"{"summary":{"response":{"buckets":[{"bucketId":"a","window":"weekly","remaining":0.5},{"bucketId":"b","window":"daily","left":"3"}]}}}"#.utf8), at: now),
                .failure(.unreadable),
                "when no bucket has a figure, the figure has moved to a name Graphitree doesn't know: the older reading stays, rather than bars that say nothing")
    for (left, used) in [(0.8, 20.0), (0.34, 66), (0.55, 45), (0.67, 33), (0.93, 7), (0.999, 0.1), (0.35000002, 65), (0.12345, 87.655)] {
        expectEqual(try one(#"{"bucketId":"b","window":"weekly","remainingFraction":\#(left)}"#)?.utilization, used,
                    "\(left) left is \(used)% used, not a hair under it")
    }
    let unnamed = try AntigravityUsage.reading(summary: Data(#"{"summary":{"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"w","displayName":"Weekly Limit","remainingFraction":0.5},{"bucketId":"f","displayName":"Five-hour Limit","remainingFraction":0.5}]}]}}}"#.utf8), at: now).get()
    expectEqual(unnamed.windows.map(\.title), ["Gemini Models · Weekly Limit", "Gemini Models · Five-hour Limit"],
                "a group's buckets without a window are told apart by their own names")
    expectEqual(try one(#"{"window":"weekly","remainingFraction":0.5}"#)?.id, "Gemini Models/weekly",
                "a bucket without an id is known by its group and window, so it stays the same bar between readings")
    expectEqual(try one(#"{"bucketId":"b","displayName":"Five-hour limit","window":"5h","remainingFraction":0.5}"#, group: nil)?.title,
                "Five-hour limit · 5-hour", "a bucket outside any group is titled by its own name and window")
    expectEqual(try one(#"{"bucketId":"b","remainingFraction":0.5}"#, group: nil)?.title, "Antigravity",
                "with no group, name or window, it's simply Antigravity's")
    expectEqual(try one(#"{"bucketId":"b","remainingFraction":1.5}"#)?.utilization, 0, "more than all left still reads 0% used")

    expectEqual(AntigravityUsage.reading(summary: Data(#"{"summary":{"response":{}}}"#.utf8), at: now),
                .failure(.noLimits(AntigravityUsage.Says.noBuckets)), "an answer with no buckets has no limits to show")
    expectEqual(AntigravityUsage.reading(summary: Data(#"{"summary":{"response":{"groups":[{"displayName":"Gemini Models","buckets":[{"bucketId":"b","disabled":true,"remainingFraction":1}]}]}}}"#.utf8), at: now),
                .failure(.noLimits(AntigravityUsage.Says.noBuckets)), "nor does one whose only bucket is disabled")
    expectEqual(AntigravityUsage.reading(summary: Data(#"{"summary":{}}"#.utf8), at: now), .failure(.unreadable),
                "a summary without its response is a shape Graphitree doesn't know, not a plan without limits, so the older reading stays")
    expectEqual(AntigravityUsage.reading(summary: Data(#"{"summary":{"answer":{"buckets":[]}}}"#.utf8), at: now), .failure(.unreadable),
                "and so is a response under another name")
    expectEqual(AntigravityUsage.reading(summary: Data("{}".utf8), at: now), .failure(.unreadable),
                "an answer without a summary is in a shape Graphitree doesn't know, so the older reading stays")
    expectEqual(AntigravityUsage.reading(summary: Data("[1]".utf8), at: now), .failure(.unreadable), "nor is a list")
    expectEqual(AntigravityUsage.reading(summary: Data("not json".utf8), at: now), .failure(.unreadable), "nor text")

    // MARK: Windows

    /// A bucket's title and length, from its window as agy writes it.
    func window(_ text: String?) throws -> String {
        let field = text.map { #","window":"\#($0)""# } ?? ""
        let found = try one(#"{"bucketId":"b","remainingFraction":0.5\#(field)}"#)
        return "\(found?.title ?? "-") \(found?.span.map { String(Int($0)) } ?? "-")"
    }
    for text in ["weekly", "WEEKLY", "QUOTA_WINDOW_WEEKLY", "week", "7d", "168h", "604800s", "1w"] {
        expectEqual(try window(text), "Gemini Models · weekly 604800", "\(text) is a week")
    }
    for text in ["daily", "DAY", "24h", "86400s", "1d"] {
        expectEqual(try window(text), "Gemini Models · daily 86400", "\(text) is a day")
    }
    expectEqual(try window("5h"), "Gemini Models · 5-hour 18000", "5h is five hours")
    expectEqual(try window("18000s"), "Gemini Models · 5-hour 18000", "and so are 18000 seconds")
    expectEqual(try window("3d"), "Gemini Models · 3-day 259200", "a number of days is that many days")
    expectEqual(try window("monthly"), "Gemini Models · monthly -", "a month has no fixed length, so no pace")
    expectEqual(try window("rolling"), "Gemini Models · rolling -", "a window Graphitree doesn't know keeps its own word")
    expectEqual(try window("infs"), "Gemini Models · infs -", "and odd text never becomes a length")
    expectEqual(try window(""), "Gemini Models -", "an empty window is no window")
    expectEqual(try window(nil), "Gemini Models -", "and so is none")

    let status = Data(#"""
    {"userStatus":{"name":"Sample Person","email":"someone@example.com",
      "userTier":{"id":"sample-tier","name":"Starter Sample","description":"A made-up tier."},
      "planStatus":{"planInfo":{"planName":"Other Sample"}}}}
    """#.utf8)

    // MARK: Finding agy

    let files = FileManager.default
    let home = files.temporaryDirectory.appendingPathComponent("graphitree-antigravity-\(UUID().uuidString)")
    defer { try? files.removeItem(at: home) }
    expectEqual(AntigravityUsage.daemonFolders(home: home.path).map(\.path),
                [home.path + "/.gemini/antigravity-cli/daemon", home.path + "/.gemini/antigravity/daemon"],
                "agy's daemon folder first, then the Antigravity app's")
    check(AntigravityUsage.processIsAlive(getpid()), "this process is alive")
    check(!AntigravityUsage.processIsAlive(1), "another user's process isn't taken as agy, which runs as you: launchd is root's")
    check(!AntigravityUsage.processIsAlive(0) && !AntigravityUsage.processIsAlive(-1),
          "pid 0 and below name no one process, so they're never taken as agy")

    let cli = home.appendingPathComponent(".gemini/antigravity-cli/daemon")
    let app = home.appendingPathComponent(".gemini/antigravity/daemon")
    func daemon(_ folder: URL, _ name: String, pid: Int, port: Int, pass: String = "made-up-pass-0001",
                modified: Date = utc("2026-12-19T11:00:00Z"), body: String? = nil) throws {
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        let text = body ?? #"{"pid":\#(pid),"httpsPort":0,"httpPort":\#(port),"lsVersion":"0.0.1","csrfToken":"\#(pass)","subclientType":"cli"}"#
        try text.write(to: file, atomically: true, encoding: .utf8)
        try files.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
    }
    let alive: Set<Int32> = [4242, 4343, 4444]

    let none = AntigravityRecorder()
    expectEqual(awaitAntigravity { await AntigravityUsage.limits(home: home.path, now: now, isAlive: { alive.contains($0) }, send: none.send) },
                .failure(.notRunning(AntigravityUsage.Says.notRunning)), "with no daemon file, agy isn't running")
    expectEqual(none.requests.count, 0, "and nothing is asked")

    try daemon(cli, "cli_50100.json", pid: 9999, port: 50100)
    try daemon(cli, "cli_50101.json", pid: 4242, port: 50101, body: "not json")
    try daemon(cli, "cli_50102.json", pid: 4242, port: 0)
    try daemon(cli, "cli_50103.json", pid: 4242, port: 50103, pass: "")
    try daemon(cli, "notes.txt", pid: 4242, port: 50104)
    let dead = AntigravityRecorder()
    expectEqual(awaitAntigravity { await AntigravityUsage.limits(home: home.path, now: now, isAlive: { alive.contains($0) }, send: dead.send) },
                .failure(.notRunning(AntigravityUsage.Says.notRunning)),
                "a file left by an agy that quit, or one that isn't agy's shape, counts as no agy")
    expectEqual(dead.requests.count, 0, "and nothing is sent to its port, which another program may hold now")

    try daemon(app, "app_50200.json", pid: 4343, port: 50200, pass: "made-up-pass-0002")
    let fromApp = AntigravityRecorder(answers: [(answer, 200)])
    _ = awaitAntigravity { await AntigravityUsage.limits(home: home.path, now: now, isAlive: { alive.contains($0) }, send: fromApp.send) }
    expectEqual(fromApp.requests.first?.url?.port, 50200, "the Antigravity app's file is read the same way")

    try daemon(cli, "cli_50300.json", pid: 4444, port: 50300, pass: "made-up-pass-0003", modified: utc("2026-12-19T11:30:00Z"))
    let asked = AntigravityRecorder(answers: [(answer, 200), (status, 200)])
    let result = awaitAntigravity { await AntigravityUsage.limits(home: home.path, now: now, isAlive: { alive.contains($0) }, send: asked.send) }
    let request = asked.requests.first
    expectEqual(request?.url?.absoluteString, "http://localhost:50300/exa.language_server_pb.LanguageServerService/GetUserQuotaSummary",
                "of two live files, the newest is asked, on this Mac at its port")
    expectEqual(request?.httpMethod, "POST", "as a POST")
    expectEqual(request?.httpBody.map { String(decoding: $0, as: UTF8.self) }, "{}", "with an empty request")
    expectEqual(request?.value(forHTTPHeaderField: "Content-Type"), "application/json", "in JSON")
    expectEqual(request?.value(forHTTPHeaderField: "Connect-Protocol-Version"), "1", "as a Connect call")
    expectEqual(request?.value(forHTTPHeaderField: "x-codeium-csrf-token"), "made-up-pass-0003", "carrying that file's pass")
    expectEqual(request?.value(forHTTPHeaderField: "x-antigravity-csrf-token"), "made-up-pass-0003", "under both names agy knows")
    expectEqual(request?.timeoutInterval, 5, "giving up after five seconds")
    expectEqual(asked.requests.map { $0.url?.lastPathComponent }, ["GetUserQuotaSummary", "GetUserStatus"],
                "then agy's user status, for the plan's name")
    expectEqual(asked.requests.last?.url?.port, 50300, "from the same agy")
    expectEqual(result.map(\.windows.count), .success(2), "the answer's two bars")
    expectEqual(result.map(\.plan), .success("Starter Sample"), "with the plan's name")

    func limits(_ answers: [(Data, Int)] = [], failure: Error? = nil) -> (Result<LimitReading, LimitProblem>, Int) {
        let recorder = AntigravityRecorder(answers: answers, failure: failure)
        let result = awaitAntigravity { await AntigravityUsage.limits(home: home.path, now: now, isAlive: { alive.contains($0) }, send: recorder.send) }
        return (result, recorder.requests.count)
    }
    expectEqual(limits([(Data(), 401)]).0, .failure(.notRunning(AntigravityUsage.Says.turnedDown)), "a 401 is agy turning the pass down")
    expectEqual(limits([(Data(), 403)]).0, .failure(.notRunning(AntigravityUsage.Says.turnedDown)), "and so is a 403")
    expectEqual(limits([(Data(), 500)]).0, .failure(.http(500)), "another failure says its status")
    expectEqual(limits(failure: URLError(.timedOut)).0, .failure(.notRunning(AntigravityUsage.Says.notAnswering)),
                "agy taking longer than five seconds is agy not answering, not this Mac being offline")
    expectEqual(limits(failure: URLError(.cannotConnectToHost)).0, .failure(.notRunning(AntigravityUsage.Says.notRunning)),
                "a closed port is agy that just quit")
    let noStatus = limits([(answer, 200), (Data(), 500)])
    expectEqual(noStatus.0.map(\.plan), .success(nil), "without the user status, the bars still show, without a plan's name")
    expectEqual(noStatus.0.map(\.windows.count), .success(2), "with both bars")
    let empty = limits([(Data(#"{"summary":{"response":{}}}"#.utf8), 200)])
    expectEqual(empty.0, .failure(.noLimits(AntigravityUsage.Says.noBuckets)), "no buckets, no limits")
    expectEqual(empty.1, 1, "and no second question")

    // MARK: The plan's name

    func plan(_ tier: String) -> String? {
        try? limits([(answer, 200), (Data(tier.utf8), 200)]).0.get().plan
    }
    expectEqual(plan(#"{"userStatus":{"userTier":{"name":"Antigravity Starter Sample"}}}"#), "Starter Sample",
                "the tool's own name is left off the plan's, which shows beside it")
    expectEqual(plan(#"{"userStatus":{"userTier":{"name":"Antigravity"}}}"#), "Antigravity", "unless it's all the name there is")
    expectEqual(plan(#"{"userStatus":{"userTier":{"name":"  "}}}"#), nil, "a blank name is none")
    expectEqual(plan(#"{"userStatus":{}}"#), nil, "no tier, no plan's name")
    expectEqual(plan("[1]"), nil, "nor from another shape")

    // MARK: The problem says what to do

    expectEqual(LimitProblem.notRunning(AntigravityUsage.Says.notRunning).message, AntigravityUsage.Says.notRunning,
                "a tool that isn't running says how to start it")
    check(!AntigravityUsage.Says.notRunning.isEmpty && AntigravityUsage.Says.notRunning.contains("agy"),
          "and names agy")
    check(!LimitProblem.notRunning(AntigravityUsage.Says.notRunning).clearsReading,
          "the last reading stays while agy is closed, marked old")
    check(!LimitProblem.unreadable.clearsReading && !LimitProblem.offline.clearsReading && !LimitProblem.http(500).clearsReading,
          "and through a failure that says nothing of the plan")
    check(LimitProblem.notSignedIn("x").clearsReading && LimitProblem.noLimits("x").clearsReading,
          "signed out, or a plan without limits, the older reading no longer stands for anything")
}

/// Stands in for agy's server: records each request and gives the next answer, or fails.
private final class AntigravityRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [(Data, Int)]
    private let failure: Error?
    private var recorded: [URLRequest] = []

    init(answers: [(Data, Int)] = [], failure: Error? = nil) {
        self.answers = answers
        self.failure = failure
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    @Sendable func send(_ request: URLRequest) async throws -> (Data, Int) {
        try lock.withLock {
            recorded.append(request)
            if let failure { throw failure }
            guard !answers.isEmpty else { throw URLError(.cannotConnectToHost) }
            return answers.removeFirst()
        }
    }
}

private final class AntigravityBox<T>: @unchecked Sendable {
    var value: T?
}

private func awaitAntigravity<T>(_ body: @escaping @Sendable () async -> T) -> T {
    let box = AntigravityBox<T>()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
        box.value = await body()
        done.signal()
    }
    done.wait()
    return box.value!
}
