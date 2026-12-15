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
    /// Whether AI tools on this Mac have a way to read the workflow.
    var canRead = true
    var message: String?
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

    /// Each served repo against the workflow on screen: what the next save changes, and broken links.
    func recompute(_ workflow: Workflow, model: AppModel) {
        let out = model.outDirectory
        let store = WorkflowServing.storeURL(out)
        let playbook = PlaybookFile.load(from: model.playbookDirectory)
        let known = Dictionary(((survey?.repos ?? []) + (survey?.shared ?? [])).map { (Self.fullPath($0, model: model), $0) }, uniquingKeysWith: { first, _ in first })
        let root = WorkflowServing.standard(model.graphRoot) + "/"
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
        checkNotices()
    }

    /// Asks git, away from the screen, where each served repo's notice has got to.
    private func checkNotices() {
        let files = rows.filter { !$0.isGone }.compactMap { row -> (repo: String, file: String)? in
            guard case .present(let file) = row.plan.notice else { return nil }
            return (row.path, file)
        }
        lookTask?.cancel()
        lookTask = Task {
            let found = await WorkflowServeActions.look(files)
            if !Task.isCancelled { looks = found }
        }
    }
}

/// Repos the workflow is served to, and serving it to another. This is the live layer beside
/// starters: a served repo's agents read the workflow from Graphitree, and get Graphitree's skills
/// as links for the stations the repo's own skills leave empty. Nothing is copied in.
struct WorkflowServeView: View {
    @Environment(AppModel.self) private var model
    let repos: WorkflowRepos
    let workflow: Workflow
    let canServe: Bool
    /// Saves an edit that's waiting, so what's served matches what's on screen.
    let saveNow: () -> Void

    @State private var target: Target?
    @State private var stopping: Row?
    @State private var committing: CommitTarget?

    typealias Row = WorkflowRepos.Row
    private var rows: [Row] { repos.rows }
    private var looks: [String: WorkflowCommit.Look] { repos.looks }

    private func recompute() { repos.recompute(workflow, model: model) }

    struct CommitTarget: Identifiable {
        let items: [WorkflowCommitSheet.Item]
        let id = UUID()
    }

