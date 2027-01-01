import SwiftUI

/// Serving the workflow to several repos at once: pick them, say how they run, and have each one's
/// notice committed and pushed, with what that does in each repo said first.
struct WorkflowServeReposSheet: View {
    @Environment(AppModel.self) private var model
    let repos: WorkflowRepos
    let workflow: Workflow
    /// Changes to the workflow aren't saved yet, so this goes by an earlier one than the screen shows.
    var changesWait = false
    /// Called when the sheet closes.
    let done: () -> Void

    /// What's known about a repo once it's been looked at.
    private struct Facts {
        /// The agent file the notice goes into, and whether it's a new one.
        let file: String
        let isNewFile: Bool
        let ownSkills: Int
        let look: WorkflowCommit.Look
    }

    /// What serving does with each repo's notes, once it's been read.
    @State private var notes: NotesLook?
    @State private var picked: Set<String> = []
    @State private var filter = ""
    @State private var sends = true
    @State private var team: Bool?
    @State private var confirmsShared = false
    @State private var facts: [String: Facts] = [:]
    @State private var isWorking = false
    @State private var isDone = false
    /// Being served, or served, in the order shown.
    @State private var chosen: [(path: String, name: String)] = []
    @State private var outcomes: [String: WorkflowCommit.Outcome] = [:]
    @State private var problems: [String: String] = [:]
    @State private var failure: String?
    /// For the setup sessions offered once it's served.
    @State private var has: [String: WorkflowSetup.Facts] = [:]
    @State private var isSetUp: Set<String> = []
    @State private var settingUp: WorkflowSetupSheet.Item?
    @State private var said: String?

