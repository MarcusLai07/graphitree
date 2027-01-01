import SwiftUI

/// The repos the workflow is served to, as the panel knows them. It outlives the Repos tab, so a
/// look at another tab doesn't start everything again.
@MainActor @Observable
final class WorkflowRepos {
    struct Row: Identifiable {
        /// The repo's full path, which keys its record.
        let path: String
        let repo: Seeds.Repo
        let record: WorkflowServing.Repo
        let plan: WorkflowServing.Plan
        let waiting: [String]
        let broken: [String]
        /// Moved outside Graphitree, or deleted: there's nothing to update or take away.
        var isGone = false
        var id: String { path }
    }

    private(set) var survey: Seeds.Survey?
    private(set) var rows: [Row] = []
    /// Where each served repo's notice has got to, by the repo's path. Asked of git, so it comes later.
    private(set) var looks: [String: WorkflowCommit.Look] = [:]
    /// What each served repo has of its own, for setting it up. It comes with `looks`.
    private(set) var facts: [String: WorkflowSetup.Facts] = [:]
    /// Whether AI tools on this Mac have a way to read the workflow.
    var canRead = true
    var message: String?
    /// Why the served repos can't be listed, when their record can't be read.
    private(set) var unreadable: String?
    @ObservationIgnored private var lookTask: Task<Void, Never>?

    /// Lists the served repos at once, then again when it's known whose each repo is.
    func load(model: AppModel, workflow: () -> Workflow) async {
        canRead = Self.toolsCanRead()
        recompute(workflow(), model: model)
        survey = await model.starterSurvey()
        recompute(workflow(), model: model)
    }

    static func fullPath(_ repo: Seeds.Repo, model: AppModel) -> String {
        WorkflowServing.standard((model.graphRoot as NSString).appendingPathComponent(repo.path))
    }

    /// The command is installed, or Claude Code or a chat app has Graphitree's MCP server.
    static func toolsCanRead() -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if CommandLineTool.isInstalled(home: home) { return true }
        return AgentSetup.mcpHasServer(FileManager.default.contents(atPath: home + "/.claude.json"), format: .mcpServers)
    }

    /// Each served repo against the saved workflow: links it still lacks, and broken ones.
    func recompute(_ workflow: Workflow, model: AppModel) {
        let out = model.outDirectory
        let store = WorkflowServing.storeURL(out)
        let playbook = PlaybookFile.load(from: model.playbookDirectory)
        let known = Dictionary(((survey?.repos ?? []) + (survey?.shared ?? [])).map { (Self.fullPath($0, model: model), $0) }, uniquingKeysWith: { first, _ in first })
        let root = WorkflowServing.standard(model.graphRoot) + "/"
        unreadable = WorkflowServing.unreadable(in: out)
        rows = WorkflowServing.load(from: out).repos.sorted { $0.key < $1.key }.map { path, record in
            let project = path.hasPrefix(root) ? String(path.dropFirst(root.count)) : AgentGuide.abbreviate(path)
            let repo = known[path] ?? Seeds.Repo(path: project, folder: String(project.split(separator: "/").first ?? ""), purpose: record.purpose, state: .notSetUp, isNew: false)
            guard WorkflowServing.isThere(path) else {
                return Row(path: path, repo: repo, record: record, plan: WorkflowServing.Plan(), waiting: [], broken: [], isGone: true)
            }
            let own = WorkflowServing.ownSkills(in: path, store: store)
            let plan = WorkflowServing.plan(workflow: workflow, playbook: playbook, repo: path, project: repo.path, purpose: repo.skillPurpose,
                                            own: own, covers: record.covers, store: store, isShared: repo.isShared)
            return Row(path: path, repo: repo, record: record, plan: plan,
                       waiting: WorkflowServing.waiting(record, plan: plan), broken: WorkflowServing.broken(record, plan: plan, repo: path))
        }
        checkNotices(outDirectory: out)
    }

    /// Asks git, away from the screen, where each served repo's notice has got to.
    private func checkNotices(outDirectory: URL) {
        let files = rows.filter { !$0.isGone }.compactMap { row -> (repo: String, file: String)? in
            guard case .present(let file) = row.plan.notice else { return nil }
            return (row.path, file)
        }
        let repos = rows.filter { !$0.isGone }.map { (path: $0.path, project: $0.record.project) }
        lookTask?.cancel()
        lookTask = Task {
            let found = await WorkflowServeActions.look(files)
            let has = await WorkflowServeActions.facts(repos, outDirectory: outDirectory)
            guard !Task.isCancelled else { return }
            looks = found
            facts = has
        }
    }

    /// Whether a repo's setup session is still to come, or nil while that's being looked up.
    func setup(_ row: Row) -> WorkflowSetup.State? {
        if row.isGone || (row.record.setUpAt == nil && facts[row.path] == nil) { return nil }
        return WorkflowSetup.state(row.record, look: looks[row.path], isShared: row.repo.isShared)
    }
}

/// Repos the workflow is served to, and serving it to more. This is the live layer beside
/// starters: a served repo's agents read the workflow from Graphitree, and get Graphitree's skills
/// as links for the stations the repo's own skills leave empty. Nothing is copied in.
struct WorkflowServeView: View {
    @Environment(AppModel.self) private var model
    let repos: WorkflowRepos
    /// The saved workflow, which is what repos are served.
    let workflow: Workflow
    /// The one on screen, with changes that may still wait to be reviewed.
    let draft: Workflow
    /// `draft` has changes that aren't saved yet.
    let changesWait: Bool
    let canServe: Bool
    let edit: ((inout Workflow) -> Void) -> Void