    struct Target: Identifiable {
        let path: String
        let repo: Seeds.Repo
        let record: WorkflowServing.Repo?
        var id: String { path }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Served to repos").font(.headline)
                    Text("Repos that follow this workflow. Their AI tools read it with `graphitree workflow` or the MCP tool `get_workflow`, and get Graphitree's skills for the stations their own skills leave empty, as links kept out of git. Nothing is copied in, and the links follow each saved change, so a change here reaches them all.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                serveMenu
            }
            if let message = repos.message {
                Text(message).font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
            }
            if !repos.canRead && (!rows.isEmpty || workflow.team.isOn) { readNote }
            if rows.isEmpty {
                Text("Not served to any repo yet.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                rowView(row)
            }
        }
        .sheet(item: $target) { target in
            WorkflowServeSheet(path: target.path, repo: target.repo, record: target.record, workflow: workflow) { outcome in
                self.target = nil
                if let outcome { repos.message = outcome }
                recompute()
            } beforeServing: {
                saveNow()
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
        .confirmationDialog(stopTitle, isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } })) {
            if let row = stopping, looks[row.path]?.isCommitted == true {
                Button("Stop Serving, Commit and Push", role: .destructive) { stop(row, sends: true) }
                Button("Stop Serving Only", role: .destructive) { stop(row, sends: false) }
            } else {
                Button("Stop Serving", role: .destructive) {
                    if let row = stopping { stop(row, sends: false) }
                }
            }
        } message: {
            Text("Its links and the lines in .git/info/exclude are taken away, and so is the notice if it hasn't been changed. Its own skills and files stay as they are."
                 + (stopping.map { looks[$0.path]?.isCommitted == true } == true ? " The notice is in its commits, so taking it out is a change to commit and push too." : ""))
        }
    }

    private var stopTitle: String {
        "Stop serving the workflow to \(stopping.map { ($0.repo.path as NSString).lastPathComponent } ?? "this repo")?"
    }

    // MARK: - Pieces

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

    private func installCommand() {
        guard let target = CommandLineTool.bundledPath else { return }
        do {
            try CommandLineTool.link(to: target, home: home)
            repos.message = "The graphitree command is installed, so AI tools with a shell can read the workflow."
            model.refreshAgentGuideIfPresent()
        } catch {
            repos.message = "Couldn't install the command: \(error.localizedDescription)"
        }
        repos.canRead = WorkflowRepos.toolsCanRead()
    }

    private var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    /// How one repo runs: as the workflow says, or set apart.
    private func modePicker(_ row: Row) -> some View {
        Picker("Work mode", selection: Binding(get: { row.record.team }, set: { setTeam($0, row) })) {
            Text("Same as the workflow").tag(Bool?.none)
            Text("One session").tag(Bool?.some(false))
            Text("Team").tag(Bool?.some(true))
        }
        .labelsHidden()
        .fixedSize()
        .help("Whether this repo runs as one session or as a team")
    }

    private func setTeam(_ team: Bool?, _ row: Row) {
        do {
            try WorkflowServing.setTeam(team, repo: row.path, outDirectory: model.outDirectory)
        } catch {
            repos.message = "Couldn't save how \(row.repo.path) runs: \(error.localizedDescription)"
        }
        recompute()
    }

    private var serveMenu: some View {
        let served = Set(rows.map(\.path))
        let mine = (repos.survey?.repos ?? []).filter { !served.contains(fullPath($0)) }
        let shared = (repos.survey?.shared ?? []).filter { !served.contains(fullPath($0)) }
        return Menu("Serve to a Repo…") {
            if mine.isEmpty && shared.isEmpty {
                Text(repos.survey == nil ? "Looking for repos…" : "No other repos. Label your main folders in Folders to see them here.")
            }
            if !mine.isEmpty {
                Section("Yours") {
                    ForEach(mine) { repo in
                        Button(repo.path) { target = Target(path: fullPath(repo), repo: repo, record: nil) }
                    }
                }
            }
            if !shared.isEmpty {
                Section("Shared with others") {
                    ForEach(shared) { repo in
                        Button(repo.path) { target = Target(path: fullPath(repo), repo: repo, record: nil) }
                    }
                }
            }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!canServe)
    }

    private func rowView(_ row: WorkflowServeView.Row) -> some View {
        let linked = Set(row.record.links.map { ($0 as NSString).lastPathComponent }).sorted()
        if row.isGone { return AnyView(goneRow(row)) }
        return AnyView(VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.repo.path).font(.body.weight(.semibold))
                if row.repo.isShared {
                    Text("shared").font(.caption).foregroundStyle(Palette.coral)
                }
                Spacer(minLength: 8)
                if !row.broken.isEmpty {
                    Button("Update") { update(row) }
                        .buttonStyle(GoldButtonStyle())
                        .help("Make the broken links again")
                }
                modePicker(row)
                Button("Change…") { target = Target(path: row.path, repo: row.repo, record: row.record) }
                    .buttonStyle(SoftButtonStyle())
                    .help("Which station this repo's own skills cover")
                Button("Stop Serving…") { stopping = row }
                    .buttonStyle(SoftButtonStyle())
            }
            .disabled(!canServe)
            Text(summary(row, linked: linked))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let look = looks[row.path], look.state != .ready {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(look.state == .notPushed
                         ? "The notice is committed, but it isn't on \(look.place) yet, so new sessions may not see the workflow."
                         : "The notice in \(look.file) isn't committed, so new sessions may not see the workflow.")
                        .font(.callout)
                        .foregroundStyle(Palette.coral)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Commit and Push…") { committing = CommitTarget(items: [WorkflowCommitSheet.Item(path: row.path, repo: row.repo, look: look)]) }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(!canServe)
                }
            }
            if !row.broken.isEmpty {
                Text("Broken: " + row.broken.joined(separator: ", ") + ". Update makes them again, unless something else is there now.")
                    .font(.callout)
                    .foregroundStyle(Palette.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !row.waiting.isEmpty {
                Text("When the workflow is saved: " + row.waiting.joined(separator: ". ") + ".")
                    .font(.callout)
                    .foregroundStyle(Palette.gold)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .modifier(RowCard(padding: 14)))
    }

    /// A served repo whose folder isn't there: Graphitree's own moves take the record along, so
    /// this one moved some other way, or was deleted.
    private func goneRow(_ row: WorkflowServeView.Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.repo.path).font(.body.weight(.semibold)).foregroundStyle(.secondary)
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
        .modifier(RowCard(padding: 14))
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

    private func summary(_ row: Row, linked: [String]) -> String {
        var parts: [String] = []
        parts.append(linked.isEmpty ? "No skills linked" : "Linked: " + linked.joined(separator: ", "))
        let covers = row.record.covers.sorted { $0.key < $1.key }.map { "\($0.key) at \(workflow.name(of: $0.value))" }
        if !covers.isEmpty { parts.append("Its own: " + covers.joined(separator: ", ")) }
        if let notice = row.record.notice { parts.append("Notice in \(notice)") }
        return parts.joined(separator: ". ") + "."
    }

    // MARK: - Doing it

    private func fullPath(_ repo: Seeds.Repo) -> String { WorkflowRepos.fullPath(repo, model: model) }

    private func update(_ row: Row) {
        saveNow()
        repos.message = WorkflowServeActions.serve(model: model, workflow: workflow, path: row.path, repo: row.repo, plan: row.plan, covers: row.record.covers, previous: row.record)
            ?? "Updated \(row.repo.path)."
        recompute()
    }

    private func stop(_ row: Row, sends: Bool) {
        let wasCommitted = looks[row.path]?.isCommitted == true
        let notes = WorkflowServing.stop(row.record, repo: row.path)
        var book = WorkflowServing.load(from: model.outDirectory)
        book.repos[row.path] = nil
        do {
            try WorkflowServing.save(book, to: model.outDirectory)
        } catch {
            repos.message = "Couldn't save which repos are served: \(error.localizedDescription)"
            recompute()
            return
        }
        let stopped = (["Stopped serving the workflow to \(row.repo.path)."] + notes).joined(separator: " ")
        // A notice that was changed stays in the file, so there's nothing to commit.
        if sends, notes.isEmpty, let file = looks[row.path]?.file {
            repos.message = stopped + " Committing and pushing…"
            Task {
                await WorkflowServeActions.send([(path: row.path, file: file)], wanting: false, model: model) { _, outcome in
                    repos.message = stopped + " " + outcome.sentence
                }
            }
        } else {
            repos.message = stopped + (wasCommitted && notes.isEmpty ? " Taking the notice out is a change in that repo, for you to commit." : "")
        }
        recompute()
    }
}

