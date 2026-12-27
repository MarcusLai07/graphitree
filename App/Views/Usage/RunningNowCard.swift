import AppKit
import SwiftUI

/// Measures the running sessions while Running now is on screen, and does nothing otherwise.
@MainActor
final class RunningNowMonitor: ObservableObject {
    @Published private(set) var now: RunningNow?
    /// Some of the window can be seen: it isn't covered, minimised or on another Space.
    @Published private(set) var windowShows = false
    /// The list hasn't been scrolled away. True until there's a list, or the first reading would never come.
    @Published var listShows = true
    /// The Claude app is on this Mac, so it opens the links.
    let hasClaudeApp = URL(string: "claude://claude.ai").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) } != nil

    var isOnScreen: Bool { windowShows && listShows }

    private static let interval: TimeInterval = 3
    private var before: ProcessTable?
    private weak var window: NSWindow?

    func watch(_ window: NSWindow) {
        self.window = window
        windowChanged()
    }

    func windowChanged() {
        let shows = window?.occlusionState.contains(.visible) == true
        if shows != windowShows { windowShows = shows }
    }

    /// Runs until its task is cancelled, as when the list goes out of sight.
    func run() async {
        while !Task.isCancelled {
            // After a while out of sight, the time since the last reading says nothing about now.
            let earlier = before.flatMap { Date().timeIntervalSince($0.at) < Self.interval * 3 ? $0 : nil }
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: RunningSessions.claudeAppID).map(\.processIdentifier)
            let (table, reading) = await Task.detached(priority: .utility) {
                let table = ProcessTable.read()
                return (table, RunningSessions.now(folder: RunningSessions.folder, apps: apps, table: table, before: earlier))
            }.value
            guard !Task.isCancelled else { return }
            before = table
            now = reading
            // Processor needs two readings, so the second comes sooner.
            try? await Task.sleep(for: .seconds(earlier == nil ? 1 : Self.interval))
        }
    }
}

/// Usage › Sessions › Running now: what Claude takes on this Mac at the moment, in all and per
/// session. It watches the monitor itself, so a new reading redraws this and not the page.
struct RunningNowCard: View {
    @ObservedObject var analytics: AnalyticsModel
    @StateObject private var monitor = RunningNowMonitor()
    @State private var spent: [String: SessionSpend] = [:]

    private struct SpendKey: Equatable {
        let loaded: Date?
        let sessions: Set<String>
    }

    private var spendKey: SpendKey {
        SpendKey(loaded: analytics.lastLoaded, sessions: Set(monitor.now?.sessions.compactMap(\.sessionID) ?? []))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let now = monitor.now {
                RunningNowList(now: now, spent: spent, titles: analytics.sessionTitles, opens: monitor.hasClaudeApp)
                    .padding(.bottom, 14)
                    .onScrollVisibilityChange(threshold: 0.01) { monitor.listShows = $0 }
                    .onDisappear { monitor.listShows = true }
            }
        }
        .frame(maxWidth: .infinity)
        // A moment later, because the window is reported while the view is being updated.
        .background(WindowReader { window in DispatchQueue.main.async { monitor.watch(window) } })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { _ in monitor.windowChanged() }
        .task(id: monitor.isOnScreen) {
            if monitor.isOnScreen { await monitor.run() }
        }
        .task(id: spendKey) {
            let samples = analytics.tokenSamples
            let sessions = spendKey.sessions
            let counted = await Task.detached(priority: .utility) { RunningSessions.spent(samples, by: sessions) }.value
            if !Task.isCancelled { spent = counted }
        }
    }
}

/// The list as it stands in one reading.
struct RunningNowList: View {
    let now: RunningNow
    /// Tokens and cost by Claude Code's session ID.
    let spent: [String: SessionSpend]
    /// Titles from the transcripts, for a session whose file has none.
    let titles: [String: String]
    let opens: Bool
    @State var expanded: Set<String> = []
    /// The rows' order while the pointer is over them, so none moves away under a click.
    @State private var held: [pid_t]?

