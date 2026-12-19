import Foundation

/// Antigravity's plan limits, read from agy (the Antigravity CLI) while it runs. The shapes are
/// agy's own, as the descriptors in its program give them; Google publishes neither.
///
/// While agy runs, it serves its language server on this Mac and writes where to reach it in
/// `~/.gemini/antigravity-cli/daemon/cli_<port>.json`: `pid`, `httpPort`, `httpsPort`,
/// `lsVersion`, `subclientType` and `csrfToken`, a pass the server asks for with every request. The
/// Antigravity app keeps a `daemon` folder too (`~/.gemini/antigravity`), read the same way. The
/// server's `GetUserQuotaSummary` answers with what agy's `/models` shows: groups of models, each
/// with buckets that say how much is left and when it resets.
///
/// Graphitree reads the file, never writes it, and sends its pass only to the port in the same
/// file, and only while the process the file names is alive: a dead agy's port may belong to
/// another program by now. Nothing from the file or the answers is kept but the reading.
enum AntigravityUsage {
    /// What the page says when a reading can't be had.
    enum Says {
        static let notRunning = "Antigravity's limits are read from agy while it runs. Open agy or the Antigravity app to read them."
        static let notAnswering = "agy didn't answer within five seconds. Graphitree tries again on the next refresh."
        static let turnedDown = "agy turned the request down. Quit agy and open it again."
        static let noBuckets = "Antigravity reports no limits for this account."
    }

    /// The plan's limits now, from the newest daemon file whose process is alive.
    static func limits(
        home: String,
        now: Date = Date(),
        isAlive: (Int32) -> Bool = processIsAlive,
        send: @Sendable (URLRequest) async throws -> (Data, Int) = post
    ) async -> Result<LimitReading, LimitProblem> {
        guard let daemon = liveDaemon(home: home, isAlive: isAlive) else { return .failure(.notRunning(Says.notRunning)) }
        do {
            let (data, status) = try await send(request("GetUserQuotaSummary", to: daemon))
            if let problem = problem(status: status) { return .failure(problem) }
            let result = Self.reading(summary: data, at: now)
            guard case .success(var fresh) = result else { return result }
            // The plan's name is a nicety: without it, the bars still stand.
            if let status = try? await send(request("GetUserStatus", to: daemon)), (200..<300).contains(status.1) {
                fresh.plan = planName(userStatus: status.0)
            }
            return .success(fresh)
        } catch let error as URLError where error.code == .cannotConnectToHost || error.code == .networkConnectionLost {
            return .failure(.notRunning(Says.notRunning))
        } catch is URLError {
            return .failure(.notRunning(Says.notAnswering))
        } catch {
            return .failure(.unreadable)
        }
    }

    // MARK: Finding agy

    /// agy's daemon folder, then the Antigravity app's.
    static func daemonFolders(home: String) -> [URL] {
        [home + "/.gemini/antigravity-cli/daemon", home + "/.gemini/antigravity/daemon"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    /// Where one running language server answers. The pass is never printed: `description` leaves it out.
    struct Daemon: CustomStringConvertible {
        let pid: Int32
        let port: Int
        let pass: String
        let modified: Date

        var description: String { "agy \(pid) on port \(port)" }
    }

    private struct DaemonFile: Decodable {
        let pid: Int32?
        let httpPort: Int?
        let csrfToken: String?
    }

    /// The newest daemon file with a port, a pass and a live process. Files of other shapes are
    /// skipped as if absent.
    static func liveDaemon(home: String, isAlive: (Int32) -> Bool) -> Daemon? {
        let manager = FileManager.default
        var found: [Daemon] = []
        for folder in daemonFolders(home: home) {
            let entries = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in entries where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                      let parsed = try? JSONDecoder().decode(DaemonFile.self, from: data),
                      let pid = parsed.pid, pid > 0,
                      let port = parsed.httpPort, (1...65535).contains(port),
                      let pass = parsed.csrfToken, !pass.isEmpty,
                      isAlive(pid) else { continue }
                let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                found.append(Daemon(pid: pid, port: port, pass: pass, modified: modified))
            }
        }
        return found.max { $0.modified < $1.modified }
    }

    /// Whether a process of this user's is running. agy runs as you, so another user's process,
    /// which answers EPERM, is never taken as agy.
    static func processIsAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0
    }

