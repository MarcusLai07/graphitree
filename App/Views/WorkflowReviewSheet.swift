import SwiftUI

/// What waits to be saved: each change in words, a skill's with its old and new text, and what
/// saving does in every served repo. Nothing is written until Save.
struct WorkflowReviewSheet: View {
    /// What changes in the workflow itself.
    let changes: [String]
    let skills: [SkillDiff.Change]
    let effects: [WorkflowServing.Effect]
    /// What these change was saved again since they were started.
    let isBehind: Bool
    /// Why the last try at saving didn't work.
    let problem: String?
    let save: () -> Void
    let discard: () -> Void
    let close: () -> Void

    @State private var isDiscarding = false
    /// The skills whose text is open.
    @State private var open: Set<UUID> = []

    private var reached: Int { effects.filter { !$0.isGone }.count }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Review Changes").font(.headline)
                Text("Your repos and AI tools keep what's saved until you save this.").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if isBehind {
                        Text("Something here was saved again after you started these changes. Saving replaces it with yours, so the list also shows what that undoes.")
                            .font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("What changes").font(.subheadline.weight(.semibold))
                        ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
                            Label(change, systemImage: "circle.fill").labelStyle(BulletLabelStyle()).font(.callout)
                        }
                        ForEach(skills) { skillRow($0) }
                    }
                    reposSection
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            if !skills.isEmpty, reached > 0 {
                Text("A changed skill reaches every repo it's served to when you press \(saveTitle).").font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .top], 14)
            }
            // Beside the button just pressed, not in the part that scrolls.
            if let problem {
                Text(problem).font(.callout).foregroundStyle(Palette.coral).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding([.horizontal, .top], 14)
            }
            HStack {
                Button("Discard…") { isDiscarding = true }.buttonStyle(SoftButtonStyle())
                Spacer()
                Button("Keep Editing", action: close).buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
                Button(saveTitle, action: save)
                    .buttonStyle(GoldButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 640, height: 520)
        .background(Palette.panel)
        // GraphitreeShots opens the skills' text with this.
        .onAppear { if UserDefaults.standard.bool(forKey: "reviewOpen") { open = Set(skills.map(\.id)) } }
        .confirmationDialog(Self.discardTitle(changes.count + skills.count), isPresented: $isDiscarding) {
            Button("Discard", role: .destructive, action: discard)
        } message: {
            Text(Self.discardMessage)
        }
    }

    private var saveTitle: String { reached == 0 ? "Save" : reached == 1 ? "Save and Update 1 Repo" : "Save and Update \(reached) Repos" }

    private func skillRow(_ change: SkillDiff.Change) -> some View {
        let isOpen = open.contains(change.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(change.line, systemImage: "circle.fill").labelStyle(BulletLabelStyle()).font(.callout)
                if change.before != nil {
                    Button(isOpen ? "Hide Text" : "Read It") { if isOpen { open.remove(change.id) } else { open.insert(change.id) } }
                        .buttonStyle(.link).font(.callout)
                        .accessibilityLabel("\(isOpen ? "Hide" : "Read") the text: \(change.line)")
                }
            }
            if isOpen, let before = change.before, let after = change.after { SkillDiffView(before: before, after: after).padding(.leading, 13) }
        }
    }

    @ViewBuilder
    private var reposSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(reached == 0 ? "Repos" : reached == 1 ? "Goes to 1 repo" : "Goes to \(reached) repos").font(.subheadline.weight(.semibold))
            if effects.isEmpty {
                Text("Not served to any repo yet. AI tools that ask Graphitree for your workflow get this one once it's saved.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(effects) { effect in
                        if effect.id != effects.first?.id { Rectangle().fill(Palette.hairline).frame(height: 1) }
                        row(effect)
                    }
                }
                .cardSurface()
            }
        }
    }

    private func row(_ effect: WorkflowServing.Effect) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(effect.project).font(.body.weight(.medium)).foregroundStyle(effect.isGone ? .secondary : .primary)
            if effect.isGone {
                Text("Not there any more, so nothing is written for it.").font(.callout).foregroundStyle(Palette.coral)
            } else if effect.lines.isEmpty {
                Text(changes.isEmpty ? "None of its skills change." : "Its skills stay as they are. New sessions read the changed workflow.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(effect.lines, id: \.self) { line in
                    Text(line).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func discardTitle(_ count: Int) -> String { count == 1 ? "Discard this change?" : "Discard these \(count) changes?" }
    static let discardMessage = "What's saved comes back on screen, the skills too. This can't be undone."
}

/// A skill's old and new text as one, with what was taken away and what was added marked.
struct SkillDiffView: View {
    let before: String
    let after: String

    @State private var parts: [SkillDiff.Part] = []
    @State private var unfolded: Set<Int> = []

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(parts) { part in
                    if part.isHidden, !unfolded.contains(part.id) {
                        Button("Show \(part.lines.count) lines that stay the same") { unfolded.insert(part.id) }
                            .buttonStyle(.link).font(.caption).padding(.vertical, 5).padding(.leading, 22)
                    } else {
                        ForEach(Array(part.lines.enumerated()), id: \.offset) { _, line in row(line) }
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .frame(maxHeight: 260)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
        .task(id: [before, after]) { parts = SkillDiff.parts(from: before, to: after) }
    }

    private func row(_ line: SkillDiff.Line) -> some View {
        let color: Color = line.kind == .added ? Palette.jade : line.kind == .removed ? Palette.coral : .secondary
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(line.kind == .added ? "+" : line.kind == .removed ? "−" : " ").frame(width: 10)
                .accessibilityLabel(line.kind == .added ? "Added" : line.kind == .removed ? "Taken away" : "")
            Text(line.text.isEmpty ? " " : line.text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .font(.caption.monospaced())
        .foregroundStyle(line.kind == .same ? .secondary : .primary)
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(line.kind == .same ? .clear : color.opacity(0.16))
    }
}

/// A skill, to read: what it's for, where the workflow uses it, and its text.
struct WorkflowSkillCard: View {
    let name: String
    /// Nil when there's none with that name.
    let skill: PlaybookSkill?
    let workflow: Workflow
    /// Says where a skill is changed. Left out where that's the screen it's shown on.
    var saysWhere = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.headline.monospaced())
            if let skill {
                Text(skill.description.isEmpty ? "No description" : skill.description).font(.callout).fixedSize(horizontal: false, vertical: true)
                if let used = WorkflowSkillImport.uses(of: name, in: workflow) {
                    Text("Used " + used).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ScrollView {
                    Text(WorkflowSkillImportSheet.text(of: skill))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 260)
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                if saysWhere { Text("To change it, open the Skills tab.").font(.caption).foregroundStyle(.secondary) }
            } else {
                Text("You have no skill with this name, so it isn't served.").font(.callout).foregroundStyle(Palette.coral)
            }
        }
        .padding(16)
        .frame(width: 460, alignment: .leading)
    }
}