    private static let cores = ProcessInfo.processInfo.activeProcessorCount
    private static let macMemory = ProcessInfo.processInfo.physicalMemory

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                SectionLabel("Running now")
                Spacer()
                if now.count > 0 {
                    Text("Processor is a share of one core, so it can pass 100%")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
            if now.count > 0 {
                totals
                rows
            } else if now.unread == 0 {
                note("No Claude Code session is running, and the Claude app is closed.")
            }
            if now.unread > 0 {
                note("\(now.unread) running session\(now.unread == 1 ? "" : "s") couldn't be read, so \(now.unread == 1 ? "it has" : "they have") no row. If the Claude app started \(now.unread == 1 ? "it, it's" : "them, they're") counted in its row.")
            }
        }
    }

    // MARK: In all

    private var totals: some View {
        StatStripPanel {
            StatTile(label: "Claude's memory", value: Self.memory(now.memory),
                     caption: "\(Self.percent(Double(now.memory) / Double(Self.macMemory) * 100)) of this Mac's \(Self.memory(Self.macMemory))")
            TileDivider()
            StatTile(label: "Claude's processor", value: Self.percent(now.processor),
                     caption: now.processor.map { "of one core · \(Self.percent($0 / Double(Self.cores))) of this Mac's \(Self.cores)" } ?? "measuring")
            TileDivider()
            StatTile(label: "Processes", value: now.count.formatted(), caption: counted)
        }
    }

    private var counted: String {
        let sessions = "\(now.sessions.count) session\(now.sessions.count == 1 ? "" : "s")"
        return now.app == nil ? sessions : "\(sessions) and the Claude app"
    }

    // MARK: Each one

    private var rows: some View {
        VStack(spacing: 0) {
            RunningColumns(tokens: "Tokens", cost: "Cost", processes: "Processes", processor: "Processor", memory: "Memory") {
                Text("Session")
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.tertiary)
            .padding(.trailing, RunningRow.openWidth)
            .padding(.bottom, 6)
            .help("Tokens and cost are since the session began")
            VStack(spacing: 0) {
                ForEach(now.sessions(inOrder: held)) { session in
                    Divider()
                    row(id: "\(session.id)", title: title(session), detail: detail(session), state: session.state, load: session.load,
                        spend: session.sessionID.flatMap { spent[$0] }, isSession: true, link: opens ? session.link : nil, itself: "the session itself")
                }
            }
            .onHover { held = $0 ? now.sessions(inOrder: held).map(\.id) : nil }
            if let app = now.app {
                Divider()
                row(id: "app", title: "Claude app", detail: "Its window and helpers, shared by every session in it", state: nil, load: app,
                    spend: nil, isSession: false, link: nil, itself: "the app itself")
            }
        }
        .designCard()
    }

    private func row(id: String, title: String, detail: String, state: RunningSession.State?, load: ProcessLoad, spend: SessionSpend?,
                     isSession: Bool, link: URL?, itself: String) -> some View {
        RunningRow(title: title, detail: detail, state: state, load: load, tokens: spend.map { compactTokens($0.tokens) } ?? (isSession ? "–" : ""),
                   cost: spend.map { costText($0.cost, unpriced: $0.unpriced) } ?? (isSession ? "–" : ""), link: link, itself: itself,
                   isExpanded: Binding { expanded.contains(id) } set: { isOpen in
                       if isOpen { expanded.insert(id) } else { expanded.remove(id) }
                   })
    }

    private func title(_ session: RunningSession) -> String {
        session.title ?? session.sessionID.map { titles[$0] ?? "Session \($0.prefix(8))" } ?? "Session in process \(session.id)"
    }

    private func detail(_ session: RunningSession) -> String {
        var parts: [String] = []
        if let folder = UsageSummary.projectPath(session.folder) { parts.append(UsageSummary.projectName(folder)) }
        switch session.state {
        case .busy: parts.append("Busy")
        case .idle: parts.append("Idle")
        case nil: break
        }
        // Only ever said when it's on: the file is Claude's own, and can't prove that it's off.
        if session.remoteControl { parts.append("Remote Control on") }
        return parts.joined(separator: " · ")
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Figures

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
}

