import Foundation

enum UsageAPIError: Error, LocalizedError, Equatable {
    /// Claude Code isn't signed in on this Mac.
    case notSignedIn
    /// The keychain prompt for Claude Code's sign-in was turned down.
    case keychainDenied
    /// Claude Code's token has run out; only Claude Code's terminal command renews it.
    case tokenExpired
    /// Graphitree's own sign-in was turned down when it renewed: signed out elsewhere, or too old.
    case signInExpired
    /// No connection: offline, or Anthropic couldn't be reached.
    case offline
    /// Another connection failure, with URLError's code.
    case network(Int)
    case http(Int)
    case decoding

    /// What a failed request means for the page: no connection when it's a connection error,
    /// the error itself when it's one of ours, else an unexpected failure.
    static func from(_ error: Error) -> UsageAPIError {
        if let error = error as? UsageAPIError { return error }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                 .dnsLookupFailed, .timedOut, .internationalRoamingOff, .dataNotAllowed:
                return .offline
            default:
                return .network(error.errorCode)
            }
        }
        return .decoding
    }

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Claude Code isn't signed in on this Mac"
        case .keychainDenied: return "Graphitree wasn't allowed to read Claude Code's sign-in"
        case .tokenExpired: return "Claude Code's sign-in ran out. Sign in to Claude in Graphitree to keep reading"
        case .signInExpired: return "Graphitree's sign-in to Claude ran out. Sign in again"
        case .offline: return "This Mac can't reach Anthropic right now. It tries again on the next refresh"
        case .network(let code): return "Couldn't reach Anthropic (error \(code))"
        case .http(401): return "Anthropic turned down Claude Code's sign-in. Sign in to Claude Code again"
        case .http(429): return "Rate limited. It tries again on the next refresh"
        case .http(let code): return "Request failed (HTTP \(code))"
        case .decoding: return "Unexpected answer from Anthropic"
        }
    }
}

/// Talks to the (undocumented) endpoint Claude Code itself uses for the
/// /usage screen. Returns rolling-window utilization percentages and reset
/// timestamps. May change without notice — degrade gracefully on decode errors.
enum UsageAPI {
    static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    private struct APIWindow: Decodable {
        let utilization: Double?
        let resets_at: String?
    }

    private struct APIExtra: Decodable {
        let is_enabled: Bool?
        let monthly_limit: Double?
        let used_credits: Double?
        let currency: String?
    }

    /// Decodes a value the endpoint may send in a shape this version doesn't
    /// expect: a mismatch yields nil instead of failing the whole response.
    private struct Lenient<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    /// One row of the endpoint's `limits[]`, the meters Claude Code's /usage
    /// renders as sent. `kind` is "session", "weekly_all" or "weekly_scoped";
    /// a scoped row names its model ("Fable") or surface.
    private struct APILimit: Decodable {
        struct Named: Decodable { let display_name: String? }
        struct Scope: Decodable {
            let model: Named?
            let surface: Named?
        }
        let kind: String?
        let percent: Double?
        let utilization: Double?
        let resets_at: String?
        let scope: Scope?
    }

    private struct APIResponse: Decodable {
        let five_hour: APIWindow?
        let seven_day: APIWindow?
        let seven_day_opus: APIWindow?
        let seven_day_sonnet: APIWindow?
        let seven_day_overage_included: Lenient<APIWindow>?
        let extra_usage: APIExtra?
        let limits: Lenient<[Lenient<APILimit>]>?
    }

    static func fetchUsage() async throws -> UsageSnapshot {
        let data = try await authorizedGET(endpoint, beta: "oauth-2025-04-20")
        guard let snapshot = decodeUsage(data) else { throw UsageAPIError.decoding }
        return snapshot
    }

    /// The endpoint's answer as a reading, or nil when it isn't the shape this version knows.
    static func decodeUsage(_ data: Data, at now: Date = Date()) -> UsageSnapshot? {
        guard let response = try? JSONDecoder().decode(APIResponse.self, from: data) else { return nil }
        var snapshot = snapshot(from: response)
        snapshot.fetchedAt = now
        return snapshot
    }

    // MARK: Profile

    static let profileEndpoint = URL(string: "https://api.anthropic.com/api/oauth/profile")!

