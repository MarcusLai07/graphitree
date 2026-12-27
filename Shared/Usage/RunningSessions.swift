import Darwin
import Foundation

// The Claude Code sessions open on this Mac and what each one takes, for Usage › Running and
// the menu bar's menu. Claude Code keeps a small file per running session in ~/.claude/sessions,
// named after its process; the kernel says what each process takes. Both are only read.
//
// The files are Claude's own and undocumented, so each is held against the live process before it's
// believed, and what can't be checked is counted as unread rather than shown.

/// One process, as the kernel reports it.
struct ProcessReading: Equatable, Sendable {
    let pid: pid_t
    let parent: pid_t
    /// The process macOS holds responsible for it, which stays the same when its parent ends. Nil when macOS doesn't say.
    let responsible: pid_t?
    let name: String
    let started: Date
    /// Its physical footprint in bytes: what `top` calls MEM and Activity Monitor calls Memory.
    let memory: UInt64
    /// Processor time since it started, in seconds.
    let cpu: TimeInterval
}

/// Every process of this user at one moment.
struct ProcessTable: Sendable {
    let at: Date
    let processes: [pid_t: ProcessReading]

    /// Reads them all, in a few milliseconds. Other users' processes can't be read and are left out.
    static func read() -> ProcessTable {
        let at = Date()
        var pids = [pid_t](repeating: 0, count: Int(max(proc_listallpids(nil, 0), 0)) + 50)
        // On its own line: the call fills the array, and only then is it cut to length.
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var timebase = mach_timebase_info()
        mach_timebase_info(&timebase)
        let secondsPerTick = Double(timebase.numer) / Double(max(timebase.denom, 1)) / 1e9
        var processes: [pid_t: ProcessReading] = [:]
        for pid in pids.prefix(Int(max(count, 0))) where pid > 0 {
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { continue }
            var usage = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            guard result == 0 else { continue }
            processes[pid] = ProcessReading(
                pid: pid, parent: pid_t(info.pbi_ppid), responsible: responsible(for: pid), name: text(info.pbi_name) ?? text(info.pbi_comm) ?? "Process \(pid)",
                started: Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6),
                memory: usage.ri_phys_footprint, cpu: Double(usage.ri_user_time + usage.ri_system_time) * secondsPerTick)
        }
        return ProcessTable(at: at, processes: processes)
    }

    private typealias Responsible = @convention(c) (pid_t) -> pid_t

    /// macOS exports this without a header, so it's looked up by name (checked on macOS 27.3).
    /// Without it, a process whose parent ended isn't counted.
    private static let responsibleFunction: Responsible? = {
        let anyImage = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT, which Swift doesn't import
        return dlsym(anyImage, "responsibility_get_pid_responsible_for_pid").map { unsafeBitCast($0, to: Responsible.self) }
    }()

    private static func responsible(for pid: pid_t) -> pid_t? {
        responsibleFunction.map { $0(pid) }.flatMap { $0 > 0 ? $0 : nil }
    }

    /// A C string kept in a fixed-size tuple.
    private static func text<T>(_ tuple: T) -> String? {
        let text = withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return text.isEmpty ? nil : text
    }

    /// How busy a process has been since `before`, as a share of one core in percent. Nil without
    /// an earlier table.
    func processor(of process: ProcessReading, since before: ProcessTable?) -> Double? {
        guard let before else { return nil }
        let wall = at.timeIntervalSince(before.at)
        guard wall > 0 else { return nil }
        // A process ID is used again once its process ends, so the start time has to match too.
        if let earlier = before.processes[process.pid], earlier.started == process.started {
            return max(0, process.cpu - earlier.cpu) / wall * 100
        }
        return process.started >= before.at ? process.cpu / wall * 100 : 0
    }
}

/// What a group of processes takes together, and each kind of process in it.
struct ProcessLoad: Equatable, Sendable {
    struct Part: Equatable, Identifiable, Sendable {
        /// The process the others run under, on a line of its own. Helpers share one line per name.
        let isMain: Bool
        let name: String
        var count = 0
        var memory: UInt64 = 0
        var processor: Double?
        var id: String { (isMain ? "main " : "helper ") + name }
    }

    private(set) var memory: UInt64 = 0
    /// A share of one core in percent, so several busy processes pass 100. Nil until there are two readings.
    private(set) var processor: Double?
    private(set) var count = 0
    /// The main process first, then its helpers, most memory first.
    private(set) var parts: [Part] = []