/// The list's columns, so the heads, the rows and each breakdown line up.
private struct RunningColumns<Lead: View>: View {
    var tokens = ""
    var cost = ""
    let processes: String
    let processor: String
    let memory: String
    @ViewBuilder let lead: () -> Lead

    var body: some View {
        HStack(spacing: 10) {
            lead().frame(maxWidth: .infinity, alignment: .leading)
            Text(tokens).frame(width: 50, alignment: .trailing)
            Text(cost).frame(width: 62, alignment: .trailing)
            Text(processes).frame(width: 60, alignment: .trailing)
            Text(processor).frame(width: 60, alignment: .trailing)
            Text(memory).frame(width: 62, alignment: .trailing)
        }
        .lineLimit(1)
        .monospacedDigit()
    }
}

/// A session, or the Claude app: what it takes, and on a click each kind of process in it.
private struct RunningRow: View {
    let title: String
    let detail: String
    let state: RunningSession.State?
    let load: ProcessLoad
    let tokens: String
    let cost: String
    let link: URL?
    let itself: String
    @Binding var isExpanded: Bool
    @State private var hovering = false

    static let openWidth: CGFloat = 74

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button { isExpanded.toggle() } label: { summary }
                    .buttonStyle(.plain)
                    .accessibilityLabel(spoken)
                    .accessibilityValue(isExpanded ? "Processes shown" : "Processes hidden")
                    .help(isExpanded ? "Hide its processes" : "Show its processes")
                // As wide without a button, so the columns line up.
                ZStack(alignment: .trailing) {
                    Color.clear.frame(height: 1)
                    if let link {
                        Button("Open") { NSWorkspace.shared.open(link) }
                            .controlSize(.small)
                            .help("Open this session in the Claude app")
                            .accessibilityLabel("Open \(title) in the Claude app")
                    }
                }
                .frame(width: Self.openWidth)
            }
            if isExpanded { breakdown }
        }
        .background(hovering ? Color.primary.opacity(0.04) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
    }

    /// The row without its columns' heads, which VoiceOver doesn't read with it.
    private var spoken: String {
        var parts = [title, detail, "\(load.count) process\(load.count == 1 ? "" : "es")", RunningNowList.memory(load.memory)]
        if load.processor != nil { parts.append("\(RunningNowList.percent(load.processor)) of one core") }
        if tokens.contains(where: \.isNumber) { parts.append("\(tokens) tokens, \(cost)") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private var summary: some View {
        RunningColumns(tokens: tokens, cost: cost, processes: load.count.formatted(),
                       processor: RunningNowList.percent(load.processor), memory: RunningNowList.memory(load.memory)) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 10)
                Circle()
                    .fill(state == .busy ? Palette.jade : Palette.slate)
                    .frame(width: 7, height: 7)
                    .opacity(state == nil ? 0 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 12.5, weight: .semibold))
                    if !detail.isEmpty {
                        Text(detail).font(.system(size: 10.5)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .font(.system(size: 12))
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private var breakdown: some View {
        VStack(spacing: 5) {
            ForEach(load.parts) { part in
                RunningColumns(processes: part.count.formatted(), processor: RunningNowList.percent(part.processor), memory: RunningNowList.memory(part.memory)) {
                    HStack(spacing: 5) {
                        Text(part.name)
                        if part.isMain { Text(itself).foregroundStyle(.tertiary) }
                    }
                    .padding(.leading, 33)
                }
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.trailing, Self.openWidth)
        .padding(.bottom, 9)
    }
}