    /// The parts of `/api/oauth/profile` we use. Claude Code reads the same
    /// endpoint for its plan name; every field is optional here.
    private struct APIProfile: Decodable {
        struct Account: Decodable {
            let email: String?
            let email_address: String?
        }
        struct Organization: Decodable {
            let organization_type: String?
            let rate_limit_tier: String?
            let plan_display_name: String?
        }
        let account: Lenient<Account>?
        let organization: Lenient<Organization>?
    }

    /// Who is signed in and on which plan. Separate from the usage fetch and
    /// never fatal: the Allowances card just omits what it doesn't get.
    static func fetchProfile() async throws -> AccountProfile {
        let data = try await authorizedGET(profileEndpoint, beta: nil)
        guard let profile = try? JSONDecoder().decode(APIProfile.self, from: data) else {
            throw UsageAPIError.decoding
        }
        let account = profile.account?.value
        let org = profile.organization?.value
        return AccountProfile(
            email: account?.email ?? account?.email_address,
            plan: planName(type: org?.organization_type, tier: org?.rate_limit_tier,
                           displayName: org?.plan_display_name),
            fetchedAt: Date()
        )
    }

    /// The server's own plan name when it sends one; otherwise the plan
    /// type, with the Max multiplier from the rate-limit tier
    /// ("default_claude_max_20x" → "Max 20x").
    static func planName(type: String?, tier: String?, displayName: String?) -> String? {
        if let name = displayName?.trimmingCharacters(in: .whitespaces),
           !name.isEmpty, name.count <= 40 {
            return name
        }
        let base: String
        switch type {
        case "claude_max": base = "Max"
        case "claude_pro": base = "Pro"
        case "claude_team": base = "Team"
        case "claude_enterprise": base = "Enterprise"
        default: return nil
        }
        if base == "Max", let tier,
           let range = tier.range(of: #"\d+x$"#, options: .regularExpression) {
            return "Max \(tier[range])"
        }
        return base
    }

    // MARK: Requests

    /// GET with Claude Code's own token, read from the keychain when the last one is gone or ran
    /// out. Graphitree never refreshes it: Claude Code does, and a 401 means its sign-in is gone.
    private static func authorizedGET(_ url: URL, beta: String?) async throws -> Data {
        let token = try await TokenCache.shared.token()
        let (data, status) = try await request(url, token: token.accessToken, beta: beta)
        if status == 401 {
            // Turned down before it ran out: renew Graphitree's own sign-in, or read Claude Code's
            // again in case it renewed it since. Once.
            let fresh = try await TokenCache.shared.renew(after: token)
            guard fresh != token else { throw UsageAPIError.http(401) }
            let (retryData, retryStatus) = try await request(url, token: fresh.accessToken, beta: beta)
            guard retryStatus == 200 else {
                throw retryStatus == 401 && fresh.isOwn ? UsageAPIError.signInExpired : UsageAPIError.http(retryStatus)
            }
            return retryData
        }
        guard status == 200 else { throw UsageAPIError.http(status) }
        return data
    }

    /// The token requests use: Graphitree's own sign-in when there is one (`ClaudeOAuth`), renewed
    /// here when it runs out, otherwise Claude Code's, borrowed read only. Kept in memory while
    /// it's good, so the keychain isn't asked every five minutes.
    ///
    /// One read or renewal at a time: callers that arrive meanwhile wait for it. That keeps a
    /// keychain prompt from showing twice, and a renewal from racing another, which matters
    /// because each one replaces the refresh token and leaves the other turned down.
    actor TokenCache {
        static let shared = TokenCache()

        struct Credential: Equatable, Sendable {
            let accessToken: String
            let expiresAt: Date?
            /// Graphitree's own sign-in, not Claude Code's.
            let isOwn: Bool

            func isExpired(now: Date = Date()) -> Bool {
                guard let expiresAt else { return false }
                return expiresAt.timeIntervalSince(now) < 60
            }
        }

        private var current: Credential?
        private var pending: Task<Credential, Error>?

        func token() async throws -> Credential {
            if let current, !current.isExpired() { return current }
            return try await load(renewingOwn: false)
        }

        /// After `rejected` was turned down: Graphitree's own sign-in renews even if it hasn't
        /// run out; Claude Code's is read again.
        func renew(after rejected: Credential) async throws -> Credential {
            if current == rejected { current = nil }
            return try await load(renewingOwn: rejected.isOwn)
        }

        func forget() { current = nil }

        private func load(renewingOwn: Bool) async throws -> Credential {
            if let pending { return try await pending.value }
            let task = Task { try await Self.read(renewingOwn: renewingOwn) }
            pending = task
            defer { pending = nil }
            do {
                let credential = try await task.value
                current = credential
                return credential
            } catch {
                current = nil
                throw error
            }
        }

        private static func read(renewingOwn: Bool) async throws -> Credential {
            let store = ClaudeSignInStore.standard
            if let own = await store.loadInBackground() {
                guard renewingOwn || own.isExpired() else { return Credential(own) }
                do {
                    let renewed = try await ClaudeOAuth.renew(own)
                    // Saved before it's used: the old refresh token may already be spent.
                    try? store.save(renewed)
                    return Credential(renewed)
                } catch ClaudeOAuth.Failure.rejected, ClaudeOAuth.Failure.noRefreshToken {
                    // Spent for good. The next reading borrows Claude Code's sign-in again.
                    store.clear()
                    throw UsageAPIError.signInExpired
                } catch ClaudeOAuth.Failure.failed(let status) {
                    throw UsageAPIError.http(status)
                }
            }
            switch await ClaudeCodeSignIn.readInBackground() {
            case .success(let token):
                guard !token.isExpired() else { throw UsageAPIError.tokenExpired }
                return Credential(accessToken: token.accessToken, expiresAt: token.expiresAt, isOwn: false)
            case .failure(.denied):
                throw UsageAPIError.keychainDenied
            case .failure:
                throw UsageAPIError.notSignedIn
            }
        }
    }