    init(_ processes: [ProcessReading], main: Set<pid_t>, table: ProcessTable, before: ProcessTable?) {
        var parts: [String: Part] = [:]
        for process in processes {
            let busy = table.processor(of: process, since: before)
            var part = Part(isMain: main.contains(process.pid), name: process.name)
            part = parts[part.id] ?? part
            part.count += 1
            part.memory += process.memory
            part.processor = Self.sum(part.processor, busy)
            parts[part.id] = part
            count += 1
            memory += process.memory
            processor = Self.sum(processor, busy)
        }
        self.parts = parts.values.sorted {
            if $0.isMain != $1.isMain { return $0.isMain }
            return $0.memory == $1.memory ? $0.name < $1.name : $0.memory > $1.memory
        }
    }

    static func sum(_ one: Double?, _ other: Double?) -> Double? {
        guard let one, let other else { return one ?? other }
        return one + other
    }
}

/// A Claude Code session whose process is running.
struct RunningSession: Equatable, Identifiable, Sendable {
    enum State: String, Sendable { case busy, idle }

    /// Its process.
    let id: pid_t
    /// Claude Code's own ID, which its transcripts carry.
    let sessionID: String?
    let title: String?
    let folder: String?
    let state: State?
    /// Remote Control is on. False also when the file doesn't say, so false is never shown as "off".
    let remoteControl: Bool
    /// Opens it in the Claude app. Nil for a session that app didn't start, such as one in a terminal.
    let link: URL?
    /// Its process and everything it started.
    let load: ProcessLoad
}

/// What Claude takes on this Mac right now.
struct RunningNow: Equatable, Sendable {
    /// Most memory first.
    let sessions: [RunningSession]
    /// The Claude app's own processes, its sessions left out. Nil when it's closed.
    let app: ProcessLoad?
    /// Running sessions whose file couldn't be read or checked. They have no row, and the ones in
    /// the Claude app are counted with it.
    let unread: Int

    private var loads: [ProcessLoad] { sessions.map(\.load) + (app.map { [$0] } ?? []) }
    var memory: UInt64 { loads.reduce(0) { $0 + $1.memory } }
    var processor: Double? { loads.reduce(nil) { ProcessLoad.sum($0, $1.processor) } }
    var count: Int { loads.reduce(0) { $0 + $1.count } }

    /// The sessions in an order they had before, with new ones last, or most memory first without one.
    func sessions(inOrder order: [pid_t]?) -> [RunningSession] {
        guard let order else { return sessions }
        let places = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let known = sessions.filter { places[$0.id] != nil }.sorted { places[$0.id]! < places[$1.id]! }
        return known + sessions.filter { places[$0.id] == nil }
    }
}

/// What a session has used since it began.
struct SessionSpend: Equatable, Sendable {
    /// In + out, as the Sessions page counts a session's tokens.
    var tokens = 0
    var cost: Double = 0
    var unpriced = 0
}

/// How the figures read, on the Usage page and in the menu.
enum RunningFigures {
    /// "1.69 GB", "215 MB": in 1,024s, as Activity Monitor and `top` count.
    static func memory(_ bytes: UInt64) -> String {
        let megabytes = Double(bytes) / 1_048_576
        if megabytes < 1000 { return "\(Int(megabytes.rounded())) MB" }
        let gigabytes = megabytes / 1024
        return gigabytes.rounded() == gigabytes ? "\(Int(gigabytes)) GB" : String(format: "%.2f GB", gigabytes)
    }

    /// "62%", "0.5%", and "–" before there's anything to say.
    static func percent(_ share: Double?) -> String {
        guard let share else { return "–" }
        return share < 9.95 ? String(format: "%.1f%%", share) : "\(Int(share.rounded()))%"
    }

    /// The whole reading in a few words, for a menu's row: "11 sessions · 6.24 GB". A session that
    /// couldn't be read runs all the same, so it counts.
    static func summary(_ now: RunningNow) -> String {
        guard now.count > 0 else { return now.unread > 0 ? "Couldn't be read" : "Nothing running" }
        let running = now.sessions.count + now.unread
        let what = running == 0 ? "Only the app" : "\(running) session\(running == 1 ? "" : "s")"
        return "\(what) · \(memory(now.memory))"
    }
}

enum RunningSessions {
    static let claudeAppID = "com.anthropic.claudefordesktop"

    static var folder: URL { ClaudeTranscripts.claudeFolder.appendingPathComponent("sessions", isDirectory: true) }