    @State private var isServing = false
    @State private var changing: Row?
    @State private var stopping: [Row] = []
    @State private var committing: CommitTarget?
    @State private var settingUp: WorkflowSetupSheet.Item?
    /// Ticked rows, by path, to change several at once.
    @State private var ticked: Set<String> = []
    /// Rows showing their links and notes.
    @State private var detailed: Set<String> = []
    /// The Notes page's rows, for what's still with Claude and what Stop Serving leaves here.
    @State private var notes = NotesLook()
    /// Counts the times to read them again.
    @State private var notesReads = 0
    @State private var isAskingToBring = false
    @State private var didBring = false

    /// Served projects whose notes haven't come to Graphitree.
    private var servedNow: Set<String> { Set(rows.filter { !$0.isGone }.map(\.repo.path)) }
    private var toBring: [NotesRow] {
        notes.unavailable == nil ? NotesPage.toBring(notes.rows, served: servedNow) : []
    }

    private struct NotesRead: Equatable {
        var repos: [String]
        var count: Int
        var isWorking, isInSheet: Bool
    }

    typealias Row = WorkflowRepos.Row
    private var rows: [Row] { repos.rows }
    private var looks: [String: WorkflowCommit.Look] { repos.looks }
    private var tickedRows: [Row] { rows.filter { ticked.contains($0.path) && !$0.isGone } }
    /// The person's own repos whose notice hasn't got to where new sessions see it.
    private var waiting: [Row] { rows.filter { !$0.repo.isShared && looks[$0.path].map { $0.state != .ready } ?? false } }

    /// The person's own repos with an earlier version's notice. Any other has the update in its menu
    /// only, because others would see the change. Empty until it's known whose they are.
    private var older: [Row] { repos.survey == nil ? [] : rows.filter { $0.repo.isKnownOwn && hasOlderNotice($0) } }
    private func hasOlderNotice(_ row: Row) -> Bool { looks[row.path]?.isNoticeOlder == true }

    /// Repos whose setup session is still to come, the person's own first.
    private var needSetup: [Row] {
        let rows = rows.filter { repos.setup($0) == .notYet }
        return rows.filter { !$0.repo.isShared } + rows.filter(\.repo.isShared)
    }

    private func recompute() { repos.recompute(workflow, model: model) }