    private static func request(_ url: URL, token: String, beta: String?) async throws -> (Data, Int) {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let beta {
            request.setValue(beta, forHTTPHeaderField: "anthropic-beta")
        }
        let (data, response) = try await URLSession.uncached.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func snapshot(from api: APIResponse) -> UsageSnapshot {
        let rows = (api.limits?.value ?? []).compactMap(\.value)
        var snapshot = UsageSnapshot(
            fetchedAt: Date(),
            // The named keys first; the limits[] rows stand in if the
            // endpoint ever stops sending them.
            session: window(api.five_hour) ?? window(rows.first { $0.kind == "session" }),
            weekly: window(api.seven_day) ?? window(rows.first { $0.kind == "weekly_all" }),
            weeklyOpus: window(api.seven_day_opus),
            weeklySonnet: window(api.seven_day_sonnet),
            extra: api.extra_usage.map {
                ExtraUsage(isEnabled: $0.is_enabled ?? false,
                           monthlyLimit: $0.monthly_limit,
                           usedCredits: $0.used_credits,
                           currency: $0.currency)
            },
            weeklyFable: window(scopedRow(model: "fable", in: rows))
                ?? window(api.seven_day_overage_included?.value)
        )
        // Anthropic leaves the 5-hour window out (null) until it starts. A
        // reading that reports any other window means it simply hasn't begun.
        let reportsOthers = [snapshot.weekly, snapshot.weeklyFable,
                             snapshot.weeklyOpus, snapshot.weeklySonnet].contains { $0 != nil }
        if snapshot.session == nil, reportsOthers {
            snapshot.session = UsageWindow(utilization: 0, resetsAt: nil)
        }
        return snapshot
    }

    /// The weekly row scoped to a model family ("Fable", "Fable 5.1"); the
    /// most used one when several match.
    private static func scopedRow(model family: String, in rows: [APILimit]) -> APILimit? {
        rows.filter {
            $0.kind == "weekly_scoped"
                && ($0.scope?.model?.display_name ?? "").lowercased().hasPrefix(family)
        }
        .max { ($0.percent ?? $0.utilization ?? 0) < ($1.percent ?? $1.utilization ?? 0) }
    }

    private static func window(_ api: APIWindow?) -> UsageWindow? {
        guard let api else { return nil }
        return UsageWindow(utilization: api.utilization, resetsAt: parseDate(api.resets_at))
    }

    private static func window(_ row: APILimit?) -> UsageWindow? {
        guard let row else { return nil }
        return UsageWindow(utilization: row.percent ?? row.utilization,
                           resetsAt: parseDate(row.resets_at))
    }

    private static func parseDate(_ string: String?) -> Date? {
        guard let string else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }
}

extension UsageAPI.TokenCache.Credential {
    init(_ tokens: ClaudeTokens) {
        self.init(accessToken: tokens.accessToken, expiresAt: tokens.expiresAt, isOwn: true)
    }
}