    /// The sessions in `folder` that run in `table`, and the Claude app, whose processes are `apps`.
    /// `before` is an earlier table, to tell how busy each has been since. Nil without the folder.
    static func now(folder: URL, apps: [pid_t], table: ProcessTable, before: ProcessTable?) -> RunningNow? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        var files: [pid_t: [String: Any]] = [:]
        var unread = 0
        // Only `<process>.json`: the .key files beside them are private and never opened.
        for name in names where name.hasSuffix(".json") {
            guard let pid = pid_t(name.dropLast(5)), let process = table.processes[pid] else { continue }
            // Read again before giving up: Claude Code may have been in the middle of writing it.
            let url = folder.appendingPathComponent(name)
            guard let file = contents(of: url) ?? contents(of: url), let started = (file["procStart"] as? String).flatMap(startTime) else {
                unread += 1
                continue
            }
            if abs(process.started.timeIntervalSince(started)) < 2 {
                files[pid] = file
            } else if process.name == "claude" {
                // Another process with the number of a session that ended is dropped, but Claude Code
                // itself is more likely a start time written in a new way.
                unread += 1
            }
        }

        let apps = Set(apps).filter { table.processes[$0] != nil }
        /// The nearest session or app at or above a process.
        func owner(above start: pid_t) -> pid_t? {
            var pid = start
            for _ in 0..<100 {
                if files[pid] != nil || apps.contains(pid) { return pid }
                guard let parent = table.processes[pid]?.parent else { return nil }
                pid = parent
            }
            return nil
        }
        /// The same for a process whose parent ended, by way of the one macOS holds responsible for
        /// it. That one has to be the older, or its number was used again.
        func looseOwner(of process: ProcessReading) -> pid_t? {
            guard let pid = process.responsible, let responsible = table.processes[pid], responsible.started <= process.started else { return nil }
            return owner(above: pid)
        }
        // Each process goes to one owner, so none is counted twice.
        var groups: [pid_t: [ProcessReading]] = [:]
        for process in table.processes.values {
            if let owner = owner(above: process.pid) ?? looseOwner(of: process) { groups[owner, default: []].append(process) }
        }

        var sessions: [RunningSession] = []
        for (pid, file) in files {
            let load = ProcessLoad(groups[pid] ?? [], main: [pid], table: table, before: before)
            sessions.append(session(pid, file, load: load))
        }
        sessions.sort { (one: RunningSession, other: RunningSession) -> Bool in
            if one.load.memory != other.load.memory { return one.load.memory > other.load.memory }
            return one.id < other.id
        }
        let app = apps.isEmpty ? nil : ProcessLoad(apps.flatMap { groups[$0] ?? [] }, main: apps, table: table, before: before)
        return RunningNow(sessions: sessions, app: app, unread: unread)
    }

    private static func contents(of file: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func session(_ pid: pid_t, _ file: [String: Any], load: ProcessLoad) -> RunningSession {
        /// A field left out, empty or of another kind is nil.
        func field(_ name: String) -> String? {
            guard let text = file[name] as? String, !text.isEmpty else { return nil }
            return text
        }
        let state: RunningSession.State? = field("status").flatMap { RunningSession.State(rawValue: $0) }
        let hasBridge: Bool = field("bridgeSessionId") != nil
        let link: URL? = link(hostSessionID: field("hostSessionId"))
        return RunningSession(id: pid, sessionID: field("sessionId"), title: field("name"), folder: field("cwd"), state: state,
                              remoteControl: hasBridge, link: link, load: load)
    }

    /// "Tue Dec  1 08:00:00 2026", as `ps` prints it. It's in UTC, which the file doesn't say.
    private static func startTime(_ text: String) -> Date? {
        startTimes.date(from: text.split(separator: " ").joined(separator: " "))
    }

    private static let startTimes: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter
    }()

    /// The Claude app's own link to one of its sessions, `local_` and a UUID. Anything else in the
    /// file makes no link, so nothing odd is ever opened.
    static func link(hostSessionID: String?) -> URL? {
        guard let id = hostSessionID, id.hasPrefix("local_"), UUID(uuidString: String(id.dropFirst(6))) != nil else { return nil }
        return URL(string: "claude://claude.ai/epitaxy/\(id)")
    }

    /// What each of `sessions` has used, from every call in the transcripts.
    static func spent(_ samples: [TokenSample], by sessions: Set<String>) -> [String: SessionSpend] {
        var spent: [String: SessionSpend] = [:]
        for sample in samples where sessions.contains(sample.sessionID) {
            spent[sample.sessionID, default: SessionSpend()].tokens += sample.input + sample.output
            spent[sample.sessionID]?.cost += sample.cost ?? 0
            if sample.isUnpriced { spent[sample.sessionID]?.unpriced += 1 }
        }
        return spent
    }
}
