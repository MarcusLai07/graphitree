import SwiftUI

/// Restore from Backup: pick backups (this folder's, or any GitHub repo Graphitree wrote), and what
/// they hold, notes included, is added to the folder in use. Nothing that's there is replaced or taken away.
struct RestorePane: View {
    @Environment(AppModel.self) private var model
    let plans: [GraphPlan]
    let logins: [String]

    @State private var sources: [BackupRestore.Source] = []
    @State private var picked: Set<String> = []
    @State private var login = ""
    @State private var repo = ""

    private var chosen: [BackupRestore.Source] { sources.filter { picked.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Restore from backup").font(.headline)
                Text("Adds the decisions and notes in the backups you pick to the ones you have for \(AgentGuide.abbreviate(model.graphRoot)). Yours stay as they are, and restoring twice adds nothing the second time. Claude then reads a restored repo's notes from Graphitree, with any it had there itself.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            sourcesCard
            HStack(spacing: 10) {
                Button(model.isRestoring ? "Restoring…" : "Restore \(chosen.count == 1 ? "1 Backup" : "\(chosen.count) Backups")") {
                    Task { await model.restore(chosen) }
                }
                .buttonStyle(GoldButtonStyle())
                .disabled(chosen.isEmpty || model.isRestoring)
                if chosen.count > 1 {
                    Text("Where two label the same folder, the first one counts.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.isRestoring, !model.restoreLog.isEmpty {
                Text(model.restoreLog.trimmingCharacters(in: .newlines)).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            switch model.restoreResult {
            case .success(let added): resultCard(added)
            case .failure(let error): Text(error.message).font(.caption).foregroundStyle(Palette.coral).fixedSize(horizontal: false, vertical: true)
            case nil: EmptyView()
            }
        }
        .task {
            setUp()
            // For screenshots (see BackupView).
            if UserDefaults.standard.string(forKey: "backupStep") == "restored", model.restoreResult == nil { await model.restore(chosen) }
        }
    }

    private var sourcesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Backups").font(.body.weight(.semibold))
            if sources.isEmpty {
                Text("None are set up here. Add a backup repo below: any repo Graphitree backed up to works, from this Mac or another.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(sources) { source in
                Toggle(isOn: Binding(get: { picked.contains(source.id) }, set: { on in
                    if on { picked.insert(source.id) } else { picked.remove(source.id) }
                })) {
                    HStack(spacing: 6) {
                        Image(systemName: source.login == nil ? "laptopcomputer" : "lock").font(.caption).foregroundStyle(.secondary)
                        Text(source.name).font(.callout)
                        if let login = source.login, !source.name.hasPrefix(login + "/") {
                            Text("as \(login)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.checkbox)
            }
            Divider().padding(.vertical, 2)
            HStack(spacing: 8) {
                Text("Add a repo").font(.caption).foregroundStyle(.secondary)
                Picker("Account", selection: $login) {
                    if logins.isEmpty { Text("No gh account").tag("") }
                    ForEach(logins, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .controlSize(.small)
                Text("/").foregroundStyle(.secondary)
                TextField("personal-kb", text: $repo)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .frame(width: 160)
                    .onSubmit(addRepo)
                Button("Add", action: addRepo)
                    .buttonStyle(SoftButtonStyle())
                    .disabled(login.isEmpty || repo.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .modifier(RowCard())
    }

    private func resultCard(_ added: BackupRestore.Added) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Restored", systemImage: "checkmark.circle").font(.callout.weight(.semibold)).foregroundStyle(Palette.jade)
            ForEach(added.summary, id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
            list("Couldn't be restored", added.lost, note: "If a project isn't indexed yet, restore again once it is.")
            list("No longer needed", added.notNeeded, note: "These are about things the index doesn't have any more.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(RowCard())
    }

    @ViewBuilder
    private func list(_ title: String, _ lines: [String], note: String) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(title) (\(lines.count))").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(lines.prefix(12), id: \.self) { Text($0).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                if lines.count > 12 { Text("And \(lines.count - 12) more.").font(.caption).foregroundStyle(.secondary) }
                Text(note).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 4)
        }
    }

    private func setUp() {
        guard sources.isEmpty else { return }
        sources = BackupRestore.sources(plans: plans)
        picked = Set(sources.map(\.id))
        login = logins.first ?? ""
    }

    private func addRepo() {
        var name = repo.trimmingCharacters(in: .whitespaces)
        // A pasted "owner/repo" or URL works too.
        if let url = URL(string: name), url.host == "github.com" { name = url.path }
        let parts = name.split(separator: "/").map(String.init).filter { !$0.isEmpty }
        let owner = parts.count >= 2 ? parts[parts.count - 2] : login
        let repoName = (parts.last ?? "").replacingOccurrences(of: ".git", with: "")
        guard !repoName.isEmpty, !owner.isEmpty else { return }
        var source = BackupRestore.Source.github(login: owner, repo: repoName)
        source.login = logins.contains(owner) ? owner : login
        if !sources.contains(where: { $0.id == source.id }) { sources.append(source) }
        picked.insert(source.id)
        repo = ""
    }
}