    // MARK: Asking agy

    static let service = "exa.language_server_pb.LanguageServerService"

    /// A Connect call to one of the language server's methods, with an empty request.
    static func request(_ method: String, to daemon: Daemon) -> URLRequest {
        // `localhost`, as Graphitree reaches Ollama: this Mac only. App Transport Security turns
        // down plain HTTP to an address such as 127.0.0.1 since macOS 14, but not to localhost.
        var request = URLRequest(url: URL(string: "http://localhost:\(daemon.port)/\(service)/\(method)")!, timeoutInterval: 5)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        // agy's program knows the pass under both names.
        request.setValue(daemon.pass, forHTTPHeaderField: "x-codeium-csrf-token")
        request.setValue(daemon.pass, forHTTPHeaderField: "x-antigravity-csrf-token")
        return request
    }

    /// Nothing from these requests is kept: no cookies, no cache.
    private static let network: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // Straight to agy on this Mac, never through a proxy, which would see the pass.
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration)
    }()

    @Sendable static func post(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await network.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// An answer's status as a problem; nil when it succeeded.
    static func problem(status: Int) -> LimitProblem? {
        switch status {
        case 200..<300: return nil
        case 401, 403: return .notRunning(Says.turnedDown)
        default: return .http(status)
        }
    }

    // MARK: The answer

    private struct Answer: Decodable {
        /// `exa.language_server_pb.RetrieveUserQuotaSummaryResponse`, which wraps Google's.
        struct Summary: Decodable {
            let response: Quota?
        }
        let summary: Summary?
    }

    /// `google.internal.cloud.code.v1internal.RetrieveUserQuotaSummaryResponse`.
    private struct Quota: Decodable {
        let groups: [Group]?
        let buckets: [Bucket]?
    }

    private struct Group: Decodable {
        let displayName: String?
        let buckets: [Bucket]?
    }

    /// `QuotaSummaryBucket`. `remainingFraction` and `remainingAmount` share a oneof, so a 0 is
    /// written; neither means the figure isn't known. `remainingAmount` is an int64, which JSON
    /// writes as a string.
    private struct Bucket: Decodable {
        let bucketId: String?
        let displayName: String?
        let window: String?
        let remainingFraction: Double?
        let remainingAmount: Int64?
        let disabled: Bool?
        let resetTime: String?

        private enum Keys: String, CodingKey {
            case bucketId, displayName, window, remainingFraction, remainingAmount, disabled, resetTime
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            bucketId = try? container.decodeIfPresent(String.self, forKey: .bucketId)
            displayName = try? container.decodeIfPresent(String.self, forKey: .displayName)
            window = try? container.decodeIfPresent(String.self, forKey: .window)
            remainingFraction = try? container.decodeIfPresent(Double.self, forKey: .remainingFraction)
            if let text = try? container.decodeIfPresent(String.self, forKey: .remainingAmount) {
                remainingAmount = Int64(text)
            } else {
                remainingAmount = try? container.decodeIfPresent(Int64.self, forKey: .remainingAmount)
            }
            disabled = try? container.decodeIfPresent(Bool.self, forKey: .disabled)
            resetTime = try? container.decodeIfPresent(String.self, forKey: .resetTime)
        }
    }

    /// The buckets as windows: each group's in agy's order, then any outside a group that no group
    /// already had. Disabled buckets are left out.
    /// A summary without its response is a shape Graphitree doesn't know, not a plan without limits.
    static func reading(summary data: Data, at now: Date) -> Result<LimitReading, LimitProblem> {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data), let quota = answer.summary?.response else {
            return .failure(.unreadable)
        }
        var windows: [LimitWindow] = []
        var seen = Set<String>()
        let grouped = (quota.groups ?? []).flatMap { group in (group.buckets ?? []).map { (group.displayName, $0) } }
        let loose = (quota.buckets ?? []).map { (String?.none, $0) }
        for (group, bucket) in grouped + loose where bucket.disabled != true {
            let found = window(bucket.window)
            let groupName = clean(group)
            let name = groupName ?? clean(bucket.displayName)
            // In a group, a bucket without a window is told apart by its own name.
            let label = found.label ?? (groupName == nil ? nil : clean(bucket.displayName))
            let id = clean(bucket.bucketId) ?? [name ?? "", label ?? ""].joined(separator: "/")
            guard seen.insert(id).inserted else { continue }
            let title = [name, label].compactMap { $0 }.joined(separator: " · ")
            windows.append(LimitWindow(
                id: id,
                title: title.isEmpty ? "Antigravity" : title,
                // Rounded to a ten-thousandth of a point, so 0.8 left is 20% used, not 19.999…, which
                // shows as 19%, even if agy works its fractions out in 32-bit floats.
                utilization: bucket.remainingFraction.map { min(100, max(0, ((1 - $0) * 100 * 1e4).rounded() / 1e4)) },
                resetsAt: bucket.resetTime.flatMap(date),
                span: found.span,
                detail: bucket.remainingFraction == nil ? bucket.remainingAmount.map { "\($0) left" } : nil
            ))
        }
        guard !windows.isEmpty else { return .failure(.noLimits(Says.noBuckets)) }
        // No bucket with a figure: the figure has moved to a name Graphitree doesn't know.
        guard windows.contains(where: { $0.utilization != nil || $0.detail != nil }) else { return .failure(.unreadable) }
        return .success(LimitReading(fetchedAt: now, windows: windows))
    }

    private static func clean(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// A bucket's window, which agy writes as free text, as a word for its title and its length for
    /// the pace: "weekly" or "604800s" is a week, "5h" five hours. A word Graphitree doesn't know
    /// keeps its own text and has no length.
    private static func window(_ text: String?) -> (label: String?, span: TimeInterval?) {
        guard let raw = clean(text) else { return (nil, nil) }
        let word = raw.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
        if word.hasSuffix("weekly") || word == "week" { return ("weekly", 7 * 86400) }
        if word.hasSuffix("daily") || word == "day" { return ("daily", 86400) }
        if word.hasSuffix("monthly") || word == "month" { return ("monthly", nil) }
        let units: [(suffixes: [String], seconds: Double)] = [
            (["s", "sec", "secs", "seconds"], 1), (["m", "min", "mins", "minutes"], 60),
            (["h", "hr", "hrs", "hour", "hours"], 3600), (["d", "day", "days"], 86400), (["w", "week", "weeks"], 7 * 86400),
        ]
        for unit in units {
            for suffix in unit.suffixes where word.hasSuffix(suffix) {
                // A year at most, so odd text ("infs", "1e99d") never becomes a length.
                guard let count = Double(word.dropLast(suffix.count)), count > 0,
                      count * unit.seconds <= 366 * 86400 else { continue }
                return label(seconds: count * unit.seconds)
            }
        }
        return (raw.lowercased(), nil)
    }

    private static func label(seconds: Double) -> (label: String?, span: TimeInterval?) {
        switch seconds {
        case 7 * 86400: return ("weekly", seconds)
        case 86400: return ("daily", seconds)
        case _ where seconds.truncatingRemainder(dividingBy: 86400) == 0: return ("\(Int(seconds / 86400))-day", seconds)
        case _ where seconds.truncatingRemainder(dividingBy: 3600) == 0: return ("\(Int(seconds / 3600))-hour", seconds)
        case _ where seconds.truncatingRemainder(dividingBy: 60) == 0: return ("\(Int(seconds / 60))-minute", seconds)
        default: return ("\(Int(seconds))-second", seconds)
        }
    }

    private static let iso = ISO8601DateFormatter()

    /// A Timestamp as JSON writes it, with up to nine digits of fraction, read to the second.
    private static func date(_ text: String) -> Date? {
        iso.date(from: text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
    }

    // MARK: The plan's name

    private struct Status: Decodable {
        struct User: Decodable {
            struct Tier: Decodable { let name: String? }
            let userTier: Tier?
        }
        let userStatus: User?
    }

    /// The user tier's name in `GetUserStatus`'s answer, as agy's `/models` shows it, without the
    /// tool's own name, which shows beside it: "Antigravity Starter Quota" is "Starter Quota". Only
    /// that is decoded: the answer also holds the account's name and email, which are never read.
    private static func planName(userStatus data: Data) -> String? {
        guard let name = clean((try? JSONDecoder().decode(Status.self, from: data))?.userStatus?.userTier?.name) else { return nil }
        return clean(name.hasPrefix("Antigravity ") ? String(name.dropFirst("Antigravity ".count)) : name)
    }
}
