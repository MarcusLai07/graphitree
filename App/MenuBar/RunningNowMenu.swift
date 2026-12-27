import SwiftUI

/// Running now in the menu bar's popover: one row with the total, and on a click every session in a
/// panel beside it. It watches its own monitor, so a new reading redraws this and not the plans.
struct RunningNowMenuRow: View {
    @StateObject private var monitor = RunningNowMonitor()
    @State private var isOpen = false
    /// When the panel last closed. Pressing the row closes an open panel before the row's own action
    /// runs, and that action mustn't open it again.
    @State private var closedAt: Date = .distantPast

    var body: some View {
        VStack(spacing: 0) {
            // Gone only once a reading found no list to show.
            if monitor.now != nil || !monitor.hasRead {
                Button {
                    isOpen = !isOpen && Date().timeIntervalSince(closedAt) > 0.3
                } label: {
                    MenuRow(icon: "memorychip", title: "Running Now", detail: monitor.now.map(RunningFigures.summary), opensBeside: true, isOpen: isOpen)
                }
                .disabled(monitor.now == nil)
                .accessibilityValue(isOpen ? "Shown" : "Hidden")
                .onChange(of: isOpen) { _, open in if !open { closedAt = Date() } }
                .help("The Claude Code sessions open on this Mac, and what each takes")
                .popover(isPresented: $isOpen, arrowEdge: .leading) {
                    if let now = monitor.now { RunningNowPanel(now: now, opens: monitor.hasClaudeApp) }
                }
            }
        }
        .measuring(monitor)
    }
}

/// The panel beside the menu: the Usage page's Running tab without tokens and cost, which are the page's.
struct RunningNowPanel: View {
    let now: RunningNow
    let opens: Bool
    var expanded: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                RunningNowList(now: now, spent: nil, titles: AnalyticsModel.claude.sessionTitles, opens: opens,
                               onOpen: { MenuBarStatusItem.shared.closePopover() }, expanded: expanded)
                    .padding(16)
            }
            .scrollBounceBehavior(.basedOnSize)
            // As tall as its rows, up to where it scrolls.
            .frame(maxHeight: 600)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            Button { MainWindow.show(.running) } label: {
                MenuRow(icon: "gauge.with.dots.needle.33percent", title: "Show in Usage, with Tokens and Cost")
            }
            .buttonStyle(.plain)
            .padding(6)
        }
        .frame(width: 580)
        .tint(Palette.gold)
        // The page's cards are drawn for its dark window, and the menu follows the Mac's own look.
        .preferredColorScheme(.dark)
    }
}
