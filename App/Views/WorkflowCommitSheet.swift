import SwiftUI

/// Committing and pushing the workflow's notice in served repos. It says what happens in each one
/// first, does it, then says how each went.
struct WorkflowCommitSheet: View {
    @Environment(AppModel.self) private var model
    let items: [Item]
    /// Called when the sheet closes.
    let done: () -> Void

    struct Item: Identifiable {
        /// The repo's full path.
        let path: String
        let repo: Seeds.Repo
        let look: WorkflowCommit.Look
        var id: String { path }
        var step: WorkflowCommit.Step { WorkflowCommit.step(look) }
    }

    @State private var picked: Set<String> = []
    @State private var confirmsShared = false
    @State private var outcomes: [String: WorkflowCommit.Outcome] = [:]
    @State private var isSending = false
    @State private var isDone = false

    private var hasShared: Bool { items.contains { $0.repo.isShared } }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(isDone ? WorkflowNoticeResults.summary(Array(outcomes.values))
                     : "One commit in each repo, with only the notice's file in it. Your other changes stay as they are.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if hasShared && !isDone { sharedWarning }
                    if isDone || isSending {
                        WorkflowNoticeResults(items: items.filter { picked.contains($0.path) }.map { ($0.path, $0.repo.path) }, outcomes: outcomes)
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(items) { item in
                                if item.id != items.first?.id { Rectangle().fill(Palette.hairline).frame(height: 1) }
                                row(item)
                            }
                        }
                        .cardSurface()
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            HStack {
                if isSending { ProgressView().controlSize(.small) }
                Spacer()
                if isDone {
                    Button("Done", action: done).buttonStyle(GoldButtonStyle()).keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", action: done).buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction).disabled(isSending)
                    Button(picked.count == 1 ? "Commit and Push 1 Repo" : "Commit and Push \(picked.count) Repos", action: send)
                        .buttonStyle(GoldButtonStyle())
                        .keyboardShortcut(.defaultAction)
                        .disabled(isSending || picked.isEmpty || (hasShared && !confirmsShared))
                }
            }
            .padding(14)
        }
        .frame(width: 640, height: items.count > 4 ? 560 : 400)
        .background(Palette.panel)
        .interactiveDismissDisabled(isSending)
        .onAppear { picked = Set(items.filter(\.step.doesSomething).map(\.path)) }
    }

    private var title: String {
        items.count == 1 ? "Commit and Push the Notice in \(items[0].repo.path)" : "Commit and Push the Notices"
    }

    private var sharedWarning: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("This repo is shared, so others will see the commit and the notice.", systemImage: "exclamationmark.triangle").foregroundStyle(Palette.coral)
            Toggle("Commit and push it anyway", isOn: $confirmsShared)
        }
        .modifier(RowCard(padding: 14))
    }

    private func row(_ item: Item) -> some View {
        let step = item.step
        return Toggle(isOn: Binding(get: { picked.contains(item.path) }, set: { if $0 { picked.insert(item.path) } else { picked.remove(item.path) } })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.repo.path).font(.body.weight(.medium))
                Text(step.text)
                    .font(.callout)
                    .foregroundStyle(step.isWarning ? Palette.coral : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 4)
        }
        .toggleStyle(.checkbox)
        .disabled(!step.doesSomething)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func send() {
        isSending = true
        let files = items.filter { picked.contains($0.path) }.map { (path: $0.path, file: $0.look.file) }
        Task {
            await WorkflowServeActions.send(files, model: model) { outcomes[$0] = $1 }
            isSending = false
            isDone = true
        }
    }
}

/// How committing and pushing went, repo by repo, filling in as each one finishes.
struct WorkflowNoticeResults: View {
    /// The repo's full path, and its name in the list.
    let items: [(path: String, name: String)]
    let outcomes: [String: WorkflowCommit.Outcome]
    /// What went wrong before the commit, such as links that couldn't be made.
    var problems: [String: String] = [:]
    /// What each repo has of its own, once it's been served, and how to set it up.
    var facts: [String: WorkflowSetup.Facts] = [:]
    var isSetUp: Set<String> = []
    var setUp: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items, id: \.path) { item in
                if item.path != items.first?.path { Rectangle().fill(Palette.hairline).frame(height: 1) }
                row(item.path, item.name)
            }
        }
        .cardSurface()
    }

    private func row(_ path: String, _ name: String) -> some View {
        let outcome = outcomes[path]
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body.weight(.medium))
                if let problem = problems[path] {
                    Text(problem).font(.callout).foregroundStyle(Palette.coral).fixedSize(horizontal: false, vertical: true)
                }
                if let outcome {
                    Text(outcome.text)
                        .font(.callout)
                        .foregroundStyle(outcome.state == .ready ? .secondary : Palette.coral)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else if problems[path] == nil {
                    Text("Working on it…").font(.callout).foregroundStyle(.tertiary)
                }
                if outcome != nil, let has = facts[path] {
                    Text(has.hasOwn ? "Has \(has.words)" : "No instructions of its own yet").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if outcome != nil, facts[path] != nil, let setUp {
                if isSetUp.contains(path) {
                    Text("Set up").font(.callout).foregroundStyle(.secondary)
                } else {
                    Button("Set Up…") { setUp(path) }
                        .buttonStyle(SoftButtonStyle())
                        .fixedSize()
                        .accessibilityLabel("Set up \(name)")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func summary(_ outcomes: [WorkflowCommit.Outcome]) -> String {
        let ready = outcomes.filter { $0.state == .ready }.count
        if ready == outcomes.count { return ready == 1 ? "New sessions there see the workflow." : "New sessions in all \(ready) see the workflow." }
        return "\(ready) ready, \(outcomes.count - ready) with something left for you."
    }
}
