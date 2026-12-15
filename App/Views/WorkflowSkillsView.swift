import AppKit
import SwiftUI

/// Two ready prompts for working on skills with an AI coding tool, the person's workflow written
/// into each. They run in the person's own tool, in the folder where the skills go: copied, or
/// started in Terminal with Claude Code.
struct WorkflowSkillsView: View {
    @Environment(AppModel.self) private var model
    let workflow: Workflow
    let playbookSkills: [PlaybookSkill]
    let canAdd: Bool
    /// Adds skills to the Playbook, each on its station, and returns what to tell the person.
    let add: ([WorkflowSkillImport.Found], [String: String], Set<String>, Workflow?) -> String

    /// What a folder is being picked for.
    private enum FolderUse: Equatable {
        case start(WorkflowPrompts.Kind)
        case addSkills
    }

    @State private var shown: Set<WorkflowPrompts.Kind> = []
    /// The person's own edits to a prompt. Without one, the prompt follows the workflow.
    @State private var edited: [WorkflowPrompts.Kind: String] = [:]
    @State private var copied: WorkflowPrompts.Kind?
    /// Kept apart from whether the picker shows: SwiftUI says it closed before it gives the folder.
    @State private var folderUse = FolderUse.addSkills
    @State private var isChoosingFolder = false
    @State private var importing: PickedFolder?
    @State private var addedNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Skills").font(.headline)
                Text("Talk to your AI coding tool about skills for this workflow. Graphitree's own chat can't install files, so these run in your tool, in the repo or folder where the skills should go. Each prompt has your workflow written in, and asks before it changes anything.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(WorkflowPrompts.Kind.allCases) { kind in
                card(kind)
            }
            addCard
        }
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            switch folderUse {
            case .start(let kind): start(kind, in: folder)
            case .addSkills: importing = PickedFolder(url: folder)
            }
        }
        .sheet(item: $importing) { picked in
            WorkflowSkillImportSheet(folder: picked.url, workflow: workflow, playbookSkills: playbookSkills, add: add) { message in
                importing = nil
                if let message { addedNote = message }
            }
        }
    }

    /// Where finished skills come back: into the Playbook, each on the station that uses it.
    private var addCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Bring finished skills in").font(.body.weight(.semibold))
                    Text("When your tool has saved the skills you picked or made, add them to your Playbook and pick the station each one is for. Every repo that follows this workflow gets them, and a change to one reaches them all.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Add Skills from a Folder…") { chooseFolder(for: .addSkills) }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(!canAdd)
                    .help("Pick a skill's folder, a folder of skills, or a repo, and check each one before it's added")
            }
            if let addedNote {
                Text(addedNote).font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
            }
        }
        .modifier(RowCard(padding: 14))
    }

    private func card(_ kind: WorkflowPrompts.Kind) -> some View {
        let isShown = shown.contains(kind)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(kind.title).font(.body.weight(.semibold))
                    Text(kind.summary).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    Button(isShown ? "Hide Prompt" : "Show Prompt") {
                        if isShown { shown.remove(kind) } else { shown.insert(kind) }
                    }
                    Button(copied == kind ? "Copied" : "Copy") { copy(kind) }
                    if claudeCommand != nil {
                        Button("Start in Terminal…") { chooseFolder(for: .start(kind)) }
                            .help("Pick the repo or folder, and Terminal opens Claude Code there with this prompt")
                    }
                }
                .buttonStyle(SoftButtonStyle())
            }
            if isShown {
                TextEditor(text: text(kind))
                    .font(.system(.callout, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(minHeight: 220, maxHeight: 380)
                    .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                if edited[kind] != nil {
                    HStack(spacing: 8) {
                        Text("Edited here. Changes to the workflow no longer reach this prompt.").font(.caption).foregroundStyle(.secondary)
                        Button("Use the Workflow Again") { edited[kind] = nil }.buttonStyle(.link).font(.caption)
                    }
                }
            }
        }
        .modifier(RowCard(padding: 14))
    }

    private func chooseFolder(for use: FolderUse) {
        folderUse = use
        isChoosingFolder = true
    }

    private func text(_ kind: WorkflowPrompts.Kind) -> Binding<String> {
        Binding {
            edited[kind] ?? WorkflowPrompts.prompt(kind, for: workflow)
        } set: { value in
            edited[kind] = value == WorkflowPrompts.prompt(kind, for: workflow) ? nil : value
        }
    }

    private var claudeCommand: String? {
        ToolLocator.command(["claude"], home: model.agentHome)
    }

    private func copy(_ kind: WorkflowPrompts.Kind) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text(kind).wrappedValue, forType: .string)
        copied = kind
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copied == kind { copied = nil }
        }
    }

    /// Opens Terminal in `folder` running Claude Code with the prompt. The prompt goes through a
    /// file, so its quotes and line breaks reach Claude Code as written.
    private func start(_ kind: WorkflowPrompts.Kind, in folder: URL) {
        guard let claude = claudeCommand else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-workflow-prompt-\(UUID().uuidString).txt")
        do {
            try text(kind).wrappedValue.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            model.errorMessage = "Couldn't write the prompt for Terminal: \(error.localizedDescription)"
            return
        }
        let command = WorkflowPrompts.terminalCommand(claude: claude, folder: folder.path, promptFile: file.path)
        model.runInTerminal(command, name: "graphitree-workflow-\(kind.rawValue)", closing: nil)
    }
}
