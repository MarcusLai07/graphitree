import AppKit
import SwiftUI

/// Back Up: where each graph's backup goes and what's in it, then a review of exactly what will be
/// committed and pushed. Accounts follow the owner's git rules. Nothing is pushed until the person
/// presses Back Up Now.
struct BackupView: View {
    @Environment(AppModel.self) private var model
    let openArrange: () -> Void

    private enum Step { case setup, review, restore }

    @State private var arrangement: Arrangement?
    @State private var accounts: GitAccounts?
    @State private var bundles: [String: BackupBundle] = [:]
    @State private var bundleErrors: [String: String] = [:]
    /// The main folders on each card that nobody has put in a graph.
    @State private var newFolders: [String: [String]] = [:]
    @State private var diffs: [String: [BackupDiff.Line]] = [:]
    /// What GitHub said about each graph's repo.
    @State private var visibility: [String: BackupRemote.Visibility] = [:]
    @State private var holdsOthersFiles: Set<String> = []
    @State private var commitMessages: [String: String] = [:]
    @State private var results: [String: String] = [:]
    @State private var message: String?
    @State private var step: Step = .setup
    @AppStorage("dismissedBackupWarnings") private var dismissedRaw = ""

    private var root: String { model.graphRoot }
    private var dismissed: Set<String> { Set(dismissedRaw.split(separator: "\n").map(String.init)) }