    struct CommitTarget: Identifiable {
        let items: [WorkflowCommitSheet.Item]
        let id = UUID()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Repos run as").font(.headline)
                    Text("Every served repo follows this, unless you set it apart below. It's the same switch as in Team.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                WorkflowModePicker(workflow: draft, edit: edit)
            }
            .disabled(!canServe)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Served").font(.headline)
                        Text("Their AI tools look the workflow up in Graphitree and get its skills as links kept out of git, so a change reaches them all when you save it.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("Serve Repos…") { isServing = true }
                        .buttonStyle(GoldButtonStyle())
                        .disabled(!canServe)
                }
                if changesWait { Text(WorkflowServeActions.savedOnly).font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true) }
                if let message = repos.message {
                    Text(message).font(.callout).foregroundStyle(Palette.gold).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if !repos.canRead && (!rows.isEmpty || workflow.team.isOn) { readNote }
                if !older.isEmpty { olderNote }
                if !waiting.isEmpty { waitingNote }
                if !needSetup.isEmpty { setupNote }
                if !toBring.isEmpty { bringNote }
                if let stuck = NotesPage.cantBring(notes.unavailable == nil ? notes.rows : [], served: servedNow) {
                    Text(stuck).font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
                }
                if didBring, !model.notes.isWorking {
                    ForEach(model.notes.problems, id: \.self) { Text($0).font(.callout).foregroundStyle(Palette.coral).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                }
                if !tickedRows.isEmpty { tickedBar }
                if let unreadable = repos.unreadable {
                    Text(unreadable).font(.callout).foregroundStyle(Palette.coral).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } else if rows.isEmpty {
                    Text("Not served to any repo yet.").font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(rows) { row in
                            if row.id != rows.first?.id { Rectangle().fill(Palette.hairline).frame(height: 1) }
                            if row.isGone { goneRow(row) } else { rowView(row) }
                        }
                    }
                    .cardSurface()
                }
            }
        }
        .sheet(isPresented: $isServing, onDismiss: recompute) {
            WorkflowServeReposSheet(repos: repos, workflow: workflow, changesWait: changesWait) { isServing = false }
                .environment(model)
        }
        .sheet(item: $changing) { row in
            WorkflowServeSheet(path: row.path, repo: row.repo, record: row.record, workflow: workflow, changesWait: changesWait) { outcome in
                changing = nil
                if let outcome { repos.message = outcome }
                recompute()
            }
            .environment(model)
        }
        .sheet(item: $committing) { target in
            WorkflowCommitSheet(items: target.items) {
                committing = nil
                recompute()
            }
            .environment(model)
        }
        .sheet(item: $settingUp) { item in
            WorkflowSetupSheet(item: item, workflow: workflow) { outcome in
                settingUp = nil
                if let outcome { repos.message = outcome }
                recompute()
            }
            .environment(model)
        }
        // A setup session, a commit or a pull happens outside Graphitree, so look again on the way back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            recompute()
            notesReads += 1
        }
        .task(id: NotesRead(repos: rows.map(\.path), count: notesReads, isWorking: model.notes.isWorking, isInSheet: isServing || changing != nil)) {
            notes = await WorkflowServeActions.notes(model: model)
        }
        .confirmationDialog(stopTitle, isPresented: Binding(get: { !stopping.isEmpty }, set: { if !$0 { stopping = [] } })) {
            if stopSends {
                Button("Stop Serving, Commit and Push", role: .destructive) { stop(stopping, sends: true) }
                Button("Stop Serving Only", role: .destructive) { stop(stopping, sends: false) }
            } else {
                Button("Stop Serving", role: .destructive) { stop(stopping, sends: false) }
            }
        } message: {
            Text(stopMessage)
        }
    }

    // MARK: - Above the list

    /// Nothing reaches a session that can't ask Graphitree, so say it here rather than only in AI Models.
    private var readNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("AI tools on this Mac can't read the workflow yet. Install the `graphitree` command, a link in ~/.local/bin, or give your tool Graphitree's MCP server in AI Models.")
                .font(.callout)
                .foregroundStyle(Palette.coral)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Install Command") { installCommand() }
                .buttonStyle(SoftButtonStyle())
                .disabled(CommandLineTool.bundledPath == nil)
        }
        .modifier(RowCard(padding: 14))
    }

    private var olderNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(WorkflowServing.earlierNoticeNote(older.map(\.repo.path)))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(older.count == 1 ? "Update Notice" : "Update Notices") { updateNotices(older) }
                .buttonStyle(SoftButtonStyle())
                .help("Swaps only the notice, where it stands. The change is yours to commit.")
                .disabled(!canServe)
        }
        .modifier(RowCard(padding: 12))
    }

    private var waitingNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(waiting.count == 1
                 ? "The notice in \(waiting[0].repo.path) isn't committed and pushed yet, so new sessions there may not see the workflow."
                 : "\(waiting.count) of your repos have notices that aren't committed and pushed yet, so new sessions there may not see the workflow.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Commit and Push…") { commit(waiting) }
                .buttonStyle(SoftButtonStyle())
                .disabled(!canServe)
        }
        .padding(12)
        .background(Palette.gold.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.gold.opacity(0.35)))
    }

    private var setupNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(needSetup.count == 1
                 ? "\(needSetup[0].repo.path) isn't set up yet. Sessions there follow your general workflow, but don't know what's special about the repo."
                 : "\(needSetup.count) repos aren't set up yet. Sessions there follow your general workflow, but don't know what's special about each repo.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button(needSetup.count == 1 ? "Set Up…" : "Set Up Next…") { setUp(needSetup[0]) }
                .buttonStyle(SoftButtonStyle())
                .disabled(!canServe)
        }
        .modifier(RowCard(padding: 12))
    }

    private var bringNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(NotesPage.stillWithClaude(toBring.count))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if model.notes.isWorking { ProgressView().controlSize(.small) }
            Button("Bring Notes…") { isAskingToBring = true }
                .buttonStyle(SoftButtonStyle())
                .disabled(!canServe || model.notes.isWorking)
        }
        .modifier(RowCard(padding: 12))
        .confirmationDialog("Bring these notes to Graphitree?", isPresented: $isAskingToBring) {
            Button("Bring Notes") { bringNotes() }
        } message: {
            Text(NotesPage.askMoveAll(toBring))
        }
    }

    private var tickedBar: some View {
        HStack(spacing: 8) {
            Text("\(tickedRows.count) ticked").font(.callout.weight(.semibold))
            Spacer(minLength: 8)
            Menu("Run As") {
                Button(defaultMode) { setTeam(nil, tickedRows) }
                Button("One session") { setTeam(false, tickedRows) }
                Button("Team") { setTeam(true, tickedRows) }
            }
            .menuStyle(.button)
            .fixedSize()
            if tickedRows.contains(where: { repos.setup($0) != .done }) {
                Button("Mark as Set Up") { markSetUp(tickedRows) }.buttonStyle(SoftButtonStyle())
            }
            Button("Stop Serving…") { stopping = tickedRows }.buttonStyle(SoftButtonStyle())
            Button("Clear") { ticked = [] }.buttonStyle(SoftButtonStyle())
        }
        .disabled(!canServe)
    }

    private var defaultMode: String { WorkflowModePicker.defaultTitle(workflow) }

    // MARK: - A repo

    private func rowView(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Toggle("Select \(row.repo.path)", isOn: Binding(get: { ticked.contains(row.path) }, set: { if $0 { ticked.insert(row.path) } else { ticked.remove(row.path) } }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(row.repo.path).font(.body.weight(.medium))
                        if row.repo.isShared { Text("shared").font(.caption).foregroundStyle(Palette.coral) }
                    }
                    Text(subtitle(row)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if !row.broken.isEmpty || !row.waiting.isEmpty {
                    Button("Update") { update(row) }
                        .buttonStyle(GoldButtonStyle())
                        .help("Make the links it lacks, and the broken ones, again")
                }
                Picker("How \(row.repo.path) runs", selection: Binding(get: { row.record.team }, set: { setTeam($0, [row]) })) {
                    Text(defaultMode).tag(Bool?.none)
                    Text("One session").tag(Bool?.some(false))
                    Text("Team").tag(Bool?.some(true))
                }
                .labelsHidden()
                .frame(width: 180)
                stateLabel(row).frame(width: 100, alignment: .leading)
                if !needSetup.isEmpty {
                    // A ZStack keeps its width without the button, so the columns line up.
                    ZStack(alignment: .leading) {
                        if repos.setup(row) == .notYet {
                            Button("Set Up…") { setUp(row) }
                                .buttonStyle(SoftButtonStyle())
                                .fixedSize()
                                .accessibilityLabel("Set up \(row.repo.path)")
                        }
                    }
                    .frame(width: 76, alignment: .leading)
                }
                Menu {
                    if repos.setup(row) == .notYet {
                        Button("Mark as Set Up") { markSetUp([row]) }
                    } else {
                        Button("Set Up Again…") { setUp(row) }
                    }
                    Button("Change Stations…") { changing = row }
                    Button(detailed.contains(row.path) ? "Hide Links" : "Show Links") { toggleDetails(row) }
                    if hasOlderNotice(row) { Button("Update Notice") { updateNotices([row]) } }
                    Button("Commit and Push…") { commit([row]) }
                        .disabled(looks[row.path].map { $0.state == .ready } ?? true)
                    Divider()
                    Button("Stop Serving…") { stopping = [row] }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(SoftButtonStyle())
                .fixedSize()
                .accessibilityLabel("More for \(row.repo.path)")
                .help("Set up, Change Stations, Show Links, Update Notice, Commit and Push, Stop Serving")
            }
            .disabled(!canServe)
            if !row.broken.isEmpty {
                note("Broken: " + row.broken.joined(separator: ", ") + ". Update makes them again, unless something else is there now.", Palette.coral)
            }
            if !row.waiting.isEmpty {
                note("Not up to date yet: " + row.waiting.joined(separator: ". ") + ".", Palette.gold)
                    .lineLimit(detailed.contains(row.path) ? nil : 1)
            }
            if detailed.contains(row.path) { note(details(row), .secondary) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func note(_ text: String, _ color: Color) -> some View {
        Text(text).font(.callout).foregroundStyle(color).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(.leading, 26)
    }

    private func linkedSkills(_ row: Row) -> [String] { Set(row.record.links.map { ($0 as NSString).lastPathComponent }).sorted() }

    private func subtitle(_ row: Row) -> String {
        let linked = linkedSkills(row).count
        let own = row.record.covers.count
        let has = repos.facts[row.path].map { $0.hasOwn ? ", has its own instructions" : ", no instructions of its own" } ?? ""
        return (linked == 0 ? "No skills linked" : linked == 1 ? "1 skill linked" : "\(linked) skills linked") + (own == 0 ? has : ", \(own) of its own on the line")
    }

    private func details(_ row: Row) -> String {
        let linked = linkedSkills(row)
        var parts = [linked.isEmpty ? "No skills linked" : "Linked: " + linked.joined(separator: ", ")]
        let covers = row.record.covers.sorted { $0.key < $1.key }.map { "\($0.key) at \(workflow.name(of: $0.value))" }
        if !covers.isEmpty { parts.append("Its own: " + covers.joined(separator: ", ")) }
        if let notice = row.record.notice ?? looks[row.path]?.file { parts.append("Notice in \(notice)") }
        if let facts = repos.facts[row.path], facts.hasOwn { parts.append("The repo has \(facts.words)") }
        return parts.joined(separator: ". ") + "."
    }

    private func toggleDetails(_ row: Row) {
        if detailed.contains(row.path) { detailed.remove(row.path) } else { detailed.insert(row.path) }
    }

    /// Where the repo's notice has got to, in a word or two, with the reason on hover.
    @ViewBuilder
    private func stateLabel(_ row: Row) -> some View {
        if let look = looks[row.path] {
            switch WorkflowSetup.rowState(look, setup: repos.setup(row), isOwn: row.repo.isKnownOwn) {
            case .notCommitted, .notPushed:
                Text(look.state == .notPushed ? "Not pushed" : "Not committed")
                    .font(.callout)
                    .foregroundStyle(Palette.coral)
                    .help(WorkflowCommit.step(look).text)
            case .needsSetup:
                Text("Needs setup").font(.callout).foregroundStyle(Palette.gold)
                    .help("New sessions see the workflow here, but not yet what it means in this repo")
            case .setupNotOnMain:
                Text("Setup not on \(look.main)").font(.callout).foregroundStyle(Palette.coral).lineLimit(1).minimumScaleFactor(0.8)
                    .help("What the setup settled is in \(look.file), but not on \(look.main)\(look.remote == nil ? "" : " on \(look.place)") as far as this Mac knows, so new sessions may not see it. Commit and push it there.")
            case .olderNotice:
                Text("Older notice").font(.callout).foregroundStyle(Palette.gold)
                    .help("The notice in \(look.file) is from an earlier version. It still works, but \(WorkflowServing.noticeNews). Update Notice is in the ··· menu.")
            case .ready:
                Text("Ready").font(.callout).foregroundStyle(.secondary).help("New sessions see the workflow here")
            }
        } else if case .present = row.plan.notice {
            Text("Checking…").font(.callout).foregroundStyle(.tertiary)
        } else {
            Text("No notice").font(.callout).foregroundStyle(Palette.coral)
                .help("The notice isn't in \(row.plan.notice.file), so sessions here don't hear of the workflow. Change Stations… puts it back.")
        }
    }

    /// A served repo whose folder isn't there: Graphitree's own moves take the record along, so
    /// this one moved some other way, or was deleted.
    private func goneRow(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.repo.path).font(.body.weight(.medium)).foregroundStyle(.secondary)
                Text("not there any more").font(.caption).foregroundStyle(Palette.coral)
                Spacer(minLength: 8)
                Button("Forget") { forget(row) }
                    .buttonStyle(SoftButtonStyle())
                    .help("Take it off this list. Nothing is written anywhere.")
                    .disabled(!canServe)
            }
            Text("It moved outside Graphitree, or was deleted, so Graphitree writes nothing for it. If it moved, forget it here and serve it where it is now: its links still point at Graphitree's skills, and its notice is still in place.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Doing it

    private func setUp(_ row: Row) {
        settingUp = WorkflowSetupSheet.Item(path: row.path, name: row.repo.path, isShared: row.repo.isShared)
    }

    private func markSetUp(_ rows: [Row]) {
        do {
            try WorkflowSetup.markSetUp(rows.map(\.path), outDirectory: model.outDirectory)
            repos.message = rows.count == 1 ? "\(rows[0].repo.path) is marked as set up." : "\(rows.count) repos are marked as set up."
        } catch {
            repos.message = "Couldn't save that: \(error.localizedDescription)"
        }
        recompute()
    }

    private func installCommand() {
        guard let target = CommandLineTool.bundledPath else { return }
        do {
            try CommandLineTool.link(to: target, home: FileManager.default.homeDirectoryForCurrentUser.path)
            repos.message = "The graphitree command is installed, so AI tools with a shell can read the workflow."
            model.refreshAgentGuideIfPresent()
        } catch {
            repos.message = "Couldn't install the command: \(error.localizedDescription)"
        }
        repos.canRead = WorkflowRepos.toolsCanRead()
    }

    private func setTeam(_ team: Bool?, _ rows: [Row]) {
        for row in rows {
            do {
                try WorkflowServing.setTeam(team, repo: row.path, outDirectory: model.outDirectory)
            } catch {
                repos.message = "Couldn't save how \(row.repo.path) runs: \(error.localizedDescription)"
            }
        }
        recompute()
    }

    private func commit(_ rows: [Row]) {
        committing = CommitTarget(items: rows.compactMap { row in looks[row.path].map { WorkflowCommitSheet.Item(path: row.path, repo: row.repo, look: $0) } })
    }

    private func bringNotes() {
        let rows = toBring
        didBring = true
        // One that can't move doesn't stop the rest.
        model.notes.change(model: model) { mover in
            rows.compactMap { row in
                do { _ = try mover.move(row.sources, to: NotesPage.project(of: row) ?? row.title) } catch { return "\(row.title): \(error.localizedDescription)" }
                return nil
            }
        }
    }

    private func update(_ row: Row) {
        // Only links: a notice the person took out stays out.
        var plan = row.plan
        plan.notice = .present(row.record.notice ?? Seeds.agentsFile)
        Task {
            repos.message = await WorkflowServeActions.serve(model: model, workflow: workflow, path: row.path, repo: row.repo, plan: plan, covers: row.record.covers, previous: row.record)
                ?? "Updated \(row.repo.path)."
            recompute()
        }
    }

    /// Only the notice, where it stands. Links and what's on record stay as they are.
    private func updateNotices(_ rows: [Row]) {
        var updated: [String] = []
        var problems: [String] = []
        for row in rows {
            do {
                if try WorkflowServing.updateNotice(in: row.path) != nil { updated.append(row.repo.path) }
            } catch {
                problems.append("Couldn't update the notice in \(row.repo.path): \(error.localizedDescription)")
            }
        }
        repos.message = WorkflowServing.updatedNoticeMessage(updated, problems: problems, isOwn: rows.allSatisfy(\.repo.isKnownOwn))
        recompute()
    }

    private func forget(_ row: Row) {
        var book = WorkflowServing.load(from: model.outDirectory)
        book.repos[row.path] = nil
        do {
            try WorkflowServing.save(book, to: model.outDirectory)
            repos.message = "Forgot \(row.repo.path)."
        } catch {
            repos.message = "Couldn't forget \(row.repo.path): \(error.localizedDescription)"
        }
        recompute()
    }

    // MARK: - Stopping

    private var stopTitle: String {
        stopping.count == 1 ? "Stop serving the workflow to \((stopping[0].repo.path as NSString).lastPathComponent)?" : "Stop serving the workflow to \(stopping.count) repos?"
    }

    /// Rows whose notice is in their commits, so taking it out is a change to commit too. Among
    /// several, shared repos are left for the person: others would see the commit.
    private func sendable(_ rows: [Row]) -> [Row] {
        rows.filter { looks[$0.path]?.isCommitted == true && (rows.count == 1 || !$0.repo.isShared) }
    }

    private var stopSends: Bool { !sendable(stopping).isEmpty }

    private var stopMessage: String {
        var text = stopping.count == 1
            ? "Its links and the lines in .git/info/exclude are taken away, and so is the notice if it hasn't been changed. Its own skills and files stay as they are."
            : "Their links and the lines in .git/info/exclude are taken away, and so are notices that haven't been changed. Their own skills and files stay as they are."
        if stopping.contains(where: { looks[$0.path]?.hasSetup == true }) {
            text += " What “\(WorkflowSetup.heading)” says stays, as it's the repo's own."
        }
        if let stays = NotesPage.whenStopped(notes, projects: stopping.map(\.repo.path)) { text += " " + stays }
        guard stopSends else { return text }
        text += stopping.count == 1 ? " The notice is in its commits, so taking it out is a change to commit and push too." : " Notices already committed are taken out with a commit and push too, if you choose it."
        if stopping.contains(where: { $0.repo.isShared }) {
            text += stopping.count == 1 ? " This repo is shared, so others will see it." : " In shared repos that's left for you."
        }
        return text
    }

    private func stop(_ rows: [Row], sends: Bool) {
        let files = sendable(rows).compactMap { row in looks[row.path].map { (path: row.path, file: $0.file) } }
        var notes: [String] = []
        var kept: Set<String> = []
        var book = WorkflowServing.load(from: model.outDirectory)
        for row in rows {
            let left = WorkflowServing.stop(row.record, repo: row.path)
            if !left.isEmpty {
                kept.insert(row.path)
                notes.append((rows.count == 1 ? "" : "\(row.repo.path): ") + left.joined(separator: " "))
            }
            book.repos[row.path] = nil
            ticked.remove(row.path)
        }
        do {
            try WorkflowServing.save(book, to: model.outDirectory)
        } catch {
            repos.message = "Couldn't save which repos are served: \(error.localizedDescription)"
            recompute()
            return
        }
        let stopped = (["Stopped serving the workflow to \(rows.count == 1 ? rows[0].repo.path : "\(rows.count) repos")."] + notes).joined(separator: " ")
        // A notice that was changed stays in its file, so there's nothing to commit there.
        let sending = files.filter { !kept.contains($0.path) }
        recompute()
        guard sends, !sending.isEmpty else {
            repos.message = stopped + (sending.isEmpty ? "" : " Taking the notice out is a change in \(sending.count == 1 ? "that repo" : "\(sending.count) repos"), for you to commit.")
            return
        }
        repos.message = stopped + " Committing and pushing…"
        let names = Dictionary(uniqueKeysWithValues: rows.map { ($0.path, $0.repo.path) })
        Task {
            var done = 0
            var rest: [String] = []
            await WorkflowServeActions.send(sending, wanting: false, model: model) { path, outcome in
                if outcome.state == .ready { done += 1 } else { rest.append("\(names[path] ?? path): \(outcome.sentence)") }
                if sending.count == 1 { repos.message = stopped + " " + outcome.sentence }
            }
            if sending.count > 1 {
                repos.message = ([stopped, "The notice is out of \(done == sending.count ? "all \(done)" : "\(done)") of their remotes too."] + rest).joined(separator: " ")
            }
        }
    }
}

/// Serving and updating, shared by the list and the sheet.
@MainActor
enum WorkflowServeActions {
    static let savedOnly = "Your changes aren't saved yet, so repos are served the saved workflow without them."

    /// Why nothing should be served now, or nil: another workflow was saved since the one on screen was read.
    static func isBehind(_ workflow: Workflow, model: AppModel) -> String? {
        let saved = PlaybookFile.load(from: model.playbookDirectory).workflow ?? .standard
        return saved.reads(as: workflow) ? nil : "Nothing was served: another workflow was saved meanwhile. Close Workflow, open it again, then try once more."
    }

    /// What brings a served repo's notes, or nil where notes can't be kept.
    static func notesMover(model: AppModel) -> NotesMover? {
        NotesMover.unavailable(model.outDirectory) == nil ? .live(model.outDirectory, home: model.agentHome) : nil
    }

    /// The Notes page as it is now, and what else serving needs to know, read away from the screen.
    static func notes(model: AppModel) async -> NotesLook {
        let out = model.outDirectory, home = model.agentHome
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: NotesLook.read(.live(out, home: home), isForServing: true)) }
        }
    }

    /// Writes the skills the workflow uses, makes the plan so, and records the repo. With `notes`,
    /// its notes come to Graphitree too, away from the screen: another move of notes can keep them
    /// waiting for seconds. Returns what went wrong, or nil.
    static func serve(model: AppModel, workflow: Workflow, path: String, repo: Seeds.Repo, plan: WorkflowServing.Plan, covers: [String: String], previous: WorkflowServing.Repo?, notes: NotesMover? = nil) async -> String? {
        if let problem = isBehind(workflow, model: model) { return problem }
        let out = model.outDirectory
        do {
            try WorkflowServing.writeStore(workflow: workflow, playbook: PlaybookFile.load(from: model.playbookDirectory), outDirectory: out)
            let outcome = try WorkflowServing.apply(plan, repo: path, covers: covers, previous: previous)
            var book = WorkflowServing.load(from: out)
            var record = outcome.record
            record.project = repo.path
            record.skillPurpose = repo.skillPurpose?.id
            book.repos[path] = record
            try WorkflowServing.save(book, to: out)
            var problems = outcome.problems
            if let notes {
                let problem: String? = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        do {
                            _ = try notes.moveForServing(repo.path)
                            continuation.resume(returning: nil)
                        } catch {
                            continuation.resume(returning: "Its notes stay with Claude: \(error.localizedDescription)")
                        }
                    }
                }
                if let problem { problems.append(problem) } else if out == model.outDirectory { model.notesCameOrWent() }
            }
            return problems.isEmpty ? nil : problems.joined(separator: " ")
        } catch {
            return "Couldn't serve the workflow: \(error.localizedDescription)"
        }
    }

    /// What git says about each repo's notice, asked away from the screen.
    static func look(_ files: [(repo: String, file: String)]) async -> [String: WorkflowCommit.Look] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: WorkflowCommit.look(files)) }
        }
    }

    /// What each repo has of its own, looked up away from the screen.
    static func facts(_ repos: [(path: String, project: String?)], outDirectory: URL) async -> [String: WorkflowSetup.Facts] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let store = WorkflowServing.storeURL(outDirectory)
                continuation.resume(returning: repos.reduce(into: [:]) { all, repo in
                    all[repo.path] = WorkflowSetup.facts(of: repo.path, store: store, copies: WorkflowSetup.starterCopies(of: repo.project, outDirectory: outDirectory))
                })
            }
        }
    }

    /// Commits and pushes the notice in each repo, or its removal, a few at a time. `each` hears
    /// how one went as soon as it's done.
    static func send(_ files: [(path: String, file: String)], wanting: Bool = true, model: AppModel, each: @MainActor (String, WorkflowCommit.Outcome) -> Void) async {
        let out = model.outDirectory
        await withTaskGroup(of: (String, WorkflowCommit.Outcome).self) { group in
            var waiting = files[...]
            func startNext() {
                guard let next = waiting.popFirst() else { return }
                group.addTask {
                    await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .userInitiated).async {
                            continuation.resume(returning: (next.path, WorkflowCommit.send(next.file, repo: next.path, wanting: wanting)))
                        }
                    }
                }
            }
            for _ in 0..<4 { startNext() }
            while let (path, outcome) = await group.next() {
                // Git follows the file now, so it comes off the exclude list.
                if outcome.didCommit, wanting { try? WorkflowServing.showNotice(repo: path, outDirectory: out) }
                each(path, outcome)
                startNext()
            }
        }
    }
}

