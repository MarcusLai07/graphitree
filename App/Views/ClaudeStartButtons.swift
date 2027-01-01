import SwiftUI

/// The bottom of a sheet that hands a prompt to a session of the person's AI tool: copied, in Terminal,
/// or in the Claude app. Graphitree starts nothing by itself.
struct ClaudeStartButtons: View {
    @Environment(AppModel.self) private var model
    let prompt: String
    /// Where the session starts, by its full path.
    let folder: String
    /// What the sheet calls that folder, such as `this repo`.
    let place: String
    let sessionName: String
    /// The file Terminal opens.
    let script: String
    /// The button for when it needs no session.
    let mark: (title: String, help: String, action: () -> Void)
    var canMark = true
    let cancel: () -> Void
    let started: () -> Void
    let failed: (String) -> Void

    @State private var isCopied = false

    private var claudeCommand: String? { ToolLocator.command(["claude"], home: model.agentHome) }

    /// The Claude app is on this Mac, so it opens the link.
    private var hasClaudeApp: Bool {
        URL(string: "claude://code/new").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) } != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if hasClaudeApp {
                Text("Open in Claude starts a Code session in \(place) with the prompt filled in. Claude asks you to confirm the folder, and you press send.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(mark.title, action: mark.action).buttonStyle(SoftButtonStyle()).help(mark.help).disabled(!canMark)
                Spacer()
                Button("Cancel", action: cancel).buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
                if hasClaudeApp || claudeCommand != nil {
                    Button(isCopied ? "Copied" : "Copy Prompt", action: copy).buttonStyle(SoftButtonStyle()).help("For any other AI tool, in a session in \(place)")
                } else {
                    Button(isCopied ? "Copied" : "Copy Prompt", action: copy).buttonStyle(GoldButtonStyle())
                }
                if claudeCommand != nil {
                    if hasClaudeApp {
                        Button("Start in Terminal", action: startInTerminal).buttonStyle(SoftButtonStyle()).help("Terminal opens Claude Code here with this prompt")
                    } else {
                        Button("Start in Terminal", action: startInTerminal).buttonStyle(GoldButtonStyle()).help("Terminal opens Claude Code here with this prompt")
                    }
                }
                if hasClaudeApp {
                    Button("Open in Claude", action: openInClaude).buttonStyle(GoldButtonStyle()).keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private func openInClaude() {
        guard let link = WorkflowSetup.claudeLink(prompt: prompt, folder: folder), NSWorkspace.shared.open(link) else {
            failed("Couldn't open the Claude app. Copy the prompt and paste it into a new session in \(place).")
            return
        }
        started()
    }

    private func startInTerminal() {
        guard let claudeCommand else { return }
        if model.startClaudeCode(claudeCommand, in: folder, prompt: prompt, sessionName: sessionName, script: script) { started() }
    }

    private func copy() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        isCopied = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            isCopied = false
        }
    }
}

/// A prompt the person can read before they hand it over.
struct PromptText: View {
    let prompt: String
    @Binding var isShown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(isShown ? "Hide Prompt" : "Show Prompt") { isShown.toggle() }.buttonStyle(.link)
            if isShown {
                Text(prompt)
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
}

/// What a session does with the person, one step a line.
struct NumberedSteps: View {
    let steps: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).").foregroundStyle(.secondary).monospacedDigit()
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)
    }
}
