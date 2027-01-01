import SwiftUI

// The Playbook's Starters tab: the repos that can get a starter, with what each seeded repo did with
// its starter since.

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

// MARK: - Starters

struct PlaybookStartersTab: View {
    @Environment(AppModel.self) private var model
    /// Changes when the playbook does, so previews are built from what's saved.
    let playbookRevision: Int
    /// Told how many repos can get a starter, after each look.
    var offersChanged: (Int) -> Void = { _ in }

    @State private var survey = Seeds.Survey()
    /// Whether gh gave any logins, so remotes could be checked too.
    @State private var checksRemotes = true
    @State private var isLoaded = false
    @State private var previewing: Seeds.Repo?
    @State private var isWriting = false
    @State private var opened: String?
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let message {
                Text(message).font(.caption).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
            }
            if !isLoaded {
                ProgressView().controlSize(.small)
            } else if survey.repos.isEmpty && survey.shared.isEmpty {
                Text("Starters are for a knowledge base of several repos with folder labels. Label the main folders in Folders first.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                group("Can get a starter", detail: "No instructions or skills of their own yet.", repos: survey.offers) { offerRow($0) }
                group("Shared with others", detail: "Nothing of their own yet. Others see whatever you commit here.", repos: survey.sharedOffers) { offerRow($0) }
                group("Seeded", detail: "Graphitree wrote their starter once and won't touch it again.", repos: seeded) { seededRow($0) }
                group("Their own setup", detail: "Left alone.", repos: own) { ownRow($0) }
                group("Skipped", detail: "", repos: skipped) { skippedRow($0) }
                footer
            }
        }
        .task(id: playbookRevision) { await reload() }
        .sheet(item: $previewing) { repo in
            StarterPreview(repo: repo, items: model.starter(for: repo)) { items in
                previewing = nil
                write(repo, items: items)
            } cancel: {
                previewing = nil
            }
            .environment(model)
        }
    }

    /// Every repo, shared ones included, in path order.
    private var all: [Seeds.Repo] { (survey.repos + survey.shared).sorted { $0.path < $1.path } }
    private var seeded: [Seeds.Repo] { all.filter { if case .seeded = $0.state { return true } else { return false } } }
    /// Shared repos with their own setup are only counted in the footer.
    private var own: [Seeds.Repo] { survey.repos.filter(hasOwnSetup) }
    private var skipped: [Seeds.Repo] { all.filter { $0.state == .skipped } }

    private func hasOwnSetup(_ repo: Seeds.Repo) -> Bool {
        if case .ownSetup = repo.state { return true } else { return false }
    }

    private func reload() async {
        survey = await model.starterSurvey()
        checksRemotes = !(await model.starterOwners().logins.isEmpty)
        offersChanged(survey.offers.count)
        isLoaded = true
    }

    private func setSkipped(_ repo: Seeds.Repo, _ skipped: Bool) {
        message = model.setStarterSkipped(repo.path, skipped)
        Task { await reload() }
    }

    private func write(_ repo: Seeds.Repo, items: [Seeds.Item]) {
        isWriting = true
        Task {
            say(await model.seed(repo, items: items), about: repo, items: items)
            isWriting = false
            await reload()
        }
    }

    private func say(_ outcome: Result<Seeds.WriteResult, Error>, about repo: Seeds.Repo, items: [Seeds.Item]) {
        switch outcome {
        case .success(let result):
            var parts = ["Wrote \(result.written.count) file\(result.written.count == 1 ? "" : "s") in \(repo.path)"]
            let served = Set(items.filter(\.isServed).map(\.path))
            let forClaude = result.linked.filter { !served.contains($0) }
            let servedSkills = Set(result.linked.filter { served.contains($0) }.map { ($0 as NSString).lastPathComponent })
            if !forClaude.isEmpty { parts.append("linked \(forClaude.count) skill\(forClaude.count == 1 ? "" : "s") for Claude Code") }
            if !servedSkills.isEmpty { parts.append("linked \(servedSkills.count) skill\(servedSkills.count == 1 ? "" : "s") the workflow serves, kept out of git") }
            if !result.left.isEmpty { parts.append("left \(result.left.count) that were already there") }
            message = parts.joined(separator: ", ") + ". Nothing is committed." + (result.problems.isEmpty ? "" : " " + result.problems.joined(separator: " "))
        case .failure(let error):
            message = "Couldn't write the starter: \(error.localizedDescription)"
        }
    }

    @ViewBuilder
    private func group(_ title: String, detail: String, repos: [Seeds.Repo], row: @escaping (Seeds.Repo) -> some View) -> some View {
        if !repos.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.caption.weight(.semibold)).tracking(0.8).textCase(.uppercase).foregroundStyle(Palette.gold.opacity(0.85))
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(repos) { row($0) }
            }
            .modifier(RowCard())
        }
    }

    private func offerRow(_ repo: Seeds.Repo) -> some View {
        HStack(spacing: 8) {
            Text(repo.path).font(.callout.monospaced())
            side(repo)
            if repo.isNew {
                Text("New")
                    .help("Made in the last two weeks").font(.caption2.weight(.semibold)).padding(.horizontal, 6).padding(.vertical, 2).background(Palette.gold, in: Capsule()).foregroundStyle(.black)
            }
            Spacer()
            Button("Skip") { setSkipped(repo, true) }.controlSize(.small)
            Button("Preview…") { previewing = repo }.controlSize(.small).disabled(isWriting)
        }
    }

    @ViewBuilder
    private func seededRow(_ repo: Seeds.Repo) -> some View {
        let isOpen = opened == repo.path
        VStack(alignment: .leading, spacing: 6) {
            Button {
                opened = isOpen ? nil : repo.path
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(.secondary).frame(width: 10)
                    Text(repo.path).font(.callout.monospaced())
                    side(repo)
                    if case .seeded(let record) = repo.state {
                        Text(PlaybookFile.day(record.seededAt)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("What It Added").font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen { StarterChanges(statuses: model.starterStatus(of: repo.path)).padding(.leading, 18) }
        }
    }

    private func ownRow(_ repo: Seeds.Repo) -> some View {
        HStack(spacing: 8) {
            Text(repo.path).font(.callout.monospaced())
            side(repo)
            Spacer()
            if case .ownSetup(let markers) = repo.state {
                Text(markers.prefix(3).joined(separator: ", ") + (markers.count > 3 ? " and \(markers.count - 3) more" : ""))
                    .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func skippedRow(_ repo: Seeds.Repo) -> some View {
        HStack(spacing: 8) {
            Text(repo.path).font(.callout.monospaced())
            side(repo)
            Spacer()
            Button("Offer Again") { setSkipped(repo, false) }.controlSize(.small)
        }
    }

    /// The repo's purpose, and the account it pushes to when that isn't one of the person's.
    private func side(_ repo: Seeds.Repo) -> some View {
        HStack(spacing: 4) {
            if let purpose = repo.purpose {
                Circle().fill(Palette.series(purpose.colorSlot)).frame(width: 6, height: 6)
                Text(purpose.title)
                    .help("Its purpose: its area in Arrange, else its main folder's label in Folders.")
            }
            if let account = repo.othersAccount {
                Text("· pushes to \(account)")
                    .foregroundStyle(Palette.gold)
                    .help("Its remote is on GitHub under \(account), which isn't one of your signed-in accounts, so it counts as shared.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var footer: some View {
        let sharedOwn = survey.shared.filter(hasOwnSetup).count
        let notes = [
            "A repo's side comes from its purpose, never its folder's name" + (checksRemotes
                ? ", and from its remote: one that pushes to a GitHub account that isn't yours counts as shared."
                : ". Sign in to the GitHub command (gh) to check remotes too: then one that pushes to an account that isn't yours counts as shared."),
            sharedOwn == 0 ? nil : "\(sharedOwn) shared repo\(sharedOwn == 1 ? " has" : "s have") a setup of \(sharedOwn == 1 ? "its" : "their") own: read into the knowledge base, left alone.",
            survey.unlabelled.isEmpty ? nil : "\(survey.unlabelled.count) repo\(survey.unlabelled.count == 1 ? " is" : "s are") in folders with no label yet. Label them in Folders to see them here.",
        ].compactMap { $0 }
        ForEach(notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
    }
}

/// What a seeded repo did with each file since.
struct StarterChanges: View {
    let statuses: [Seeds.FileStatus]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if statuses.isEmpty { Text("Nothing on record.").font(.caption).foregroundStyle(.secondary) }
            ForEach(statuses) { file in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(file.path).font(.caption.monospaced())
                        Text(describe(file)).font(.caption).foregroundStyle(file.state == .changed ? Palette.gold : .secondary)
                    }
                    if !file.added.isEmpty {
                        Text(file.added.prefix(24).joined(separator: "\n") + (file.added.count > 24 ? "\n…and \(file.added.count - 24) more" : ""))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
    }

    private func describe(_ file: Seeds.FileStatus) -> String {
        switch file.state {
        case .unchanged: return file.isLink ? "link as made" : "unchanged"
        case .gone: return file.isLink ? "link removed or changed" : "deleted"
        case .changed:
            var parts: [String] = []
            if !file.added.isEmpty { parts.append("\(file.added.count) line\(file.added.count == 1 ? "" : "s") added or reworded") }
            if file.removed > 0 { parts.append("\(file.removed) taken out") }
            return parts.isEmpty ? "changed" : parts.joined(separator: ", ")
        }
    }
}

/// Every file a starter would write, shown before anything is written.
private struct StarterPreview: View {
    let repo: Seeds.Repo
    let items: [Seeds.Item]
    let write: ([Seeds.Item]) -> Void
    let cancel: () -> Void

    @Environment(AppModel.self) private var model
    @State private var shown: String?
    @State private var notes: NotesLook?

    private var serves: Bool { WorkflowServing.servesStarter(items) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Starter for \(repo.path)").font(.title3.weight(.semibold))
            Text(items.contains(where: \.isServed)
                 ? "Written once and never changed by Graphitree again, except the skills your workflow's stations use: those are links to Graphitree's served copies, so they change with your skills, and they're kept out of git. Nothing that's already there is touched, and nothing is committed. If this repo is public, the other files will be too once you commit them."
                 : "Written once and never changed by Graphitree again. Nothing that's already there is touched, and nothing is committed. If this repo is public, these files will be too once you commit them.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let notes, serves { WorkflowServedNotes(look: notes, project: repo.path) }
            if repo.isShared {
                Label {
                    Text(sharedWarning)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "person.2")
                }
                .font(.callout)
                .foregroundStyle(Palette.gold)
            }
            List(items, selection: $shown) { item in
                HStack(spacing: 8) {
                    Image(systemName: icon(item)).foregroundStyle(item.isTaken ? Color.secondary : Palette.gold).frame(width: 16)
                    Text(item.path).font(.callout.monospaced())
                    Spacer()
                    Text(note(item)).font(.caption).foregroundStyle(.secondary)
                }
                .tag(item.path)
            }
            .frame(height: min(CGFloat(items.count) * 28 + 12, 200))
            ScrollView {
                Text(text(of: shown ?? items.first?.path))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(minHeight: 220)
            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button("Write Starter") { write(items) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(items.allSatisfy(\.isTaken) || serves && notes == nil)
            }
        }
        .padding(20)
        .frame(width: 640, height: (repo.isShared ? 680 : 600) + (serves ? 28 : 0))
        .task { notes = await WorkflowServeActions.notes(model: model) }
    }

    private var sharedWarning: String {
        let why: String
        if let account = repo.othersAccount {
            why = "This repo pushes to \(account) on GitHub, which isn't one of your accounts, so it counts as shared" + (repo.purpose.map { " even though its purpose is \($0.title)" } ?? "") + "."
        } else {
            why = "Its purpose is \(repo.purpose?.title ?? "a shared one"), which you share with others."
        }
        return why + " Once you commit these files, everyone with access to the repo sees them: your rules, your stack for \(repo.folder)/, and the lines about asking your knowledge base, which only work where Graphitree is installed. Read AGENTS.md first, and after writing, take out anything that shouldn't be there before you commit."
    }

    private func icon(_ item: Seeds.Item) -> String {
        if item.isTaken { return "minus.circle" }
        if case .link = item.kind { return "link" }
        return "doc.badge.plus"
    }

    private func note(_ item: Seeds.Item) -> String {
        if item.isTaken { return "already there, left alone" }
        if item.isServed { return "served by the workflow, kept out of git" }
        if case .link(let target) = item.kind { return "link to \(target), for Claude Code" }
        return "new"
    }

    private func text(of path: String?) -> String {
        guard let item = items.first(where: { $0.path == path }) else { return "" }
        switch item.kind {
        case .file(let text): return text
        case .link(let target):
            if item.isServed && !target.hasPrefix("../") {
                return "A link to \(AgentGuide.abbreviate(target)), the copy Graphitree keeps of this skill because a station in your workflow uses it. It changes when you change the skill in Workflow. Listed in .git/info/exclude, so it's never committed."
            }
            if item.isServed {
                return "A link to \(target), so Claude Code, which doesn't read .agents/skills yet, sees the skill your workflow serves. Listed in .git/info/exclude, so it's never committed."
            }
            return "A link to \(target), so Claude Code, which doesn't read .agents/skills yet, sees the same skill."
        }
    }
}
