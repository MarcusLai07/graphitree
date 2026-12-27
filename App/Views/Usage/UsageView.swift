import SwiftUI

enum UsageTab: String, CaseIterable, Identifiable {
    case overview, running, requests, sessions, context

    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return "Overview"
        case .running: return "Running"
        case .requests: return "Requests"
        case .sessions: return "Sessions"
        case .context: return "Context"
        }
    }
}

/// The Usage page: a plan's limits (always "now") and its coding tool's activity on this Mac, for
/// each tool AI Models lists under Connected, laid out as Claude Usage's window, which follows
/// Magpie's. The provider switch sits in the header, then one toolbar row (tabs, period, refresh,
/// the period's cost), then the tab.
struct UsageView: View {
    @ObservedObject private var refresher = UsageRefresher.shared
    @ObservedObject private var claudeTrends = TrendModel.claude
    @ObservedObject private var codexTrends = TrendModel.codex
    @ObservedObject private var claudeAnalytics = AnalyticsModel.claude
    @ObservedObject private var codexAnalytics = AnalyticsModel.codex
    @ObservedObject private var geminiAnalytics = AnalyticsModel.gemini
    @ObservedObject private var antigravityAnalytics = AnalyticsModel.antigravity
    @ObservedObject private var copilotAnalytics = AnalyticsModel.copilot
    @ObservedObject private var opencodeAnalytics = AnalyticsModel.opencode
    @ObservedObject private var geminiLimits = ToolLimitsModel.gemini
    @ObservedObject private var antigravityLimits = ToolLimitsModel.antigravity
    @ObservedObject private var copilotLimits = ToolLimitsModel.copilot
    @ObservedObject private var opencodeLimits = ToolLimitsModel.opencode
    @ObservedObject private var router = AppRouter.shared
    @ObservedObject private var shown = ShownProviders.shared

    /// Opens AI Models, where tools are connected.
    var openModels: () -> Void = {}

    @AppStorage(ClaudeUsageStore.Key.provider) private var savedProvider: UsageProvider = .claude
    @AppStorage(ClaudeUsageStore.Key.showLeft) private var showLeft = false
    @AppStorage(ClaudeUsageStore.Key.hideAccount) private var hideAccount = false
    @AppStorage(ClaudeUsageStore.Key.period) private var period: UsagePeriod = .week
    @AppStorage(ClaudeUsageStore.Key.trendRange) private var trendRange: TrendRange = .cycle
    @State private var tab: UsageTab = UsageView.startTab
    @State private var sessionFilter: String?
    @State private var editingRange = false
    /// Bumped when the custom range changes, to redraw what depends on it.
    @State private var rangeTick = 0

    /// `-usageTab requests` opens a tab at launch, for screenshots.
    private static var startTab: UsageTab {
        UserDefaults.standard.string(forKey: "usageTab").flatMap(UsageTab.init(rawValue:)) ?? .overview
    }

    /// The provider picked on the switch, or the first shown one when it isn't shown any more.
    private var provider: UsageProvider { shown.pick(savedProvider) ?? savedProvider }

    private var analytics: AnalyticsModel {
        switch provider {
        case .claude: return claudeAnalytics
        case .codex: return codexAnalytics
        case .gemini: return geminiAnalytics
        case .antigravity: return antigravityAnalytics
        case .copilot: return copilotAnalytics
        case .opencode: return opencodeAnalytics
        }
    }

    /// Gemini CLI's, Antigravity's, Copilot's or OpenCode's limits; nil for Claude and Codex.
    private var toolLimits: ToolLimitsModel? {
        switch provider {
        case .gemini: return geminiLimits
        case .antigravity: return antigravityLimits
        case .copilot: return copilotLimits
        case .opencode: return opencodeLimits
        case .claude, .codex: return nil
        }
    }

    /// The plan's limits as they stand now: Claude's last reading, or Codex's last logged one.
    /// The other tools' windows aren't Claude's, so they have no session pill.
    private var limits: UsageSnapshot? {
        switch provider {
        case .claude: return refresher.snapshot
        case .codex: return codexAnalytics.limits?.asOf(Date())
        case .gemini, .antigravity, .copilot, .opencode: return nil
        }
    }