    var body: some View {
        Group {
            if let arrangement, let accounts {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if step != .restore { header }
                            if let message {
                                Text(message).font(.caption).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
                            }
                            switch step {
                            case .setup:
                                ForEach(arrangement.graphs) { graph in setupCard(graph, arrangement: arrangement, accounts: accounts) }
                                untoldCard
                                ownRepoNote
                            case .review:
                                ForEach(arrangement.graphs) { graph in reviewCard(graph, arrangement: arrangement, accounts: accounts) }
                                untoldCard
                            case .restore:
                                RestorePane(plans: arrangement.graphs, logins: accounts.logins)
                            }
                        }
                        .padding(18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Rectangle().fill(Palette.hairline).frame(width: 1)
                    sideColumn(arrangement: arrangement, accounts: accounts)
                        .frame(width: 290)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading your graphs and git rules…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: model.settingsRevision) { await load() }
        .onAppear {
            // `-backupStep review` opens the review at launch, for screenshots, and `restored` does a
            // restore from the backups there are.
            switch UserDefaults.standard.string(forKey: "backupStep") {
            case "review": step = .review
            case "restore", "restored": step = .restore
            // A restore opens the map again, and this screen with it.
            default: if model.restoreResult != nil { step = .restore }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(step == .setup ? "Back up" : "Review and back up").font(.headline)
            Text(step == .setup
                 ? "Pick where each graph's backup goes. A backup holds what you decided and the notes you tick, because the index can be made again from your projects. Each graph goes to the account your git rules give its folders."
                 : "What each backup will write, commit and push. Files marked D come out of the backup, and its history keeps them.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Setup

    private func setupCard(_ graph: GraphPlan, arrangement: Arrangement, accounts: GitAccounts) -> some View {
        let plan = graph.backup
        let bundle = bundles[graph.id]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle().fill(colour(graph, arrangement)).frame(width: 12, height: 12)
                Text(graph.name).font(.body.weight(.semibold))
                Text(counted(arrangement.projects(inGraph: graph.id).count, "project")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if graph.isHome && arrangement.graphs.count > 1 { Text("Home").font(.caption2).foregroundStyle(Palette.gold) }
                Spacer()
                lastBackup(graph)
            }
            field("In this backup") {
                FlowLayout(spacing: 6) {
                    ForEach(graph.areaIDs.compactMap(arrangement.area)) { area in
                        HStack(spacing: 4) {
                            Circle().fill(Palette.series(area.purpose.colorSlot)).frame(width: 7, height: 7)
                            Text(area.name).font(.caption)
                            Text("\(arrangement.projects(in: area.id).count)").font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.white.opacity(0.05), in: Capsule())
                    }
                    Button("Change", action: openArrange).buttonStyle(.link).font(.caption)
                }
            }
            field("Where it goes") {
                Picker("Where", selection: Binding(get: { plan.destination }, set: { setDestination($0, graph: graph, arrangement: arrangement, accounts: accounts) })) {
                    Label("Private GitHub Repo", systemImage: "lock").tag(BackupPlan.Destination.github)
                    Label("This Mac Only", systemImage: "laptopcomputer").tag(BackupPlan.Destination.local)
                    Label("Don't Back Up", systemImage: "icloud.slash").tag(BackupPlan.Destination.none)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            switch plan.destination {
            case .github:
                githubFields(graph, accounts: accounts)
            case .local:
                Text("A git repo in Graphitree's own folder keeps every version, so you can roll back. Nothing leaves this Mac.")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 112)
            case .none:
                Text("Nothing is saved. If this Mac is lost, your decisions about these projects are lost with it.")
                    .font(.caption).foregroundStyle(.secondary).padding(.leading, 112)
            }
            if plan.destination != .none {
                field("When") {
                    Picker("When", selection: Binding(get: { plan.when }, set: { value in update(graph.id) { $0.when = value } })) {
                        Text("When Decisions Change").tag(BackupPlan.When.rebuild)
                        Text("Daily").tag(BackupPlan.When.daily)
                        Text("When I Ask").tag(BackupPlan.When.manual)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                if let note = scheduleNote(plan, graph: graph) {
                    Text(note).font(.caption).foregroundStyle(.secondary).padding(.leading, 112).fixedSize(horizontal: false, vertical: true)
                }
            }
            if plan.destination != .none, let bundle, !bundle.notesRows.isEmpty || !bundle.notesLeftOut.isEmpty { notesFields(graph, bundle) }
            ForEach(BackupWarnings.warnings(graph: graph, arrangement: arrangement, accounts: accounts, root: root, newFolders: newFolders[graph.id] ?? [], visibility: visibility[graph.id], holdsOthersFiles: holdsOthersFiles.contains(graph.id), dismissed: dismissed)) { warning in
                warningRow(warning, graph: graph)
            }
            if plan.destination != .none {
                if let bundle {
                    fileColumns(bundle, graph: graph)
                } else if let error = bundleErrors[graph.id] {
                    Text(error).font(.caption).foregroundStyle(Palette.coral)
                    // The ticks aren't shown now, and notes can be what stops it.
                    if !plan.notesFrom.isEmpty { Button("Leave Notes Out") { setNotes(plan.notesFrom, false, graph: graph) }.buttonStyle(SoftButtonStyle()) }
                } else {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Working out what this backup holds…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .modifier(RowCard())
    }

    @ViewBuilder
    private func githubFields(_ graph: GraphPlan, accounts: GitAccounts) -> some View {
        let plan = graph.backup
        let rules = BackupWarnings.loginsByFolder(graph: graph, arrangement: arrangement ?? Arrangement(labels: []), accounts: accounts, root: root)
        field("Account") {
            HStack(spacing: 8) {
                Picker("Account", selection: Binding(get: { plan.login ?? "" }, set: { login in update(graph.id) { $0.login = login.isEmpty ? nil : login } })) {
                    if plan.login == nil { Text("Pick an account").tag("") }
                    ForEach(accounts.logins, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Text(rules.isEmpty ? "No git rule covers these folders" : "Your rules: " + rules.sorted { $0.key < $1.key }.map { "\($0.value.folders.joined(separator: ", ")) → \($0.key)" }.joined(separator: "; "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        field("Repo") {
            HStack(spacing: 6) {
                Text("\(plan.login ?? "?")/").font(.callout.monospaced()).foregroundStyle(.secondary)
                TextField("name", text: Binding(get: { plan.repo }, set: { value in update(graph.id) { $0.repo = value.filter { $0.isLetter || $0.isNumber || "-_.".contains($0) } } }))
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                    .frame(maxWidth: 220)
                whoSees(visibility[graph.id])
                if let found = visibility[graph.id] {
                    Text(found != .missing ? "Exists on GitHub" : "New: created with \(plan.login ?? "this account")'s gh login").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        field("Signs as") {
            Text(plan.login.flatMap(accounts.identity(forLogin:))?.display ?? accounts.rules.global?.display ?? "git's own identity")
                .font(.caption.monospaced())
                .textSelection(.enabled)
        }
        field("Pushes to") {
            Text(BackupStore.remote(for: plan) ?? "Pick an account and a name").font(.caption.monospaced()).textSelection(.enabled)
        }
        Text("Graphitree signs and pushes each backup itself, with that account's gh login. It keeps the repo outside your rule folders, so git alone would sign it with your global identity.")
            .font(.caption2)
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.leading, 112)
    }

    /// A tick for each main folder's notes, who could read them there, and what stays here anyway.
    @ViewBuilder
    private func notesFields(_ graph: GraphPlan, _ bundle: BackupBundle) -> some View {
        field("Include notes") {
            FlowLayout(spacing: 14) {
                ForEach(bundle.notesRows) { row in
                    Toggle(isOn: Binding(get: { graph.backup.notesFrom.contains(row.id) }, set: { setNotes([row.id], $0, graph: graph) })) {
                        HStack(spacing: 4) {
                            Text(row.title).font(.caption)
                            Text("\(row.count)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .accessibilityLabel("Include \(counted(row.count, "note")) from \(row.title)")
                }
            }
        }
        VStack(alignment: .leading, spacing: 3) {
            Text(NotesBackup.readers(of: graph.backup, visibility: visibility[graph.id])).foregroundStyle(.secondary)
            if !bundle.notesLeftOut.isEmpty {
                Text("Left out, and only on this Mac:").foregroundStyle(Palette.gold).padding(.top, 3)
                ForEach(bundle.notesLeftOut.prefix(6), id: \.self) { Text($0).foregroundStyle(.secondary).textSelection(.enabled) }
                if bundle.notesLeftOut.count > 6 { Text("And \(bundle.notesLeftOut.count - 6) more.").foregroundStyle(.secondary) }
            }
        }
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 112)
    }

    private func warningRow(_ warning: BackupWarning, graph: GraphPlan) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill").foregroundStyle(Palette.gold)
            VStack(alignment: .leading, spacing: 4) {
                Text(warning.title).font(.callout.weight(.medium))
                Text(warning.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    ForEach(warning.buttons, id: \.self) { button in
                        Button(button.title) { act(button.action, graph: graph) }
                            .buttonStyle(SoftButtonStyle())
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.gold.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
    }

    private func fileColumns(_ bundle: BackupBundle, graph: GraphPlan) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                columnTitle(graph.backup.destination == .github ? "Saved to GitHub" : "Saved in git on this Mac", symbol: "checkmark", bytes: bundle.savedBytes)
                ForEach(bundle.items.filter(\.isSaved), content: itemRow)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 8) {
                columnTitle("Not in the backup", symbol: "minus", bytes: nil)
                ForEach(bundle.items.filter { !$0.isSaved }, content: itemRow)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 4)
    }

    /// What's decided that goes in no backup. It's the same for every card, so it's said once.
    @ViewBuilder
    private var untoldCard: some View {
        let untold = (arrangement?.graphs ?? []).flatMap { bundles[$0.id]?.untold ?? [] }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if !untold.isEmpty {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "questionmark.circle.fill").foregroundStyle(Palette.gold)
                VStack(alignment: .leading, spacing: 4) {
                    Text(BackupMessages.untold(untold.count)).font(.callout.weight(.medium))
                    Text("Graphitree can't tell which graph \(untold.count == 1 ? "it's" : "they're") about. So that nothing goes to the wrong account, \(untold.count == 1 ? "it stays" : "they stay") on this Mac only.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(untold.prefix(6), id: \.self) { Text($0).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle) }
                    if untold.count > 6 { Text("And \(untold.count - 6) more.").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .modifier(RowCard())
        }
    }

    private func columnTitle(_ title: String, symbol: String, bytes: Int?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.caption)
            Text(title).font(.caption.weight(.semibold))
            Spacer()
            if let bytes { Text(size(bytes)).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
        }
        .foregroundStyle(.secondary)
    }

    private func itemRow(_ item: BackupItem) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: item.isSaved ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(item.isSaved ? Palette.jade : .secondary)
                .font(.caption)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                HStack {
                    Text(item.title).font(.caption.weight(.medium))
                    Spacer()
                    if item.bytes > 0 { Text(size(item.bytes)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
                }
                Text(item.detail).font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(2)
                Text(item.why).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func lastBackup(_ graph: GraphPlan) -> some View {
        let record = model.backupRecords()[graph.id]
        if model.backingUp.contains(graph.id) {
            HStack(spacing: 4) { ProgressView().controlSize(.mini); Text("Backing up…").font(.caption) }
        } else if let error = record?.lastError, record?.lastAttempt ?? .distantPast > record?.lastSuccess ?? .distantPast {
            Label("Last backup failed", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Palette.coral).help(error)
        } else if let success = record?.lastSuccess {
            Text("Backed up \(success.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
                .help(record?.ranFrom == "background" ? "By the background job, while Graphitree was closed" : (record?.ranFrom == "command line" ? "From the graphitree command" : "From Graphitree"))
        }
    }

    /// When a backup runs on its own, and why it might not yet.
    private func scheduleNote(_ plan: BackupPlan, graph: GraphPlan) -> String? {
        if let waiting = BackupSchedule.waitingReason(plan, record: model.backupRecords()[graph.id]) { return waiting }
        let closed = model.backgroundBackupsReady ? " Also while Graphitree is closed, by the background job, which looks every four hours." : ""
        switch plan.when {
        case .rebuild: return "After you decide something, at most once an hour." + closed
        case .daily: return "Once a day." + closed
        case .manual: return nil
        }
    }

    @ViewBuilder
    private var ownRepoNote: some View {
        let out = model.outDirectory
        let config = (try? String(contentsOf: out.appendingPathComponent(".git/config"), encoding: .utf8)) ?? ""
        if let remote = FolderScan.originURL(inConfig: config) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle").foregroundStyle(.secondary)
                Text("\(out.lastPathComponent) is also a git repo of its own, pushing to \(remote). Graphitree's backups don't use it, so its history and that repo stay as they are. Anything else that commits there still does.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .modifier(RowCard())
        }
    }

    // MARK: - Review

    /// Who can see a repo, in what GitHub last said. A new one is made private.
    @ViewBuilder
    private func whoSees(_ found: BackupRemote.Visibility?) -> some View {
        switch found {
        case .onlyOwner, .missing: Label("Private", systemImage: "lock.fill").font(.caption).foregroundStyle(Palette.jade)
        case .everyone: Label("Public", systemImage: "lock.open.fill").font(.caption).foregroundStyle(Palette.coral)
        case nil: Label("Not checked yet", systemImage: "questionmark.circle").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func reviewCard(_ graph: GraphPlan, arrangement: Arrangement, accounts: GitAccounts) -> some View {
        let plan = graph.backup
        let bundle = bundles[graph.id]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                switch plan.destination {
                case .github:
                    Text("\(plan.login ?? "?")/\(plan.repo)").font(.callout.monospaced().weight(.semibold))
                    whoSees(visibility[graph.id])
                    if visibility[graph.id] == .missing { Text("new repo").font(.caption2).foregroundStyle(Palette.jade) }
                case .local:
                    Image(systemName: "laptopcomputer")
                    Text(graph.name).font(.callout.weight(.semibold))
                    Text("this Mac only").font(.caption2).foregroundStyle(.secondary)
                case .none:
                    Image(systemName: "icloud.slash")
                    Text("\(graph.name) isn't backed up").font(.callout)
                }
                Spacer()
                if plan.destination != .none, let bundle {
                    Text("\(graph.name) · \(counted(bundle.decisions, "decision")) in \(bundle.files.count) files").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if plan.destination != .none {
                if let bundle {
                    if let lines = diffs[graph.id] {
                        if let note = BackupDiff.note(lines) {
                            Text(note).font(.caption).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            if lines.isEmpty { Text("Nothing changed since the last backup.").font(.caption).foregroundStyle(.secondary) }
                            ForEach(lines) { line in
                                HStack(spacing: 8) {
                                    Text(line.status).font(.caption.monospaced().weight(.bold)).foregroundStyle(line.status == "A" ? Palette.jade : line.status == "D" ? Palette.coral : Palette.gold).frame(width: 14)
                                    Text(line.path).font(.caption.monospaced())
                                    Spacer()
                                    Text(line.detail).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(8)
                        .background(Color.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 8))
                    }
                    field("Message") {
                        TextField("Message", text: Binding(
                            get: { commitMessages[graph.id] ?? BackupMessages.defaultMessage(graph: graph, decisions: bundle.decisions) },
                            set: { commitMessages[graph.id] = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                    }
                    if let log = model.backupLogs[graph.id], !log.isEmpty {
                        Text(log).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let result = results[graph.id] { Text(result).font(.caption).foregroundStyle(Palette.gold) }
                } else if let error = bundleErrors[graph.id] {
                    Text(error).font(.caption).foregroundStyle(Palette.coral)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .modifier(RowCard())
    }

    // MARK: - Side column

    private func sideColumn(arrangement: Arrangement, accounts: GitAccounts) -> some View {
        let active = arrangement.graphs.filter { $0.backup.destination != .none }
        let ready = active.allSatisfy { $0.backup.destination == .local || BackupStore.remote(for: $0.backup) != nil }
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("What gets saved, and why").font(.headline)
                    principle("checkmark", "Save what you decided.", "Labels, separate graphs, cleanup decisions, what you left out, and the notes you tick. Nothing else can bring those back.")
                    principle("xmark", "Skip what can be made again.", "The index comes from your projects, and your code has its own repos.")
                    principle("arrow.triangle.branch", "Keep graphs apart.", "A backup only has what's about its own projects. What Graphitree can't place goes in none.")
                    principle("lock", "Follow your git rules.", "Each graph goes to the account your rules give its folders, signed as that account.")
                    Text("Your git rules").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
                    ForEach(accounts.rules.rules) { rule in
                        ruleRow(BackupWarnings.describe(rule.folder, root: root), folderKey: rule.folder, identity: rule.identity, accounts: accounts)
                    }
                    ruleRow("Everything else", folderKey: "", identity: accounts.rules.global, accounts: accounts)
                    Text("Read from your git config and gh's signed-in accounts. Pick the account once if the guess is wrong.")
                        .font(.caption2).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                    if accounts.logins.isEmpty {
                        Text("gh isn't signed in to any GitHub account, so only This Mac Only works for now. Sign in with `gh auth login`.")
                            .font(.caption).foregroundStyle(Palette.coral).fixedSize(horizontal: false, vertical: true)
                    }
                    if step != .restore {
                        Button("Restore from Backup…", systemImage: "clock.arrow.circlepath") { step = .restore }
                            .buttonStyle(.link)
                            .font(.caption)
                            .padding(.top, 6)
                    }
                }
                .padding(14)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            HStack(spacing: 8) {
                if step == .restore {
                    Button("Back", systemImage: "chevron.left") {
                        model.finishRestore()
                        step = .setup
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(SoftButtonStyle())
                    .disabled(model.isRestoring)
                    Text("Nothing you have is replaced.").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                } else if step == .review {
                    Button("Back", systemImage: "chevron.left") { step = .setup }
                        .labelStyle(.iconOnly)
                        .buttonStyle(SoftButtonStyle())
                    Spacer()
                    Button(model.backingUp.isEmpty ? "Back Up Now" : "Backing Up…") { Task { await backUpAll(arrangement: arrangement, accounts: accounts) } }
                        .buttonStyle(GoldButtonStyle())
                        .disabled(active.isEmpty || !ready || !model.backingUp.isEmpty || active.contains { bundles[$0.id] == nil })
                } else {
                    let stopped = active.filter { bundleErrors[$0.id] != nil }.map(\.name)
                    Text(!stopped.isEmpty ? "\(stopped.joined(separator: " and ")) can't be backed up yet." : active.isEmpty ? "Nothing is set to be backed up." : "\(active.count) of \(arrangement.graphs.count) graph\(arrangement.graphs.count == 1 ? "" : "s") will be saved.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Review") { Task { await openReview(arrangement: arrangement) } }
                        .buttonStyle(GoldButtonStyle())
                        .disabled(active.isEmpty || !ready)
                }
            }
            .padding(12)
        }
    }

    private func principle(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).font(.caption).foregroundStyle(symbol == "xmark" ? .secondary : Palette.jade).frame(width: 14).padding(.top, 2)
            (Text(title).fontWeight(.semibold) + Text(" " + detail)).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func ruleRow(_ folder: String, folderKey: String, identity: GitIdentity?, accounts: GitAccounts) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: "folder").font(.caption)
                Text(folderKey.isEmpty ? folder : folder.hasSuffix("/") ? folder : folder + "/").font(.caption.weight(.medium))
                Spacer()
                Picker("Login", selection: Binding(
                    get: { accounts.loginByFolder[folderKey] ?? "" },
                    set: { login in
                        guard !login.isEmpty else { return }
                        model.confirmLogin(login, forRuleFolder: folderKey)
                        self.accounts?.loginByFolder[folderKey] = login
                    }
                )) {
                    if accounts.loginByFolder[folderKey] == nil { Text("Pick").tag("") }
                    ForEach(accounts.logins, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .controlSize(.small)
            }
            Text(identity?.display ?? "no identity set").font(.caption2.monospaced()).foregroundStyle(.tertiary).lineLimit(1)
        }
    }

    // MARK: - Actions

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(width: 102, alignment: .trailing)
            content()
            Spacer(minLength: 0)
        }
    }

    private func colour(_ graph: GraphPlan, _ arrangement: Arrangement) -> Color {
        let areas = graph.areaIDs.compactMap(arrangement.area)
        return areas.count == 1 ? Palette.series(areas[0].purpose.colorSlot) : Palette.gold
    }

    private func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }

    /// Changes one graph's backup settings and saves them. They're in the backup too, so it's built
    /// again.
    private func update(_ graphID: String, _ edit: (inout BackupPlan) -> Void) {
        guard var arrangement, let index = arrangement.graphs.firstIndex(where: { $0.id == graphID }) else { return }
        var plan = arrangement.graphs[index].backup
        edit(&plan)
        guard plan != arrangement.graphs[index].backup else { return }
        let repoChanged = plan.repo != arrangement.graphs[index].backup.repo || plan.login != arrangement.graphs[index].backup.login
        arrangement.setBackup(plan, forGraph: graphID)
        self.arrangement = arrangement
        if repoChanged {
            visibility[graphID] = nil
            holdsOthersFiles.remove(graphID)
        }
        message = model.saveGraphPlans(arrangement.graphs)
        if plan.destination != .none { Task { await buildBundle(graphID, arrangement: arrangement) } }
    }

    /// Notes go in one backup at most, so a tick here can take one off another card.
    private func setNotes(_ folders: [String], _ isOn: Bool, graph: GraphPlan) {
        guard var arrangement else { return }
        let before = arrangement.graphs
        for folder in folders { arrangement.setNotes(folder, isOn, forGraph: graph.id) }
        self.arrangement = arrangement
        message = model.saveGraphPlans(arrangement.graphs)
        let changed = zip(before, arrangement.graphs).filter { $0 != $1 && $1.backup.destination != .none }.map(\.1.id)
        Task { for id in changed { await buildBundle(id, arrangement: arrangement) } }
    }

    private func setDestination(_ destination: BackupPlan.Destination, graph: GraphPlan, arrangement: Arrangement, accounts: GitAccounts) {
        update(graph.id) { plan in
            plan.destination = destination
            if destination == .github {
                if plan.login == nil { plan.login = BackupWarnings.suggestedLogin(graph: graph, arrangement: arrangement, accounts: accounts, root: root) }
                if plan.repo.isEmpty { plan.repo = GraphPlan.suggestedRepo(for: graph.name) }
            }
        }
    }

    private func act(_ action: BackupWarning.Action, graph: GraphPlan) {
        switch action {
        case .dismiss(let id):
            dismissedRaw = dismissed.union([id]).sorted().joined(separator: "\n")
        case .useLogin(let login):
            update(graph.id) { $0.login = login }
        case .newRepo(let name):
            update(graph.id) { $0.repo = name }
        case .place(let folders):
            message = model.place(folders, inGraph: graph.id)
        case .splitByAccount:
            guard let opened = arrangement, let accounts else { return }
            var arrangement = opened
            let root = self.root
            let made = arrangement.splitByAccount(graph.id) { accounts.login(for: (root as NSString).appendingPathComponent($0)) }
            guard !made.isEmpty else { return }
            Task {
                let failure = await model.saveArrangement(arrangement, from: opened)
                message = failure ?? "Split into \(arrangement.graphs.count) graphs, one per account. Check each one's repo below."
            }
        }
    }

    private func load() async {
        let loaded = await model.loadArrangement()
        accounts = await model.gitAccounts(for: loaded)
        let owners = DecisionOwners(arrangement: loaded, map: model.folderMap(), plans: GraphPlans.load(from: model.outDirectory))
        let new = Dictionary(uniqueKeysWithValues: loaded.graphs.map { ($0.id, owners.newFolders(in: $0)) })
        let changed = arrangement.map { $0.graphs != loaded.graphs || $0.placement != loaded.placement || $0.labels != loaded.labels || newFolders != new } ?? true
        arrangement = loaded
        newFolders = new
        if changed { await buildBundles(loaded) }
        if step == .review, diffs.isEmpty { await openReview(arrangement: loaded) }
    }

    private func buildBundles(_ arrangement: Arrangement) async {
        bundles = [:]
        bundleErrors = [:]
        for graph in arrangement.graphs where graph.backup.destination != .none {
            await buildBundle(graph.id, arrangement: arrangement)
        }
    }

    private func buildBundle(_ graphID: String, arrangement: Arrangement) async {
        switch await model.backupBundle(for: graphID, arrangement: arrangement) {
        case .success(let bundle):
            bundles[graphID] = bundle
            bundleErrors[graphID] = nil
        case .failure(let error):
            bundles[graphID] = nil
            bundleErrors[graphID] = error.message
        }
    }

    /// Builds each backup fresh, compares it with its repo's copy, and asks GitHub whether each repo
    /// exists and whether Graphitree wrote its history.
    private func openReview(arrangement: Arrangement) async {
        step = .review
        diffs = [:]
        for graph in arrangement.graphs where graph.backup.destination != .none {
            await buildBundle(graph.id, arrangement: arrangement)
            guard let bundle = bundles[graph.id] else { continue }
            let mirror = BackupStore.mirror(for: graph.backup, graph: graph)
            diffs[graph.id] = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: BackupDiff.lines(bundle: bundle, mirror: mirror)) }
            }
            if graph.backup.destination == .github, let login = graph.backup.login, !graph.backup.repo.isEmpty, let remote = BackupStore.remote(for: graph.backup) {
                let repo = graph.backup.repo
                let (found, others): (BackupRemote.Visibility?, Bool) = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let found = try? BackupRemote.look(at: remote, as: login)
                        let exists = found == .onlyOwner || found == .everyone
                        continuation.resume(returning: (found, exists && BackupRemote.holdsOthersFiles(login: login, repo: repo) == true))
                    }
                }
                // The repo's name can be edited meanwhile, and this answer isn't about the new one.
                guard self.arrangement?.graphs.first(where: { $0.id == graph.id })?.backup == graph.backup else { continue }
                visibility[graph.id] = found
                if others { holdsOthersFiles.insert(graph.id) } else { holdsOthersFiles.remove(graph.id) }
            }
        }
    }

    private func backUpAll(arrangement: Arrangement, accounts: GitAccounts) async {
        message = nil
        for graph in arrangement.graphs where graph.backup.destination != .none {
            let identity = BackupJob.identity(for: graph, accounts: accounts)
            let text = commitMessages[graph.id] ?? BackupMessages.defaultMessage(graph: graph, decisions: bundles[graph.id]?.decisions ?? 0)
            switch await model.backUp(graphID: graph.id, arrangement: arrangement, identity: identity, message: text) {
            case .success(let outcome): results[graph.id] = outcome
            case .failure(let error): results[graph.id] = error.message
            }
        }
        visibility = [:]
        await openReview(arrangement: arrangement)
    }
}
