import SwiftUI

// Usage › Running, drawn from made-up sessions and processes: nothing that runs on
// this Mac is read.
//
//   GraphitreeShots running <out.png> [-runningState full|first|none] [-width 1000] [-height 620]
//
// `full` has two rows open and one session that couldn't be read, `first` is before the second
// reading, and `none` is with nothing running.

@MainActor
func shootRunning(output: URL) async throws {
    let state = UserDefaults.standard.string(forKey: "runningState") ?? "full"
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-running-shot-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let now = Date()
    let started = Date(timeIntervalSince1970: 1_795_000_000)
    let startText = Date.VerbatimFormatStyle(format: "\(weekday: .abbreviated) \(month: .abbreviated) \(day: .defaultDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits) \(year: .defaultDigits)",
                                             locale: Locale(identifier: "en_US_POSIX"), timeZone: .gmt, calendar: Calendar(identifier: .gregorian)).format(started)
    var processes: [pid_t: ProcessReading] = [:], earlier: [pid_t: ProcessReading] = [:]
    /// `busy` is the share of a core it used over the two seconds between the readings.
    func process(_ pid: pid_t, under parent: pid_t, _ name: String, _ megabytes: Double, busy: Double) {
        func reading(_ cpu: TimeInterval) -> ProcessReading {
            ProcessReading(pid: pid, parent: parent, responsible: nil, name: name, started: started, memory: UInt64(megabytes * 1_048_576), cpu: cpu)
        }
        earlier[pid] = reading(10)
        processes[pid] = reading(10 + busy / 100 * 2)
    }
    func session(_ pid: pid_t, _ id: String, _ name: String, _ project: String, _ status: String, app: Bool = true, remote: Bool = false) throws {
        var file: [String: Any] = ["pid": Int(pid), "sessionId": id, "name": name, "cwd": "/Users/sam/Code/\(project)", "status": status, "procStart": startText]
        if app { file["hostSessionId"] = "local_\(UUID().uuidString.lowercased())" }
        if remote { file["bridgeSessionId"] = "session_made_up" }
        try JSONSerialization.data(withJSONObject: file).write(to: folder.appendingPathComponent("\(pid).json"))
    }

    if state != "none" {
        process(100, under: 1, "Claude", 412, busy: 6)
        for n in 0..<6 { process(pid_t(101 + n), under: 100, n < 3 ? "Claude Helper" : "Claude Helper (Renderer)", n < 3 ? 48 : 236, busy: 3) }
        try session(200, "a1", "Kiln firing schedule, with a title long enough that it has to be cut short somewhere", "kiln", "busy", remote: true)
        process(200, under: 100, "claude", 152, busy: 14)
        for n in 0..<9 { process(pid_t(201 + n), under: 200, "swift-frontend", 148, busy: 71) }
        process(215, under: 200, "xcodebuild", 118, busy: 4)
        process(216, under: 200, "zsh", 2, busy: 0)
        process(217, under: 200, "node", 96, busy: 0.2)
        try session(300, "b2", "Shop stock list", "shop", "idle", remote: true)
        process(300, under: 100, "claude", 121, busy: 0.5)
        process(301, under: 300, "node", 62, busy: 0)
        process(302, under: 301, "node", 34, busy: 0)
        try session(400, "c3", "Loom pattern import", "loom", "idle", app: false)
        process(400, under: 1, "claude", 134, busy: 0.4)
        try Data("{".utf8).write(to: folder.appendingPathComponent("500.json"))
        process(500, under: 100, "claude", 119, busy: 0)
    }
    let before = state == "first" ? nil : ProcessTable(at: now.addingTimeInterval(-2), processes: earlier)
    guard let running = RunningSessions.now(folder: folder, apps: [100], table: ProcessTable(at: now, processes: processes), before: before) else {
        throw ShotError(message: "the made-up sessions couldn't be read")
    }
    let spent = ["a1": SessionSpend(tokens: 1_840_000, cost: 41.2), "b2": SessionSpend(tokens: 212_000, cost: 3.18, unpriced: 2)]
    if state == "menu" {
        // The menu's row, lit as it is while its panel is open, and the panel.
        try await shootFirstRun(output: output) {
            AnyView(HStack(alignment: .top, spacing: 14) {
                PopoverChrome { RunningNowPanel(now: running, opens: true, expanded: ["200"]) }
                PopoverChrome {
                    VStack(spacing: 1) {
                        MenuRow(icon: "memorychip", title: "Running Now", detail: RunningFigures.summary(running), opensBeside: true, isOpen: true)
                        MenuRow(icon: "gauge.with.dots.needle.33percent", title: "Open Usage", shortcut: "⌘U")
                    }
                    .padding(6)
                    .frame(width: 320)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
        }
        return
    }
    try await shootFirstRun(output: output) {
        // In a hosting view of its own, as the tab has it.
        AnyView(OwnHostingView {
            ScrollView {
                RunningNowList(now: running, spent: spent, titles: [:], opens: true, expanded: state == "full" ? ["200", "app"] : [])
                    .padding(20)
            }
            .tint(Palette.gold)
        })
    }
}