    /// When the weekly allowance of the tool on screen resets next, for the Weekly period. Read
    /// before `asOf`, which forgets a reset once it's passed: the period rolls it on by itself.
    private var weeklyReset: Date? {
        switch provider {
        case .claude: return refresher.snapshot?.weekly?.resetsAt
        case .codex: return codexAnalytics.limits?.weekly?.resetsAt
        case .gemini, .antigravity, .copilot, .opencode:
            return toolLimits?.reading?.windows.first { abs(($0.span ?? 0) - UsagePeriod.weekLength) < 3600 }?.resetsAt
        }
    }

    /// Running reads Claude Code's own list of its sessions and Context tunes its settings, so only
    /// Claude has them. A tool whose calls Graphitree doesn't read has only its limits.
    private var tabs: [UsageTab] {
        if !provider.hasCalls { return [.overview] }
        return provider == .claude ? UsageTab.allCases : UsageTab.allCases.filter { $0 != .context && $0 != .running }
    }

    private var shownTab: UsageTab { tabs.contains(tab) ? tab : .overview }

    private var subtitle: String {
        if shown.providers.isEmpty { return "Plan limits and activity for the AI tools you've connected" }
        switch provider {
        case .claude: return "Claude's plan limits, and what Claude Code used on this Mac"
        case .codex: return "Codex's plan limits and what it used on this Mac, from its own logs"
        case .gemini: return "Gemini's plan limits, and what Gemini CLI used on this Mac"
        case .antigravity: return "Antigravity's limits, read from agy while it runs"
        case .copilot: return "Copilot's premium requests, and what Copilot CLI used on this Mac"
        case .opencode: return "What OpenCode used on this Mac, with the cost it recorded"
        }
    }