/// What serving does with a project's notes, or nothing when there's nothing to do.
struct WorkflowServedNotes: View {
    let look: NotesLook
    let project: String

    var body: some View {
        let notes = NotesPage.whenServed(look, project: project)
        if let words = notes.words {
            Text(words)
                .font(.callout)
                .foregroundStyle(isStaying(notes) ? Palette.gold : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func isStaying(_ notes: NotesWhenServed) -> Bool {
        if case .stays = notes { true } else { false }
    }
}

/// Which station a served repo's own skills cover, and what it gets.
struct WorkflowServeSheet: View {
    @Environment(AppModel.self) private var model
    let path: String
    let repo: Seeds.Repo
    let record: WorkflowServing.Repo
    let workflow: Workflow
    /// Changes to the workflow aren't saved yet, so this goes by an earlier one than the screen shows.
    var changesWait = false
    /// Called when the sheet closes, with what to tell the person, or nil after Cancel.
    let done: (String?) -> Void
    /// GraphitreeShots passes a made-up playbook, so the picture never shows the person's own.
    var sample: Playbook? = nil

    @State private var own: [WorkflowServing.OwnSkill] = []
    @State private var covers: [String: String] = [:]
    @State private var plan = WorkflowServing.Plan()
    @State private var isSuggesting = false
    @State private var isServing = false
    @State private var suggestTask: Task<Void, Never>?
    @State private var suggestProcess: ChatProcess?
    @State private var suggestNote: String?
    @State private var isLoaded = false
    @State private var notes: NotesLook?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Change Stations in \(repo.path)").font(.headline)
                Text(AgentGuide.abbreviate(path)).font(.callout).foregroundStyle(.secondary)
                if changesWait { Text(WorkflowServeActions.savedOnly).font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ownSection
                    getsSection
                    notesSection
                    if !plan.skipped.isEmpty { skippedSection }
                    noticeSection
                    if !plan.exclude.isEmpty { excludeSection }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            HStack {
                Spacer()
                Button("Cancel") { close(nil) }
                    .buttonStyle(SoftButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(isServing ? "Updating…" : "Update") { serve() }
                    .buttonStyle(GoldButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isLoaded || notes == nil)
            }
            .padding(14)
        }
        .frame(width: 640, height: 660)
        .background(Palette.panel)
        .disabled(isServing)
        .task { load() }
        .task { notes = await WorkflowServeActions.notes(model: model) }
        .onChange(of: covers) { replan() }
        .onDisappear { stopSuggesting() }
    }

    // MARK: - Sections

    private var ownSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                title("This repo's skills", detail: own.isEmpty
                      ? "It has none of its own, so it gets Graphitree's skill for every station that names one."
                      : "Its own skills come first. Say which station each one covers, and Graphitree's skills for that station stay out.")
                Spacer(minLength: 8)
                if !own.isEmpty {
                    if isSuggesting {
                        ProgressView().controlSize(.small)
                        Button("Stop") { stopSuggesting() }.buttonStyle(SoftButtonStyle())
                    } else {
                        Button("Suggest Stations") { suggest() }
                            .buttonStyle(SoftButtonStyle())
                            .help("Ask your AI model which station each skill covers, for you to check")
                    }
                }
            }
            if let suggestNote {
                Text(suggestNote).font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(own) { skill in
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(skill.name).font(.body.weight(.medium))
                        Text(skill.description.isEmpty ? skill.path : skill.description)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Picker("Covers", selection: Binding(get: { covers[skill.name] ?? "" }, set: { covers[skill.name] = $0.isEmpty ? nil : $0 })) {
                        Text("No station").tag("")
                        ForEach(workflow.stations) { station in
                            Text(station.name).tag(station.id)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }
                .modifier(RowCard(padding: 10))
            }
        }
    }

    private var getsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            title("Graphitree's skills it gets", detail: "Links to the skills Graphitree keeps for this graph, so they change when you change them in the Skills tab.")
            if plan.serve.isEmpty {
                Text(WorkflowServing.uses(workflow).isEmpty
                     ? "The workflow names no skill yet. Add some in Skills. The repo still gets the notice, so its AI tools follow the workflow."
                     : "None: its own skills cover every station that names one, or the rest are left out below.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(plan.serve) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(item.skill), \(item.use.words(in: workflow))").font(.body.weight(.medium))
                    Text(item.links.map(\.path).joined(separator: " and ")).font(.callout.monospaced()).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var notesSection: some View {
        if let notes, NotesPage.whenServed(notes, project: repo.path).words != nil {
            VStack(alignment: .leading, spacing: 6) {
                Text("Notes").font(.subheadline.weight(.semibold))
                WorkflowServedNotes(look: notes, project: repo.path)
            }
        }
    }

    private var skippedSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            title("Left out", detail: "Named in the workflow, but not linked here.")
            ForEach(plan.skipped) { item in
                Text("\(item.skill): \(item.reason)").font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var noticeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            title("The notice", detail: noticeDetail)
            // One that's there already can be an earlier version's, so this text isn't shown as it.
            if !hasNoticeAlready {
                Text(WorkflowServing.noticeText)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private var hasNoticeAlready: Bool {
        if case .present = plan.notice { true } else { false }
    }

    private var noticeDetail: String {
        switch plan.notice {
        case .append(let file): return "Added once to the end of \(file), so its AI tools look the workflow up. It points at the live workflow, so a change there needs none here."
        case .create(let file): return "It has no agent file, so a new \(file) holds it" + (repo.isShared ? ", kept out of git." : ".")
        case .present(let file): return "\(file) has it already."
        }
    }

    private var excludeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            title("Kept out of git", detail: "Listed in this repo's .git/info/exclude, which only this Mac sees.")
            Text(plan.exclude.joined(separator: "\n")).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func title(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Doing it

    private func load() {
        own = WorkflowServing.ownSkills(in: path, store: WorkflowServing.storeURL(model.outDirectory))
        let names = Set(own.map(\.name))
        covers = record.covers.filter { names.contains($0.key) && workflow.station($0.value) != nil }
        if sample != nil { covers = ["kiln-review": "review"] }
        replan()
        isLoaded = true
    }

    private func replan() {
        plan = WorkflowServing.plan(
            workflow: workflow, playbook: sample ?? PlaybookFile.load(from: model.playbookDirectory), repo: path, project: repo.path,
            purpose: repo.skillPurpose, own: own, covers: covers, store: WorkflowServing.storeURL(model.outDirectory), isShared: repo.isShared
        )
    }

    private func suggest() {
        guard case .success(let engine) = model.chatEngine() else {
            suggestNote = "Pick a model in AI Models first, or set each station by hand."
            return
        }
        let skills = own
        let workflow = workflow
        let process = ChatProcess()
        suggestProcess = process
        isSuggesting = true
        suggestNote = nil
        suggestTask = Task {
            do {
                let found = try await WorkflowChat.suggestCoverage(skills, workflow: workflow, engine: engine) { process.started($0) }
                guard !Task.isCancelled else { return }
                covers = found
                suggestNote = found.isEmpty
                    ? "\(engine.name) found no skill here that does a station's job."
                    : "Suggested by \(engine.name). Check each one before you update."
            } catch {
                if !Task.isCancelled { suggestNote = error.localizedDescription }
            }
            isSuggesting = false
            suggestProcess = nil
        }
    }

    private func stopSuggesting() {
        suggestTask?.cancel()
        suggestTask = nil
        suggestProcess?.stop()
        suggestProcess = nil
        isSuggesting = false
    }

    private func serve() {
        stopSuggesting()
        replan()
        isServing = true
        Task {
            let problem = await WorkflowServeActions.serve(model: model, workflow: workflow, path: path, repo: repo, plan: plan, covers: covers, previous: record,
                                                           notes: WorkflowServeActions.notesMover(model: model))
            close(problem ?? "Updated \(repo.path).")
        }
    }

    private func close(_ outcome: String?) {
        stopSuggesting()
        done(outcome)
    }
}
