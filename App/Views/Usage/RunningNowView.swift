import AppKit
import SwiftUI

/// Measures the running sessions while they're on screen, and does nothing otherwise. A view that
/// shows them has one of its own, and starts it with `measuring(_:)`.
@MainActor
final class RunningNowMonitor: ObservableObject {
    @Published private(set) var now: RunningNow?
    /// Without this, no reading yet looks like none to be had.
    @Published private(set) var hasRead = false
    /// Some of the window can be seen: it isn't covered, minimised or on another Space.
    @Published private(set) var isOnScreen = false
    /// The Claude app is on this Mac, so it opens the links.
    let hasClaudeApp = URL(string: "claude://claude.ai").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) } != nil

    private static let interval: TimeInterval = 3
    private var before: ProcessTable?
    private weak var window: NSWindow?

    func watch(_ window: NSWindow) {
        self.window = window
        windowChanged()
    }

    func windowChanged() {
        let shows = window?.occlusionState.contains(.visible) == true
        if shows != isOnScreen { isOnScreen = shows }
    }

    /// Runs until its task is cancelled, as when the window goes out of sight.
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
            if !hasRead { hasRead = true }
            // Processor needs two readings, so the second comes sooner.
            try? await Task.sleep(for: .seconds(earlier == nil ? 1 : Self.interval))
        }
    }
}

extension View {
    /// Keeps `monitor` reading while the window this view is in can be seen.
    func measuring(_ monitor: RunningNowMonitor) -> some View {
        // A moment later, because the window is reported while the view is being updated.
        background(WindowReader { window in DispatchQueue.main.async { monitor.watch(window) } })
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { _ in monitor.windowChanged() }
            .task(id: monitor.isOnScreen) {
                if monitor.isOnScreen { await monitor.run() }
            }
    }
}

/// A view in a hosting view of its own, filling the space it's given. SwiftUI lays out the whole
/// hosting view when anything in it changes, so what changes every few seconds goes in one apart
/// from the window's.
struct OwnHostingView<Content: View>: NSViewRepresentable {
    @ViewBuilder let content: Content

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let view = NSHostingView(rootView: content)
        view.sizingOptions = []
        view.safeAreaRegions = []
        return view
    }

    func updateNSView(_ view: NSHostingView<Content>, context: Context) {
        view.rootView = content
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSHostingView<Content>, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

/// Usage › Running: what Claude takes on this Mac at the moment, in all and per session.
struct RunningNowView: View {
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
        ScrollView {
            Group {
                if let now = monitor.now {
                    RunningNowList(now: now, spent: spent, titles: analytics.sessionTitles, opens: monitor.hasClaudeApp)
                } else if monitor.hasRead {
                    EmptyStateView(icon: "memorychip", title: "No list of running sessions",
                                   message: "Claude Code keeps one in ~/.claude/sessions while it runs, and there's none on this Mac.")
                        .designCard()
                }
            }
            .frame(maxWidth: .infinity)
            .padding(20)
        }
        .measuring(monitor)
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
    /// Tokens and cost by Claude Code's session ID. Nil leaves their columns out, as in the menu.
    let spent: [String: SessionSpend]?
    /// Titles from the transcripts, for a session whose file has none.
    let titles: [String: String]
    let opens: Bool
    /// Run as a session is opened in the Claude app.
    var onOpen: () -> Void = {}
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
            StatTile(label: "Claude's memory", value: RunningFigures.memory(now.memory),
                     caption: "\(RunningFigures.percent(Double(now.memory) / Double(Self.macMemory) * 100)) of this Mac's \(RunningFigures.memory(Self.macMemory))")
            TileDivider()
            StatTile(label: "Claude's processor", value: RunningFigures.percent(now.processor),
                     caption: now.processor.map { "of one core · \(RunningFigures.percent($0 / Double(Self.cores))) of this Mac's \(Self.cores)" } ?? "measuring")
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
            RunningColumns(spend: spent == nil ? nil : ("Tokens", "Cost"), processes: "Processes", processor: "Processor", memory: "Memory") {
                Text("Session")
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(.tertiary)
            .padding(.trailing, RunningRow.openWidth)
            .padding(.bottom, 6)
            .help(spent == nil ? "" : "Tokens and cost are since the session began")
            VStack(spacing: 0) {
                ForEach(now.sessions(inOrder: held)) { session in
                    Divider()
                    row(id: "\(session.id)", title: title(session), detail: detail(session), state: session.state, load: session.load,
                        spend: spent.map { spent in words(session.sessionID.flatMap { spent[$0] }) }, link: opens ? session.link : nil, itself: "the session itself")
                }
            }
            .onHover { held = $0 ? now.sessions(inOrder: held).map(\.id) : nil }
            if let app = now.app {
                Divider()
                row(id: "app", title: "Claude app", detail: "Its window and helpers, shared by every session in it", state: nil, load: app,
                    spend: spent == nil ? nil : ("", ""), link: nil, itself: "the app itself")
            }
        }
        .designCard()
    }

    private func row(id: String, title: String, detail: String, state: RunningSession.State?, load: ProcessLoad, spend: (tokens: String, cost: String)?,
                     link: URL?, itself: String) -> some View {
        RunningRow(title: title, detail: detail, state: state, load: load, spend: spend, link: link, onOpen: onOpen, itself: itself,
                   isExpanded: Binding { expanded.contains(id) } set: { isOpen in
                       if isOpen { expanded.insert(id) } else { expanded.remove(id) }
                   })
    }

    private func words(_ spend: SessionSpend?) -> (tokens: String, cost: String) {
        spend.map { (compactTokens($0.tokens), costText($0.cost, unpriced: $0.unpriced)) } ?? ("–", "–")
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
}

/// The list's columns, so the heads, the rows and each breakdown line up.
private struct RunningColumns<Lead: View>: View {
    /// Nil leaves both columns out.
    let spend: (tokens: String, cost: String)?
    let processes: String
    let processor: String
    let memory: String
    @ViewBuilder let lead: () -> Lead

    var body: some View {
        HStack(spacing: 10) {
            lead().frame(maxWidth: .infinity, alignment: .leading)
            if let spend {
                Text(spend.tokens).frame(width: 50, alignment: .trailing)
                Text(spend.cost).frame(width: 62, alignment: .trailing)
            }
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
    let spend: (tokens: String, cost: String)?
    let link: URL?
    let onOpen: () -> Void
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
                        Button("Open") {
                            onOpen()
                            NSWorkspace.shared.open(link)
                        }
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
        var parts = [title, detail, "\(load.count) process\(load.count == 1 ? "" : "es")", RunningFigures.memory(load.memory)]
        if load.processor != nil { parts.append("\(RunningFigures.percent(load.processor)) of one core") }
        if let spend, spend.tokens.contains(where: \.isNumber) { parts.append("\(spend.tokens) tokens, \(spend.cost)") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private var summary: some View {
        RunningColumns(spend: spend, processes: load.count.formatted(),
                       processor: RunningFigures.percent(load.processor), memory: RunningFigures.memory(load.memory)) {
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
                RunningColumns(spend: spend == nil ? nil : ("", ""), processes: part.count.formatted(), processor: RunningFigures.percent(part.processor), memory: RunningFigures.memory(part.memory)) {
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
