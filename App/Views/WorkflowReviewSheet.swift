import SwiftUI

/// What waits to be saved: each change in words, and what saving does in every served repo. Nothing
/// is written until Save.
struct WorkflowReviewSheet: View {
    let changes: [String]
    let effects: [WorkflowServing.Effect]
    /// Another workflow was saved since these changes were started.
    let isBehind: Bool
    /// Why the last try at saving didn't work.
    let problem: String?
    let save: () -> Void
    let discard: () -> Void
    let close: () -> Void

    @State private var isDiscarding = false

    private var reached: Int { effects.filter { !$0.isGone }.count }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Review Changes").font(.headline)
                Text("Your repos and AI tools keep the saved workflow until you save this one.").font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if isBehind {
                        Text("Another workflow was saved after you started these changes. Saving replaces it with this one, so the list also shows what that undoes.")
                            .font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("What changes").font(.subheadline.weight(.semibold))
                        ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
                            Label(change, systemImage: "circle.fill").labelStyle(BulletLabelStyle()).font(.callout)
                        }
                    }
                    reposSection
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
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
                Button(reached == 0 ? "Save" : reached == 1 ? "Save and Update 1 Repo" : "Save and Update \(reached) Repos", action: save)
                    .buttonStyle(GoldButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 640, height: 520)
        .background(Palette.panel)
        .confirmationDialog(Self.discardTitle(changes), isPresented: $isDiscarding) {
            Button("Discard", role: .destructive, action: discard)
        } message: {
            Text(Self.discardMessage)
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
                Text("Its skills stay as they are. New sessions read the changed workflow.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(effect.lines, id: \.self) { line in
                    Text(line).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func discardTitle(_ changes: [String]) -> String { changes.count == 1 ? "Discard this change?" : "Discard these \(changes.count) changes?" }
    static let discardMessage = "The saved workflow comes back on screen. This can't be undone."
}

/// A skill, to read: what it's for, where the workflow uses it, and its text.
struct WorkflowSkillCard: View {
    let name: String
    /// Nil when the Playbook has none with that name.
    let skill: PlaybookSkill?
    let workflow: Workflow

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
                Text("To change it, open Playbook › Skills.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("The Playbook has no skill with this name, so it isn't served.").font(.callout).foregroundStyle(Palette.coral)
            }
        }
        .padding(16)
        .frame(width: 460, alignment: .leading)
    }
}