    var body: some View {
        // The Weekly period follows the tool on screen. Set before anything below reads a period.
        let _ = UsagePeriod.weeklyReset = weeklyReset
        VStack(spacing: 0) {
            PanelHeader(title: "Usage", subtitle: subtitle) {
                HStack(spacing: 10) {
                    Button {
                        router.showsUsageSettings = true
                    } label: {
                        Label("Menu Bar & Alerts", systemImage: "menubar.rectangle")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(SoftButtonStyle())
                    .help("The menu bar item, desktop widgets and notifications")
                    if shown.providers.count > 1 { providerSwitch }
                }
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            if shown.providers.isEmpty {
                nothingConnected
            } else {
                toolbar
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                Rectangle().fill(Palette.hairline).frame(height: 1)
                // A new provider starts its tabs afresh: a filter on one's sessions would hide the other's.
                content
                    .id("\(provider.rawValue)-\(rangeTick)")
            }
        }
        .environmentObject(refresher)
        // Claude's readings borrow Claude Code's sign-in, which can raise the keychain prompt, so
        // they start only once Claude is shown.
        .onAppear {
            shown.refresh()
            if provider == .claude, shown.contains(.claude) { refresher.start() }
        }
        .onChange(of: provider) { _, new in
            sessionFilter = nil
            if new == .claude, shown.contains(.claude) { refresher.start() }
        }
        .onChange(of: router.usageTab, initial: true) { _, wanted in
            guard let wanted else { return }
            tab = wanted
            router.usageTab = nil
        }
        .task(id: reloadKey) { if !shown.providers.isEmpty { await keepCurrent() } }
        .sheet(isPresented: $router.showsUsageSettings) {
            UsageSettingsView()
        }
    }

    /// Claude: each reading may have added a history sample, and Claude Code new transcript lines.
    /// Codex: its logs change as it runs, so they're read again every minute while shown.
    private var reloadKey: String {
        provider == .claude ? "claude-\(refresher.snapshot?.fetchedAt.timeIntervalSince1970 ?? 0)" : provider.rawValue
    }

    private func keepCurrent() async {
        switch provider {
        case .claude:
            await claudeTrends.reload()
            // Reopening the panel within a minute of a scan shows that scan as it is.
            await claudeAnalytics.reload(maxAge: 60)
        case .codex:
            while !Task.isCancelled {
                await codexAnalytics.reload(maxAge: 30)
                await codexTrends.reload(samples: codexAnalytics.limitHistory)
                try? await Task.sleep(for: .seconds(60))
            }
        case .gemini, .antigravity, .copilot, .opencode:
            // Their logs change as they run; their limits are read with the menu bar's, at most
            // once a minute.
            while !Task.isCancelled {
                await analytics.reload(maxAge: 30)
                await toolLimits?.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// No tool is listed under Connected in AI Models, so there's no usage to show.
    private var nothingConnected: some View {
        VStack(spacing: 10) {
            Image(systemName: "gauge.with.dots.needle.0percent")
                .font(.system(size: 28))
                .foregroundStyle(Palette.gold)
            Text("No AI tool connected")
                .font(.system(size: 15, weight: .semibold))
            Text("Usage shows the plan limits and activity of the tools AI Models lists under Connected. Connect one there, and its usage shows here.")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button("Open AI Models", action: openModels)
                .buttonStyle(GoldButtonStyle())
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private var providerSwitch: some View {
        Picker("Provider", selection: Binding(get: { provider }, set: { savedProvider = $0 })) {
            ForEach(shown.providers) { Text($0.name).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .help("Whose plan and usage to show")
    }

    // MARK: Toolbar

    @ViewBuilder
    private var toolbar: some View {
        if !provider.hasCalls {
            // Only limits: no tabs or periods, which would only ever be empty.
            HStack(spacing: 10) {
                Spacer(minLength: 8)
                trailing
            }
        } else {
            callsToolbar
        }
    }

    @ViewBuilder
    private var callsToolbar: some View {
        if shownTab == .running {
            // It's always now, so a period and its cost have nothing to say here.
            HStack(spacing: 10) {
                tabPicker
                Spacer(minLength: 8)
                limitStatus
            }
            .frame(minHeight: 30)
        } else {
            periodToolbar
        }
    }

    private var periodToolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                tabPicker
                periodControls
                Spacer(minLength: 8)
                trailing
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    tabPicker
                    Spacer(minLength: 8)
                    trailing
                }
                periodControls
            }
        }
    }

    private var tabPicker: some View {
        PillTabs(options: tabs.map { ($0, $0.title) }, selection: Binding(get: { shownTab }, set: { tab = $0 }))
    }

    private var periodControls: some View {
        HStack(spacing: 6) {
            PillTabs(options: UsagePeriod.allCases.map { ($0, $0.title) }, selection: $period)
            if period == .weekly {
                Label(weeklyLabel, systemImage: "arrow.clockwise")
                    .font(.system(size: 12))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.track, in: RoundedRectangle(cornerRadius: 7))
                    .help(weeklyReset == nil
                          ? "\(provider.toolName) hasn't said when its weekly allowance resets, so this is the last seven days"
                          : "Since the weekly allowance last reset. It moves on when the allowance resets.")
            }
            if period == .custom {
                Button {
                    editingRange = true
                } label: {
                    Label(rangeLabel, systemImage: "calendar")
                        .font(.system(size: 12))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.track, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $editingRange, arrowEdge: .bottom) {
                    CustomRangeEditor { rangeTick &+= 1 }
                }
            }
        }
    }

    private var weeklyLabel: String {
        guard weeklyReset != nil else { return "Last 7 days" }
        let start = UsagePeriod.weeklyStart(reset: weeklyReset)
        return "Since " + start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
    }

    private var rangeLabel: String {
        let range = UsagePeriod.customRange
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        return "\(range.lowerBound.formatted(style)) – \(range.upperBound.formatted(style))"
    }

    private var trailing: some View {
        HStack(spacing: 10) {
            limitStatus
            switch provider {
            case .claude:
                if let fetchedAt = refresher.snapshot?.fetchedAt {
                    AgeIndicator(since: fetchedAt, stale: refresher.isStale)
                }
                RefreshButton(isRefreshing: refresher.isRefreshing, help: "Read the limits now") {
                    await refresher.refresh(force: true)
                }
            case .codex:
                if let fetchedAt = codexAnalytics.limits?.fetchedAt {
                    AgeIndicator(since: fetchedAt)
                        .help("The limits as of Codex's last reply. They change only when Codex runs.")
                }
                RefreshButton(isRefreshing: codexAnalytics.isLoading, help: "Read Codex's logs again") {
                    await codexAnalytics.reload()
                    await codexTrends.reload(samples: codexAnalytics.limitHistory)
                }
            case .gemini, .antigravity, .copilot, .opencode:
                if let model = toolLimits, let fetchedAt = model.reading?.fetchedAt {
                    AgeIndicator(since: fetchedAt, stale: model.isStale)
                }
                RefreshButton(isRefreshing: analytics.isLoading || (toolLimits?.isReading ?? false), help: provider.hasCalls ? "Read the limits and logs again" : "Read the limits again") {
                    await toolLimits?.refresh(force: true)
                    await analytics.reload()
                }
            }
            if analytics.hasLogs, analytics.lastLoaded != nil {
                let totals = analytics.overview(period).totals
                (Text(costText(totals.cost, unpriced: totals.unpriced)).font(.system(size: 15, weight: .semibold).monospacedDigit())
                 + Text("  API prices").font(.system(size: 11)).foregroundStyle(.secondary))
                    .fixedSize()
                    .help(costHelp + (totals.unpriced > 0 ? ". It leaves out \(unpricedText(totals.unpriced))." : ""))
            }
        }
    }

    /// What the cost in the toolbar is.
    private var costHelp: String {
        let span = period == .custom ? "this range" : period == .weekly ? "this allowance week" : period.title.lowercased()
        switch provider {
        case .claude: return "What \(span)'s Claude Code calls would cost at Anthropic API list prices"
        case .codex: return "What \(span)'s Codex calls would cost at OpenAI API list prices"
        case .opencode: return "What \(span)'s OpenCode calls cost, as OpenCode recorded it"
        case .gemini, .antigravity, .copilot: return "What \(span)'s \(provider.toolName) calls would cost at list prices, where Graphitree knows them"
        }
    }

    /// The session warning pill, or just its icon when the header is narrow.
    @ViewBuilder
    private var limitStatus: some View {
        let sessionPercent = limits?.session?.utilization ?? 0
        if sessionPercent >= 70 {
            let text = sessionPercent >= 100 ? "Session limit reached" : "Approaching session limit"
            let color: Color = sessionPercent >= 100 ? .red : .orange
            ViewThatFits(in: .horizontal) {
                UsageStatusPill(text: text, color: color)
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(color)
                    .help(text)
            }
        }
    }

    // MARK: Tabs

    @ViewBuilder
    private var content: some View {
        switch shownTab {
        case .overview:
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if provider == .claude, let error = refresher.lastError {
                        SignInNotice(error: error, hasReading: refresher.snapshot != nil)
                    }
                    if provider == .codex, !codexAnalytics.hasLogs {
                        CodexMissing()
                    } else {
                        allowances
                        if !provider.hasCalls {
                            EmptyStateView(icon: "gauge.with.dots.needle.33percent", title: "Limits only, for now",
                                           message: "agy keeps no record of its calls that Graphitree can read, so only Antigravity's limits show. They're read from agy while it runs.")
                                .designCard()
                        } else if provider.readsSnapshot || analytics.hasLogs {
                            ClaudeCodeSection(analytics: analytics, period: period)
                        } else {
                            EmptyStateView(icon: "tray", title: "No calls from \(provider.toolName) yet",
                                           message: "Its calls show here once it has run on this Mac. Graphitree reads them from \(provider.logsPath).")
                                .designCard()
                        }
                    }
                }
                .padding(20)
            }
        case .running:
            OwnHostingView { RunningNowView(analytics: analytics).tint(Palette.gold) }
        case .requests:
            ScrollView {
                RequestsView(analytics: analytics, period: period, sessionFilter: $sessionFilter)
                    .padding(20)
            }
        case .sessions:
            ScrollView {
                SessionsView(analytics: analytics, period: period) { session in
                    sessionFilter = session
                    tab = .requests
                }
                .padding(20)
            }
        case .context:
            ScrollView {
                ContextView(analytics: analytics, period: period)
                    .padding(20)
            }
        }
    }

    private var allowances: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                SectionLabel("Allowances")
                Spacer()
                // The trends need the history only Claude's and Codex's readings keep.
                if provider.readsSnapshot {
                    Menu {
                        Picker("Trends", selection: $trendRange) {
                            ForEach(TrendRange.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        Text("Trends: \(trendRange.title)")
                            .font(.system(size: 12))
                    }
                    .menuStyle(.borderlessButton)
                    .tint(.primary)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.track, in: RoundedRectangle(cornerRadius: 7))
                    .help("What was left over time, under the limits")
                }
                // Codex's logs carry no account name, so there's nothing to hide.
                if provider == .claude {
                    Button {
                        hideAccount.toggle()
                    } label: {
                        Label(hideAccount ? "Show account" : "Hide account",
                              systemImage: hideAccount ? "eye.slash" : "eye")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Mask the account email, for screenshots")
                }
                PillTabs(options: [(false, "Used"), (true, "Left")], selection: $showLeft, size: 12)
            }
            switch provider {
            case .claude: claudeAllowances
            case .codex: codexAllowances
            case .gemini, .antigravity, .copilot, .opencode:
                if let toolLimits { ToolAllowancesCard(model: toolLimits, showLeft: showLeft) }
            }
        }
    }

    @ViewBuilder
    private var claudeAllowances: some View {
        if let snapshot = refresher.snapshot {
            AllowancesCard(snapshot: snapshot, profile: refresher.profile,
                           hideAccount: hideAccount, showLeft: $showLeft,
                           isStale: refresher.isStale, trends: claudeTrends)
        } else if refresher.lastError != nil {
            Text("No reading yet.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .designCard()
        } else {
            ProgressView("Loading usage…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
                .designCard()
        }
    }

    @ViewBuilder
    private var codexAllowances: some View {
        if let snapshot = codexAnalytics.limits {
            AllowancesCard(snapshot: snapshot.asOf(Date()),
                           profile: AccountProfile(email: nil, plan: codexAnalytics.plan.map { "ChatGPT \($0)" }, fetchedAt: snapshot.fetchedAt),
                           showLeft: $showLeft, trends: codexTrends, provider: .codex,
                           caption: "As of Codex's last reply, \(snapshot.fetchedAt.formatted(.relative(presentation: .named)))")
        } else if codexAnalytics.lastLoaded == nil {
            ProgressView("Reading Codex's logs…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
                .designCard()
        } else {
            EmptyStateView(icon: "gauge.with.dots.needle.0percent", title: "No plan limits in Codex's logs",
                           message: "Codex logs its plan's limits with each reply when it's signed in with ChatGPT. Signed in with an API key, it has no plan limits, only the calls below.")
                .designCard()
        }
    }
}

/// Codex hasn't left any session logs on this Mac.
struct CodexMissing: View {
    var body: some View {
        EmptyStateView(icon: "terminal", title: "Codex hasn't run on this Mac",
                       message: "Its plan's limits and every call appear here once Codex has run, from its session logs in \(UsageProvider.codex.logsPath). Codex CLI, its VS Code extension and the Codex app all write them.")
            .designCard()
    }
}

/// Picks the Custom period's first and last day.
struct CustomRangeEditor: View {
    var onChange: () -> Void
    @State private var start = UsagePeriod.customRange.lowerBound
    @State private var end = UsagePeriod.customRange.upperBound

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Custom range")
                .font(.system(size: 12.5, weight: .semibold))
            DatePicker("From", selection: $start, in: ...Date(), displayedComponents: .date)
            DatePicker("To", selection: $end, in: start...max(start, Date()), displayedComponents: .date)
        }
        .datePickerStyle(.field)
        .padding(14)
        .frame(width: 240)
        .onChange(of: start) { _, _ in save() }
        .onChange(of: end) { _, _ in save() }
    }

    private func save() {
        UsagePeriod.customRange = min(start, end)...max(start, end)
        onChange()
    }
}

/// Why the plan limits couldn't be read, and the way out: Claude Code's sign-in, the keychain
/// prompt, or a retry. The token activity below never depends on it.
///
/// When the trouble is Claude Code's sign-in, it says what AI Models' own check of Claude Code
/// found (`claude auth status`), so the two pages never disagree, and offers the same fix.
struct SignInNotice: View {
    @EnvironmentObject private var refresher: UsageRefresher
    @Environment(AppModel.self) private var model
    let error: UsageAPIError
    let hasReading: Bool
    @State private var showsSignIn = false

    /// What AI Models last found for Claude Code, when it found something wrong with the sign-in
    /// Graphitree borrows.
    private var claudeProblem: ConnectionHealth? {
        guard isSignInTrouble, !refresher.hasOwnSignIn, let health = model.connectionHealth[ClaudeCodeSignIn.connectionID],
              health.level >= .warning, health.fix == .signIn else { return nil }
        return health
    }

    private var isSignInTrouble: Bool {
        switch error {
        case .notSignedIn, .tokenExpired, .signInExpired, .http(401): return true
        default: return false
        }
    }

    private var isWarning: Bool {
        switch error {
        case .notSignedIn, .keychainDenied, .signInExpired, .http(401): return true
        default: return false
        }
    }

    private var title: String {
        if let claudeProblem { return "Claude Code: \(claudeProblem.status)" }
        switch error {
        case .notSignedIn: return "Sign in to read your plan's limits"
        case .keychainDenied: return "Graphitree needs to read Claude Code's sign-in"
        case .tokenExpired: return "Claude Code's sign-in ran out"
        case .signInExpired: return "Graphitree's sign-in to Claude ran out"
        case .http(401): return refresher.hasOwnSignIn ? "Anthropic turned down Graphitree's sign-in" : "Anthropic turned down Claude Code's sign-in"
        case .offline: return "Offline"
        default: return "Couldn't read the plan's limits"
        }
    }

    private var detail: String {
        if let claudeProblem {
            return claudeProblem.detail + " Graphitree borrows Claude Code's sign-in until you sign in to Claude here."
        }
        switch error {
        case .notSignedIn:
            return "Sign in to Claude here, and Graphitree keeps a sign-in of its own. Claude Code's activity below doesn't need it."
        case .keychainDenied:
            return "Claude Code keeps its sign-in in your keychain. Graphitree only reads it, to ask Anthropic for your plan's limits, and never changes it. Choose Always Allow when macOS asks, or sign in to Claude here instead."
        case .tokenExpired:
            return "Graphitree has been borrowing it, and only Claude Code's terminal command renews it, not the Code tab in Claude's app. Sign in to Claude here and Graphitree keeps a sign-in of its own that it renews itself."
        case .signInExpired:
            return "Anthropic turned it down when Graphitree went to renew it, after a sign-out elsewhere or a long time unused. Sign in again."
        case .http(401):
            return "Sign in to Claude here."
        default:
            return (error.errorDescription ?? "") + "."
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isWarning ? "key.horizontal" : (error == .offline ? "wifi.slash" : "clock.badge.exclamationmark"))
                .foregroundStyle(Palette.gold)
                .font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if hasReading, let fetchedAt = refresher.snapshot?.fetchedAt {
                    (Text("Showing the reading from ") + Text(fetchedAt, style: .relative) + Text(" ago."))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 8)
            action
        }
        .modifier(RowCard())
        .sheet(isPresented: $showsSignIn) { ClaudeSignInSheet() }
    }

    @ViewBuilder
    private var action: some View {
        if isSignInTrouble {
            Button("Sign In…") { showsSignIn = true }
                .buttonStyle(GoldButtonStyle())
                .help("Signs Graphitree in to Claude in your browser, so it reads your limits on its own.")
        } else if error == .keychainDenied {
            Button("Try Again") { Task { await refresher.retrySignIn() } }.buttonStyle(GoldButtonStyle())
        } else {
            Button("Try Again") { Task { await refresher.refresh(force: true) } }.buttonStyle(SoftButtonStyle())
        }
    }
}
