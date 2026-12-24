import Foundation

// Checks for the Usage page's engine, ported from Claude Usage: reading Claude Code's sign-in,
// decoding the plan-limits answer, naming models, and counting calls in transcripts. Nothing here
// reads the keychain or goes to the network. Called from main.swift.

func usageChecks() throws {
    let now = utc("2026-11-17T12:00:00Z")

    // MARK: Claude Code's sign-in

    let credentials = #"{"claudeAiOauth": {"accessToken": "test-access-token", "refreshToken": "test-refresh-token", "expiresAt": 1795435200000, "scopes": ["user:inference"]}}"#
    if case .success(let token) = ClaudeCodeSignIn.decode(Data(credentials.utf8)) {
        expectEqual(token.accessToken, "test-access-token", "the borrowed token is Claude Code's access token")
        expectEqual(token.expiresAt, Date(timeIntervalSince1970: 1_795_435_200), "its end is read from milliseconds")
        check(!token.isExpired(now: now), "a token ending next year is good")
        check(token.isExpired(now: Date(timeIntervalSince1970: 1_795_435_200 - 30)), "a token half a minute from its end counts as run out")
    } else {
        check(false, "Claude Code's keychain item is read")
    }
    expectEqual(ClaudeCodeSignIn.decode(Data(#"{"mcpOAuth": {}}"#.utf8)), .failure(.notSignedIn), "an item without a Claude sign-in means signed out")
    expectEqual(ClaudeCodeSignIn.decode(Data("not json".utf8)), .failure(.unreadable), "an item in another shape is unreadable, not signed out")
    if case .success(let token) = ClaudeCodeSignIn.decode(Data(#"{"claudeAiOauth": {"accessToken": "x"}}"#.utf8)) {
        check(!token.isExpired(now: now), "a token with no end date is used")
    } else {
        check(false, "a token with no end date is read")
    }

    // MARK: The plan's limits

    let answer = #"""
    {"five_hour": {"utilization": 42.0, "resets_at": "2026-11-17T15:00:00.123+00:00"},
     "seven_day": {"utilization": 19, "resets_at": "2026-11-20T08:00:00+00:00"},
     "seven_day_opus": null,
     "seven_day_sonnet": {"utilization": 3, "resets_at": null},
     "extra_usage": {"is_enabled": true, "monthly_limit": 50, "used_credits": 12.5, "currency": "USD"},
     "limits": [
       {"kind": "session", "percent": 42},
       {"kind": "weekly_scoped", "percent": 7, "resets_at": "2026-11-20T08:00:00Z", "scope": {"model": {"display_name": "Fable 5.2"}}},
       {"kind": "weekly_scoped", "percent": 2, "scope": {"surface": {"display_name": "Claude Code"}}},
       {"kind": "something_new", "percent": "not a number"}
     ]}
    """#
    let reading = UsageAPI.decodeUsage(Data(answer.utf8), at: now)
    expectEqual(reading?.session?.utilization, 42, "the session limit is read")
    check(abs((reading?.session?.resetsAt ?? .distantPast).timeIntervalSince(utc("2026-11-17T15:00:00Z")) - 0.123) < 0.01, "its reset is read, fraction of a second and all")
    expectEqual(reading?.weekly?.utilization, 19, "the weekly limit is read")
    expectEqual(reading?.weeklyFable?.utilization, 7, "the Fable row of limits[] is the Fable weekly limit")
    check(reading?.weeklyOpus == nil, "a null window isn't shown")
    expectEqual(reading?.weeklySonnet?.utilization, 3, "a window without a reset is still read")
    expectEqual(reading?.extra?.utilization, 25, "extra usage is credits used over the monthly limit")
    expectEqual(reading?.fetchedAt, now, "the reading is stamped when it was read")

    let notStarted = UsageAPI.decodeUsage(Data(#"{"five_hour": null, "seven_day": {"utilization": 5}}"#.utf8))
    expectEqual(notStarted?.session?.utilization, 0, "a session that hasn't started reads 0%, not missing")
    check(notStarted?.session?.resetsAt == nil, "a session that hasn't started has no reset")
    check(UsageAPI.decodeUsage(Data("[]".utf8)) == nil, "an answer in another shape is turned down")
    check(UsageAPI.decodeUsage(Data("{}".utf8))?.session == nil, "an empty answer shows no limits")

    // MARK: Model names

    expectEqual(TranscriptStats.displayName(for: "claude-opus-5-5"), "Opus 5.5", "model ids get their family and version")
    expectEqual(TranscriptStats.displayName(for: "claude-sonnet-4-6-20250930"), "Sonnet 4.6", "a dated id drops the date")
    expectEqual(TranscriptStats.displayName(for: "claude-fable-5-2[1m]"), "Fable 5.2", "a context-window suffix is dropped")
    expectEqual(TranscriptStats.displayName(for: "claude-haiku"), "Haiku", "an id with no version keeps its family")

    // MARK: Counting calls in transcripts

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-usage-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let project = root.appendingPathComponent(".claude/projects/-Users-test-app")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    TranscriptStats.cacheFolder = root
    defer { TranscriptStats.cacheFolder = nil }

    func reply(_ id: String, at time: String, output: Int, cacheRead: Int = 0, model: String = "claude-opus-5-5") -> String {
        #"{"type":"assistant","timestamp":"\#(time)","sessionId":"s1","cwd":"/Users/test/app","entrypoint":"claude-desktop","message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":10,"output_tokens":\#(output),"cache_read_input_tokens":\#(cacheRead),"cache_creation_input_tokens":100,"cache_creation":{"ephemeral_1h_input_tokens":100}}}}"#
    }
    let lines = [
        #"{"type":"user","message":{"role":"user","content":"hi"},"timestamp":"2026-11-17T10:00:00.000Z"}"#,
        // One reply in two content blocks: the usage repeats, and the last line has the final count.
        reply("m1", at: "2026-11-17T10:00:04.000Z", output: 5),
        reply("m1", at: "2026-11-17T10:00:08.000Z", output: 40, cacheRead: 1000),
        reply("m2", at: "2026-11-17T10:01:00.000Z", output: 7),
        #"{"type":"assistant","timestamp":"2026-11-17T10:02:00.000Z","sessionId":"s1","isApiErrorMessage":true,"error":"rate_limit","message":{"id":"e1","model":"<synthetic>"}}"#,
        #"{"type":"ai-title","sessionId":"s1","aiTitle":"Fix the build"}"#,
        "not json at all",
    ]
    try lines.joined(separator: "\n").write(to: project.appendingPathComponent("s1.jsonl"), atomically: true, encoding: .utf8)

    let scan = TranscriptStats.scan(claudeFolder: root.appendingPathComponent(".claude"), since: .distantPast)
    let calls = scan.samples.sorted { $0.ts < $1.ts }
    expectEqual(calls.count, 3, "two replies and a failed call; repeated lines of one reply count once")
    expectEqual(calls.first?.output, 40, "a reply's last line has its final count")
    expectEqual(calls.first?.cacheRead, 1000, "cache reads come from the same last line")
    expectEqual(calls.first?.durationMs, 8000, "a reply's time runs from the prompt to its last line")
    expectEqual(calls.first?.model, "Opus 5.5", "calls carry the model's name")
    expectEqual(calls.first?.app, "claude-desktop", "calls carry the app that sent them")
    check((calls.first?.cost ?? 0) > 0, "a known model's call is priced")
    expectEqual(calls.last?.error, "rate_limit", "an API error is a failed call")
    expectEqual(calls.last?.tokens, 0, "a failed call has no tokens")
    expectEqual(scan.titles["s1"], "Fix the build", "the session's title is read")

    let again = TranscriptStats.scan(claudeFolder: root.appendingPathComponent(".claude"), since: .distantPast)
    expectEqual(again.samples.count, 3, "a second scan from the cache finds the same calls")
    check(FileManager.default.fileExists(atPath: root.appendingPathComponent("transcript-cache-v5.json").path), "the checks' cache stays in their own folder")
    let later = TranscriptStats.scan(claudeFolder: root.appendingPathComponent(".claude"), since: utc("2026-11-17T10:00:30Z"))
    expectEqual(later.samples.count, 2, "calls before the start of the period are left out")
}

// Checks for what the Usage page works out from a reading and from calls: windows that have reset,
// connection failures, the sums and groupings it draws, and the run-out forecast.
/// The readings behind the charts, which look back a year.
func usageHistoryChecks() throws {
    let folder = try checkFolder("usage-history"), manager = FileManager.default
    defer { try? manager.removeItem(at: folder) }
    let start = utc("2026-11-17T12:00:00Z"), hour: TimeInterval = 3600
    func add(_ index: Int) {
        let sample = UsageSample(ts: start.addingTimeInterval(Double(index) * hour), session: Double(index), weekly: nil, opus: nil, sonnet: nil, fable: nil, sessionReset: nil, weeklyReset: nil, fableReset: nil, opusReset: nil, sonnetReset: nil)
        UsageHistory.add(sample, in: folder, limit: 1000)
    }
    func loaded(from index: Int = 0) -> [Double?] { UsageHistory.load(since: start.addingTimeInterval(Double(index) * hour), in: folder).map(\.session) }
    for index in 0..<200 { add(index) }
    let made = try manager.contentsOfDirectory(atPath: folder.path)
    check(made.count > 3, "a full file is set aside, more than once here")
    expectEqual(loaded(), (0..<200).map(Double.init), "and every reading is still there, in order")
    expectEqual(loaded(from: 150), (150..<200).map(Double.init), "a shorter look back starts where it's asked to")
    // One from before, under the name it had then.
    let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent != "usage-history.jsonl" }
    try manager.moveItem(at: files[0], to: folder.appendingPathComponent("usage-history.old.jsonl"))
    expectEqual(loaded().count, 200, "one set aside by an earlier version is read too")
    try manager.setAttributes([.modificationDate: Date.now.addingTimeInterval(-400 * 24 * hour)], ofItemAtPath: folder.appendingPathComponent("usage-history.old.jsonl").path)
    for index in 200..<220 { add(index) }
    check(!manager.fileExists(atPath: folder.appendingPathComponent("usage-history.old.jsonl").path), "one nothing was added to for over a year goes")
    expectEqual(loaded(from: 200), (200..<220).map(Double.init), "and only that")
}

func usageCostChecks() {
    for (model, twin) in [("Opus 5.6", "Opus 5.5"), ("Sonnet 5.6", "Sonnet 5.5")] {
        expectEqual(ModelPricing.price(for: model), ModelPricing.price(for: twin), "\(model) costs what \(twin) does")
    }
    expectEqual(ModelPricing.cost(model: "Opus 5.6", input: 10_000, output: 15_000, cacheRead: 40_000, cacheWrite: 0, cacheWrite1h: 0).map { ($0 * 1000).rounded() }, 348, "Anthropic's own worked example comes out the same")
    expectEqual(costText(30.35, unpriced: 0), "≈$30.35", "a cost of priced calls is shown as it is")
    expectEqual(costText(30.35, unpriced: 1168), "≈$30.35+", "one that leaves calls out says it's more")
    expectEqual(costText(0, unpriced: 12), "–", "and calls with no price have no cost, rather than none to pay")
    expectEqual(costText(0, unpriced: 0), "≈$0.000", "no calls cost nothing")
    let now = utc("2026-11-17T12:00:00Z")
    func call(_ id: String, _ model: String, _ cost: Double?, error: String? = nil) -> TokenSample {
        TokenSample(id: id, ts: now, model: model, input: 10, output: 5, cacheRead: 0, cacheWrite: 0, cacheWrite1h: 0, thinking: 0, sessionID: "s", project: "/code/shop", app: nil, effort: nil, isSidechain: false, agent: nil, error: error, durationMs: nil, cost: cost)
    }
    let overview = UsageSummary.summarize([call("a", "Opus 5.5", 1), call("b", "Opus 9", nil), call("c", "Opus 9", nil)], period: .week, now: now)
    expectEqual(overview.models.map { "\($0.name) \($0.unpriced)" }.sorted(), ["Opus 5.5 0", "Opus 9 2"], "a model's row counts its calls with no price")
    expectEqual(overview.projects.map(\.unpriced), [2], "and so does a project's")
    let sessions = UsageSummary.groupSessions([call("a", "Opus 5.5", 1), call("b", "Opus 9", nil)], titles: [:], range: now...now).flatMap(\.sessions)
    expectEqual(sessions.map(\.unpriced), [1], "and a session's")
    var totals = UsageTotals()
    for sample in [call("a", "Opus 5.5", 1), call("b", "Opus 9", nil), call("c", "", nil, error: "overloaded")] { totals.add(sample) }
    expectEqual(totals.unpriced, 1, "a failed call has no price to know")
}

func usageSummaryChecks() throws {
    let now = utc("2026-11-17T12:00:00Z")
    let hour: TimeInterval = 3600
    let day: TimeInterval = 86400

    // MARK: A stored reading, later

    let stored = UsageSnapshot(
        fetchedAt: now.addingTimeInterval(-6 * hour),
        session: UsageWindow(utilization: 85, resetsAt: now.addingTimeInterval(-hour)),
        weekly: UsageWindow(utilization: 40, resetsAt: now.addingTimeInterval(2 * day)),
        weeklyOpus: nil, weeklySonnet: nil,
        extra: ExtraUsage(isEnabled: true, monthlyLimit: 50, usedCredits: 10, currency: "USD"),
        weeklyFable: UsageWindow(utilization: 0, resetsAt: nil)
    )
    let current = stored.asOf(now)
    expectEqual(current.session, UsageWindow(utilization: 0, resetsAt: nil), "a session whose reset has passed reads 0% and not started")
    expectEqual(current.weekly, stored.weekly, "a window still running keeps its figure")
    expectEqual(current.weeklyFable, stored.weeklyFable, "a window with no reset is left as it is")
    expectEqual(current.extra, stored.extra, "extra usage has no window and is left as it is")
    expectEqual(current.fetchedAt, stored.fetchedAt, "the reading keeps when it was read")
    expectEqual(stored.session?.asOf(now.addingTimeInterval(-2 * hour)), stored.session, "before its reset a window is unchanged")

    // MARK: Connection failures

    expectEqual(UsageAPIError.from(URLError(.notConnectedToInternet)), .offline, "no internet is offline")
    expectEqual(UsageAPIError.from(URLError(.timedOut)), .offline, "a timeout reads as offline")
    expectEqual(UsageAPIError.from(URLError(.secureConnectionFailed)), .network(URLError.secureConnectionFailed.rawValue), "other connection failures keep their code")
    expectEqual(UsageAPIError.from(UsageAPIError.tokenExpired), .tokenExpired, "the page's own errors pass through")
    check(UsageAPIError.offline.errorDescription?.contains("HTTP") == false, "offline never says HTTP 0")
    check(AICatalog.codingTools.contains { $0.id == ClaudeCodeSignIn.connectionID }, "the sign-in notice reads Claude Code's own health check")

    // MARK: Graphitree's own sign-in

    // The challenge worked out apart from CryptoKit, with Python's hashlib and urlsafe_b64encode.
    let knownPair = ClaudeOAuth.PKCE(verifier: "dBjftJeZ4CVP-mJ92K1aQOQXbXTENtMZFAyYR4AwSnw", state: "s")
    expectEqual(knownPair.challenge, "htG_aR9JCzqGSsVY1LOCJplFGvZEawcjIFGcItLDl44", "the challenge is the verifier's SHA-256, base64 for URLs")
    let fresh = ClaudeOAuth.PKCE()
    check(fresh.verifier.count == 43 && fresh.state.count == 43 && fresh.verifier != fresh.state, "each page gets its own 43-character verifier and state")
    check(!fresh.verifier.contains { "+/=".contains($0) }, "they're safe in a URL")
    let page = URLComponents(url: ClaudeOAuth.authorizeURL(pkce: fresh), resolvingAgainstBaseURL: false)
    func pageItem(_ name: String) -> String? { page?.queryItems?.first { $0.name == name }?.value }
    expectEqual(pageItem("code_challenge"), fresh.challenge, "the page gets the challenge")
    expectEqual(pageItem("code_challenge_method"), "S256", "hashed, not plain")
    expectEqual(pageItem("state"), fresh.state, "and the state")
    check(pageItem("code_challenge") != fresh.verifier && page?.url?.absoluteString.contains(fresh.verifier) == false, "never the verifier, which only goes to the token endpoint")
    expectEqual(pageItem("client_id"), ClaudeOAuth.clientID, "with the public client Claude Code uses")
    check(pageItem("scope")?.contains("org:create_api_key") == false, "without asking to make API keys")

    check(ClaudeOAuth.parse(pasted: "abc123#st4te").map { $0.code == "abc123" && $0.state == "st4te" } == true, "the page's code#state splits in two")
    check(ClaudeOAuth.parse(pasted: "  abc123#st4te\n").map { $0.code == "abc123" } == true, "spaces and a line break around it are ignored")
    check(ClaudeOAuth.parse(pasted: "abc123").map { $0.code == "abc123" && $0.state == nil } == true, "a code without its state still works")
    check(ClaudeOAuth.parse(pasted: "https://console.anthropic.com/oauth/code/callback?code=abc123&state=st4te").map { $0.code == "abc123" && $0.state == "st4te" } == true,
          "the page's whole address works too")
    check(ClaudeOAuth.parse(pasted: "") == nil && ClaudeOAuth.parse(pasted: "#st4te") == nil && ClaudeOAuth.parse(pasted: "two words") == nil, "nothing that looks like a code is turned down")

    let issued = utc("2026-11-18T08:00:00Z")
    let answer = Data(#"{"access_token":"new-access","refresh_token":"new-refresh","expires_in":28800,"token_type":"Bearer"}"#.utf8)
    let renewed = ClaudeOAuth.tokens(from: answer, keeping: "old-refresh", now: issued)
    expectEqual(renewed, ClaudeTokens(accessToken: "new-access", refreshToken: "new-refresh", expiresAt: utc("2026-11-18T16:00:00Z")), "the answer's lifetime counts from when it came")
    let kept = ClaudeOAuth.tokens(from: Data(#"{"access_token":"new-access","expires_in":60}"#.utf8), keeping: "old-refresh", now: issued)
    expectEqual(kept?.refreshToken, "old-refresh", "without a new refresh token, the old one stays")
    check(ClaudeOAuth.tokens(from: Data(#"{"error":"invalid_grant"}"#.utf8), keeping: nil) == nil, "an error answer isn't tokens")
    check(renewed?.isExpired(now: utc("2026-11-18T15:58:00Z")) == false, "two minutes before the end it's still good")
    check(renewed?.isExpired(now: utc("2026-11-18T15:59:30Z")) == true, "within a minute of the end it counts as run out")

    let signInStore = ClaudeSignInStore(keychain: AIKeychain(service: "Graphitree checks \(UUID().uuidString)"))
    check(signInStore.load() == nil, "no sign-in to start with")
    if let renewed { try signInStore.save(renewed) }
    expectEqual(signInStore.load(), renewed, "a saved sign-in reads back the same, to the second")
    signInStore.clear()
    check(signInStore.load() == nil, "signing out deletes it")
    check(ClaudeSignInStore.standard.keychain.service != ClaudeCodeSignIn.service, "Graphitree's sign-in is never kept in Claude Code's item")

    let own = UsageAPI.TokenCache.Credential(ClaudeTokens(accessToken: "a", refreshToken: "r", expiresAt: nil))
    check(own.isOwn && !own.isExpired(), "Graphitree's own token is marked as its own, and one without an end doesn't run out")
    expectEqual(UsageAPIError.from(UsageAPIError.signInExpired), .signInExpired, "an expired own sign-in passes through as itself")
    check(ClaudeOAuth.Failure.rejected(400).errorDescription?.contains("open the sign-in page again") == true, "a used-up code says to start again")

    // MARK: Sums and groupings

    func call(_ id: String, at: Date, session: String = "s1", cwd: String? = "/Users/t/app", app: String? = "claude-desktop",
              input: Int = 10, output: Int = 100, cacheRead: Int = 1000, error: String? = nil) -> TokenSample {
        TokenSample(id: id, ts: at, model: error == nil ? "Opus 5.5" : "", input: error == nil ? input : 0,
                    output: error == nil ? output : 0, cacheRead: error == nil ? cacheRead : 0, cacheWrite: 0, cacheWrite1h: 0, thinking: 0, sessionID: session,
                    project: cwd, app: app, effort: nil, isSidechain: false, agent: nil, error: error,
                    durationMs: 2000, cost: error == nil ? 0.5 : 0)
    }

    expectEqual(UsageSummary.projectPath("/Users/t/app/.claude/worktrees/fix-build"), "/Users/t/app", "a worktree counts toward its repository")
    expectEqual(UsageSummary.projectPath("/Users/t/Library/Application Support/Claude/local-agent-mode-sessions/a/b"), "/Users/t/Library/Application Support/Claude", "Claude Desktop's agent sessions count as one project")
    expectEqual(UsageSummary.projectName("/Users/t/Library/Application Support/Claude"), "Claude Desktop", "that project is called Claude Desktop")
    expectEqual(UsageSummary.appKey("sdk-cli"), "sdk", "every SDK entry point is one app")
    expectEqual(UsageSummary.appKey(nil), "other", "a call with no app is Other")

    let filed = UsageSummary.fileBySessionFolder([
        call("a", at: now.addingTimeInterval(-3 * hour), cwd: "/Users/t/app"),
        call("b", at: now.addingTimeInterval(-2 * hour), cwd: "/Users/t/app/packages/web"),
    ])
    expectEqual(filed.map(\.project), ["/Users/t/app", "/Users/t/app"], "a session's calls stay under the folder it started in")

    let calls = [
        call("old", at: now.addingTimeInterval(-10 * day)),
        call("a", at: now.addingTimeInterval(-3 * hour)),
        call("b", at: now.addingTimeInterval(-2 * hour), session: "s2", cwd: "/Users/t/app/.claude/worktrees/x", app: "sdk-cli"),
        call("c", at: now.addingTimeInterval(-hour), session: "s2", error: "overloaded"),
    ]
    let week = UsageSummary.summarize(calls, period: .week, now: now)
    expectEqual(week.totals.requests, 3, "a week's sums leave out calls before it")
    expectEqual(week.totals.failed, 1, "failed calls are counted")
    expectEqual(week.totals.sessions, 2, "sessions are counted once each")
    expectEqual(week.totals.output, 200, "output adds up")
    expectEqual(week.totals.cost, 1.0, "cost adds up, failures at nothing")
    expectEqual(Set(week.apps.map(\.id)), ["claude-desktop", "sdk"], "calls are split by app")
    expectEqual(week.projects.map(\.id), ["/Users/t/app"], "a worktree's calls join its repository's")
    expectEqual(week.models.map(\.id), ["Opus 5.5"], "a failed call isn't a model")
    expectEqual(week.barUnit, .hour, "calls within a few hours are charted by the hour, even over a week")
    expectEqual(week.bars.reduce(0) { $0 + $1.requests }, 2, "the chart leaves failed calls out")

    let projects = UsageSummary.groupSessions(calls, titles: ["s2": "Fix the build"], range: now.addingTimeInterval(-day)...now)
    let sessions = projects.flatMap(\.sessions)
    expectEqual(sessions.count, 2, "both sessions active in the day are listed")
    expectEqual(sessions.first { $0.id == "s2" }?.title, "Fix the build", "a session carries its title")
    expectEqual(sessions.first { $0.id == "s1" }?.requests, 2, "a session counts all its calls, even ones before the range")

    // MARK: Run-out forecast

    let reset = now.addingTimeInterval(3.5 * day)
    func line(_ lefts: [Double]) -> [TrendPoint] {
        lefts.enumerated().map { index, left in
            TrendPoint(at: now.addingTimeInterval(Double(index - lefts.count + 1) * day), left: left, reset: reset)
        }
    }
    let cycle = CurrentCycle(start: reset.addingTimeInterval(-7 * day), reset: reset)
    if case .runsOut(let date) = UsageTrends.forecast(points: line([100, 80, 60, 40]), cycle: cycle, now: now) {
        check(abs(date.timeIntervalSince(now.addingTimeInterval(2 * day))) < hour, "20% a day with 40% left runs out in two days")
    } else {
        check(false, "a fast week is forecast to run out")
    }
    expectEqual(UsageTrends.forecast(points: line([100, 98, 96, 94]), cycle: cycle, now: now), .lastsPastReset, "a slow week lasts past its reset")
    check(UsageTrends.forecast(points: line([90, 80]), cycle: cycle, now: now) == nil, "two readings are too few to forecast")
    expectEqual(UsageTrends.currentCycle(of: nil, window: UsageWindow(utilization: 40, resetsAt: reset), now: now), nil, "no line, no cycle")
}

/// The Weekly period runs from the start of the weekly allowance's current cycle.
func usageWeeklyPeriodChecks() {
    let week = UsagePeriod.weekLength
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let reset = now.addingTimeInterval(5 * 86400)
    expectEqual(UsagePeriod.weeklyStart(reset: reset, now: now), reset.addingTimeInterval(-week), "Weekly starts a week before the next reset")
    expectEqual(UsagePeriod.weeklyStart(reset: now.addingTimeInterval(-3600), now: now), now.addingTimeInterval(-3600),
                "a reset that passed an hour ago starts the new cycle there")
    expectEqual(UsagePeriod.weeklyStart(reset: now.addingTimeInterval(-(2 * week + 3600)), now: now), now.addingTimeInterval(-3600),
                "a reading two weeks old rolls on a week at a time")
    expectEqual(UsagePeriod.weeklyStart(reset: now.addingTimeInterval(week + 3600), now: now), now.addingTimeInterval(3600 - week),
                "a reset more than a week ahead steps back to the cycle that holds now")
    expectEqual(UsagePeriod.weeklyStart(reset: nil, now: now), now.addingTimeInterval(-week), "with no reset known, it's the last seven days")
    expectEqual(UsagePeriod.weeklyStart(reset: now, now: now), now, "at the moment of a reset, the new cycle starts")

    let saved = UsagePeriod.weeklyReset
    defer { UsagePeriod.weeklyReset = saved }
    UsagePeriod.weeklyReset = reset
    expectEqual(UsagePeriod.weekly.range(now: now), reset.addingTimeInterval(-week)...now, "the Weekly period runs from the cycle's start to now")
    UsagePeriod.weeklyReset = Date().addingTimeInterval(2 * 86400)
    let key = UsagePeriod.weekly.cacheKey
    UsagePeriod.weeklyReset = Date().addingTimeInterval(3 * 86400)
    check(UsagePeriod.weekly.cacheKey != key, "its summaries are kept apart when the cycle moves")
    expectEqual(UsagePeriod.weekly.title, "Weekly", "it's called Weekly")
    expectEqual(UsagePeriod.allCases.prefix(3).map(\.rawValue), ["today", "weekly", "week"], "it sits after Today")
    func call(at: Date) -> TokenSample {
        TokenSample(id: UUID().uuidString, ts: at, model: "Opus 5.5", input: 10, output: 100, cacheRead: 0, cacheWrite: 0, cacheWrite1h: 0, thinking: 0,
                    sessionID: "s1", project: "/Users/t/app", app: nil, effort: nil, isSidechain: false, agent: nil, error: nil, durationMs: 2000, cost: 0.5)
    }
    let calls = [call(at: reset.addingTimeInterval(-week - 60)), call(at: reset.addingTimeInterval(-week + 60))]
    UsagePeriod.weeklyReset = reset
    expectEqual(UsageSummary.summarize(calls, period: .weekly, now: now).totals.requests, 1, "a call from before the cycle started isn't counted")
}