    private func path(_ repo: Seeds.Repo) -> String { WorkflowRepos.fullPath(repo, model: model) }
    private func unserved(_ list: [Seeds.Repo]?) -> [Seeds.Repo] {
        let served = Set(repos.rows.map(\.path))
        return (list ?? []).filter { !served.contains(path($0)) }
    }
    private var mine: [Seeds.Repo] { unserved(repos.survey?.repos) }
    private var shared: [Seeds.Repo] { unserved(repos.survey?.shared) }
    private func shown(_ list: [Seeds.Repo]) -> [Seeds.Repo] {
        let words = filter.trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? list : list.filter { $0.path.localizedCaseInsensitiveContains(words) }
    }
    /// The project folders in neither list, by why. One served earlier is in the list behind this.
    private var unlisted: [(reason: Seeds.Unlisted.Reason, names: String)] {
        let served = Set(repos.rows.map(\.path)), words = filter.trimmingCharacters(in: .whitespaces)
        let left = (repos.survey?.unlisted ?? []).filter { item in
            !served.contains(WorkflowServing.standard((model.graphRoot as NSString).appendingPathComponent(item.path)))
                && (words.isEmpty || item.path.localizedCaseInsensitiveContains(words))
        }
        return Seeds.Unlisted.Reason.allCases.compactMap { reason in
            let names = left.filter { $0.reason == reason }.map { $0.reposInside == 0 ? $0.path : "\($0.path) (\($0.reposInside) inside)" }
            return names.isEmpty ? nil : (reason, names.joined(separator: ", "))
        }
    }
    private var picksShared: Bool { shared.contains { picked.contains(path($0)) } }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(isDone ? servedTitle : isWorking ? "Serving…" : "Serve the Workflow").font(.headline)
                Text(isDone ? resultSummary : "Each repo gets links to your skills, kept out of git, and a short notice in its agent file. Sessions find the workflow through that notice. When a repo's notes go to Graphitree here, Claude Code may open them without asking.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if changesWait, !isDone { Text(WorkflowServeActions.savedOnly).font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let failure { Text(failure).foregroundStyle(Palette.coral).fixedSize(horizontal: false, vertical: true) }
                    if isWorking || isDone {
                        if let said { Text(said).font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true) }
                        if !chosen.isEmpty {
                            WorkflowNoticeResults(items: chosen, outcomes: outcomes, problems: problems, facts: has, isSetUp: isSetUp) { path in
                                guard let item = chosen.first(where: { $0.path == path }) else { return }
                                settingUp = WorkflowSetupSheet.Item(path: path, name: item.name, isShared: shared.contains { self.path($0) == path })
                            }
                        }
                    } else {
                        picking
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            footer.padding(14)
        }
        .frame(width: 660, height: 640)
        .background(Palette.panel)
        .interactiveDismissDisabled(isWorking)
        .task(id: repos.survey) { await look() }
        .sheet(item: $settingUp) { item in
            WorkflowSetupSheet(item: item, workflow: workflow) { outcome in
                settingUp = nil
                if let outcome { said = outcome }
                Task { await lookAtSetup() }
            }
            .environment(model)
        }
    }

    // MARK: - Picking

    @ViewBuilder
    private var picking: some View {
        if mine.isEmpty && shared.isEmpty {
            Text(repos.survey == nil ? "Looking for repos…" : "No other repos. Label your main folders in Folders to see them here.").foregroundStyle(.secondary)
        } else {
            TextField("Filter repos", text: $filter).textFieldStyle(.roundedBorder)
        }
        if !mine.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Yours").font(.headline)
                    Spacer()
                    let paths = Set(shown(mine).map(path))
                    let all = !paths.isEmpty && paths.isSubset(of: picked)
                    Button(all ? "Select None" : "Select All (\(paths.count))") { if all { picked.subtract(paths) } else { picked.formUnion(paths) } }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(paths.isEmpty)
                }
                list(shown(mine))
                if mine.contains(where: { (facts[path($0)]?.ownSkills ?? 0) > 0 }) {
                    Text("A repo with skills of its own gets Graphitree's beside them. Say which stations its own cover afterwards, with Change Stations….")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        if !shared.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Shared with others").font(.headline)
                Text("Select All leaves these out, and nothing is committed here, since others would see it. Commit and Push… is in the repo's ⋯ menu once it's served. Skills for personal repos only stay out.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                list(shown(shared))
                if picksShared {
                    Toggle("Serve to shared repos anyway", isOn: $confirmsShared)
                }
            }
        }
        if !unlisted.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Not listed").font(.headline)
                ForEach(unlisted, id: \.reason) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.reason.title).font(.callout.weight(.medium))
                        Text(item.names).font(.callout).textSelection(.enabled)
                        Text(item.reason.fix).font(.callout).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func list(_ list: [Seeds.Repo]) -> some View {
        if list.isEmpty {
            Text("None match.").font(.callout).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(list) { repo in
                    if repo.id != list.first?.id { Rectangle().fill(Palette.hairline).frame(height: 1) }
                    row(repo)
                }
            }
            .cardSurface()
        }
    }

    private func row(_ repo: Seeds.Repo) -> some View {
        let path = path(repo)
        let found = facts[path]
        return Toggle(isOn: Binding(get: { picked.contains(path) }, set: { if $0 { picked.insert(path) } else { picked.remove(path) } })) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(repo.path).font(.body.weight(.medium))
                    if let own = found?.ownSkills, own > 0 {
                        Text(own == 1 ? "1 skill of its own" : "\(own) skills of its own").font(.callout).foregroundStyle(.secondary)
                    }
                }
                if let others = repo.othersAccount { Text("Pushes to \(others)'s GitHub account").font(.callout).foregroundStyle(Palette.coral) }
                if let notes { WorkflowServedNotes(look: notes, project: repo.path) }
                if let found {
                    let step = WorkflowCommit.step(found.look)
                    let says = sends && !repo.isShared
                    Text(says ? step.text : (found.isNewFile ? "Gets a new \(found.file)" : "Notice goes in its \(found.file)") + ", not committed")
                        .font(.callout)
                        .foregroundStyle(says && step.isWarning ? Palette.coral : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Checking…").font(.callout).foregroundStyle(.tertiary)
                }
            }
            .padding(.leading, 4)
        }
        .toggleStyle(.checkbox)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - The bottom

    /// Picked repos that get pushed, as far as is known now.
    private var pushes: Int {
        guard sends else { return 0 }
        return mine.filter { repo in picked.contains(path(repo)) && facts[path(repo)].map { WorkflowCommit.step($0.look).pushes } ?? false }.count
    }

    private var serveTitle: String {
        let many = picked.count == 1 ? "1 Repo" : "\(picked.count) Repos"
        if pushes == 0 { return "Serve \(many)" }
        return pushes == picked.count ? "Serve and Push \(many)" : "Serve \(many), Push \(pushes)"
    }

    /// Every picked repo has been looked at, so what it says will happen is what will.
    private var isLookedAt: Bool { picked.allSatisfy { facts[$0] != nil } }

    @ViewBuilder
    private var footer: some View {
        if isDone || isWorking {
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                if isDone, !has.isEmpty {
                    Text("Set each repo up once, so sessions know what's special about it. You can do it later, in Repos.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Done", action: done).buttonStyle(GoldButtonStyle()).keyboardShortcut(.defaultAction).disabled(isWorking)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Toggle("Commit the notice and push it", isOn: $sends)
                    Text(sends
                         ? "Only the notice's file goes in the commit. Each repo's line says what happens there."
                         : "New sessions may not see the workflow until you commit and push the notices yourself.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 20)
                }
                HStack(spacing: 8) {
                    Text("Run as").font(.callout).foregroundStyle(.secondary)
                    Picker("Run as", selection: $team) {
                        Text(WorkflowModePicker.defaultTitle(workflow)).tag(Bool?.none)
                        Text("One session").tag(Bool?.some(false))
                        Text("Team").tag(Bool?.some(true))
                    }
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    Button("Cancel", action: done).buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
                    Button(serveTitle, action: serve)
                        .buttonStyle(GoldButtonStyle())
                        .keyboardShortcut(.defaultAction)
                        .disabled(picked.isEmpty || !isLookedAt || (picksShared && !confirmsShared))
                }
            }
        }
    }

    // MARK: - Doing it

    /// Repos that couldn't be served at all.
    private var failed: Int { chosen.filter { problems[$0.path] != nil && outcomes[$0.path] == nil }.count }

    private var servedTitle: String {
        let count = chosen.count - failed
        return count == 0 ? "Nothing Was Served" : count == 1 ? "Served 1 Repo" : "Served \(count) Repos"
    }

    private var resultSummary: String {
        let ready = outcomes.values.filter { $0.state == .ready }.count
        if ready == chosen.count { return ready == 1 ? "New sessions there see the workflow." : "New sessions in all \(ready) see the workflow." }
        return "\(ready) ready, \(chosen.count - ready) with something left for you."
    }

    /// Reads each repo's own skills, its agent file and git, away from the screen. It changes nothing.
    private func look() async {
        let out = model.outDirectory
        let list = (mine + shared).map { (path: path($0), project: $0.path, purpose: $0.skillPurpose, isShared: $0.isShared) }
        guard !list.isEmpty else { return }
        // Before what's known about the repos, which lets them be served.
        notes = await WorkflowServeActions.notes(model: model)
        let workflow = workflow
        let store = WorkflowServing.storeURL(model.outDirectory)
        let playbook = PlaybookFile.load(from: model.playbookDirectory)
        let found: [String: Facts] = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var plans: [String: (notice: WorkflowServing.Notice, own: Int)] = [:]
                for item in list {
                    let own = WorkflowServing.ownSkills(in: item.path, store: store)
                    let plan = WorkflowServing.plan(workflow: workflow, playbook: playbook, repo: item.path, project: item.project, purpose: item.purpose,
                                                    own: own, covers: [:], store: store, isShared: item.isShared)
                    plans[item.path] = (plan.notice, own.count)
                }
                let looks = WorkflowCommit.look(plans.map { (repo: $0.key, file: $0.value.notice.file) }, serving: true)
                continuation.resume(returning: plans.reduce(into: [:]) { all, plan in
                    guard let look = looks[plan.key] else { return }
                    var isNew = false
                    if case .create = plan.value.notice { isNew = true }
                    all[plan.key] = Facts(file: plan.value.notice.file, isNewFile: isNew, ownSkills: plan.value.own, look: look)
                })
            }
        }
        guard !Task.isCancelled else { return }
        facts = found
        // GraphitreeShots ticks them all with this.
        if UserDefaults.standard.bool(forKey: "serveAll") { picked = Set(mine.map(path)) }
    }

    /// What the served repos have of their own, and which of them are set up already.
    private func lookAtSetup() async {
        let book = WorkflowServing.load(from: model.outDirectory)
        let served = chosen.compactMap { item in book.repos[item.path].map { (path: item.path, record: $0) } }
        let looks = await WorkflowServeActions.look(served.map { (repo: $0.path, file: WorkflowServing.noticeFile(in: $0.path) ?? Seeds.agentsFile) })
        let found = await WorkflowServeActions.facts(served.map { (path: $0.path, project: $0.record.project) }, outDirectory: model.outDirectory)
        let shared = Set(shared.map(path))
        isSetUp = Set(served.filter { WorkflowSetup.state($0.record, look: looks[$0.path], isShared: shared.contains($0.path)) != .notYet }.map(\.path))
        has = found
    }

    private func serve() {
        failure = WorkflowServeActions.isBehind(workflow, model: model)
        guard failure == nil else { return }
        let list = (mine + shared).filter { picked.contains(path($0)) }
        let team = team
        let sends = sends
        let requests = list.map { WorkflowServing.Request(path: path($0), project: $0.path, purpose: $0.skillPurpose, isShared: $0.isShared, team: team) }
        let files = Dictionary(uniqueKeysWithValues: requests.compactMap { request in facts[request.path].map { (request.path, $0.file) } })
        chosen = list.map { (path($0), $0.path) }
        isWorking = true
        let workflow = workflow
        let playbook = PlaybookFile.load(from: model.playbookDirectory)
        let out = model.outDirectory, mover = WorkflowServeActions.notesMover(model: model)
        Task {
            let result: Result<(served: [String], problems: [String: String]), Error> = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: Result {
                        try WorkflowServing.serve(requests, workflow: workflow, playbook: playbook, outDirectory: out, notes: mover)
                    })
                }
            }
            switch result {
            case .failure(let error):
                failure = "Nothing was served: \(error.localizedDescription)"
                chosen = []
            case .success(let result):
                problems = result.problems
                // Their notes can be the first ones here.
                model.notesCameOrWent()
                let shared = Set(requests.filter(\.isShared).map(\.path))
                for path in result.served where !sends || shared.contains(path) {
                    outcomes[path] = WorkflowCommit.Outcome(state: .notCommitted, text: "Served. \(files[path] ?? "The notice") isn't committed" + (shared.contains(path) ? ", as others would see it" : ""))
                }
                let sending = result.served.filter { sends && !shared.contains($0) }.compactMap { path in files[path].map { (path: path, file: $0) } }
                await WorkflowServeActions.send(sending, model: model) { outcomes[$0] = $1 }
                await lookAtSetup()
            }
            isWorking = false
            isDone = true
        }
    }
}