/// Serving and updating, shared by the list and the sheet.
@MainActor
enum WorkflowServeActions {
    /// Writes the skills the workflow uses, makes the plan so, and records the repo. Returns what
    /// went wrong, or nil.
    static func serve(model: AppModel, workflow: Workflow, path: String, repo: Seeds.Repo, plan: WorkflowServing.Plan, covers: [String: String], previous: WorkflowServing.Repo?) -> String? {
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
            return outcome.problems.isEmpty ? nil : outcome.problems.joined(separator: " ")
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

/// Serving the workflow to one repo: which station its own skills cover, and what it would get.
struct WorkflowServeSheet: View {
    @Environment(AppModel.self) private var model
    let path: String
    let repo: Seeds.Repo
    let record: WorkflowServing.Repo?
    let workflow: Workflow
    /// Called when the sheet closes, with what to tell the person, or nil after Cancel.
    let done: (String?) -> Void
    let beforeServing: () -> Void
    /// GraphitreeShots passes a made-up playbook, so the picture never shows the person's own.
    var sample: Playbook? = nil

    @State private var own: [WorkflowServing.OwnSkill] = []
    @State private var covers: [String: String] = [:]
    @State private var plan = WorkflowServing.Plan()
    @State private var confirmsShared = false
    @State private var isSuggesting = false
    @State private var suggestTask: Task<Void, Never>?
    @State private var suggestProcess: ChatProcess?
    @State private var suggestNote: String?
    @State private var isLoaded = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(record == nil ? "Serve the Workflow to \(repo.path)" : "Change How \(repo.path) Is Served").font(.headline)
                Text(AgentGuide.abbreviate(path)).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if repo.isShared { sharedWarning }
                    ownSection
                    getsSection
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
                Button(record == nil ? "Serve" : "Update") { serve() }
                    .buttonStyle(GoldButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isLoaded || (repo.isShared && !confirmsShared))
            }
            .padding(14)
        }
        .frame(width: 640, height: 660)
        .background(Palette.panel)
        .task { load() }
        .onChange(of: covers) { replan() }
        .onDisappear { stopSuggesting() }
    }

    // MARK: - Sections

    private var sharedWarning: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(repo.othersAccount.map { "This repo pushes to \($0)'s GitHub account." } ?? "This repo is shared with others (\(repo.purpose?.title ?? "shared")).", systemImage: "exclamationmark.triangle")
                .foregroundStyle(Palette.coral)
            Text("The links stay out of git, but the notice goes into its agent file, which others see once it's committed. Skills for personal repos only stay out.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Serve it to this shared repo anyway", isOn: $confirmsShared)
        }
        .modifier(RowCard(padding: 14))
    }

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
            title("Graphitree's skills it gets", detail: "Links to the skills Graphitree keeps for this graph, so they change when you change them in the Playbook.")
            if plan.serve.isEmpty {
                Text(WorkflowServing.uses(workflow).isEmpty
                     ? "The workflow names no skill yet. Open a station above and add skills from the Playbook. The repo still gets the notice, so its AI tools follow the workflow."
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

    private var noticeDetail: String {
        switch plan.notice {
        case .append(let file): return "Added once to the end of \(file), so its AI tools look the workflow up. It points at the live workflow, so it never needs changing."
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
        covers = (record?.covers ?? [:]).filter { names.contains($0.key) && workflow.station($0.value) != nil }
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
                    : "Suggested by \(engine.name). Check each one before you serve."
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
        beforeServing()
        replan()
        let problem = WorkflowServeActions.serve(model: model, workflow: workflow, path: path, repo: repo, plan: plan, covers: covers, previous: record)
        close(problem ?? (record == nil ? "Served the workflow to \(repo.path)." : "Updated \(repo.path)."))
    }

    private func close(_ outcome: String?) {
        stopSuggesting()
        done(outcome)
    }
}
