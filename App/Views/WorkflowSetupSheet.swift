import SwiftUI

/// Setting a served repo up, once, in a session of the person's AI tool: what the repo has already,
/// what the session does with them, and the ways to start it. Graphitree writes nothing here.
struct WorkflowSetupSheet: View {
    @Environment(AppModel.self) private var model
    let item: Item
    let workflow: Workflow
    /// Called when the sheet closes, with what to tell the person, or nil after Cancel.
    let done: (String?) -> Void

    struct Item: Identifiable {
        /// The repo's full path.
        let path: String
        let name: String
        let isShared: Bool
        var id: String { path }
    }

    @State private var facts: WorkflowSetup.Facts?
    @State private var prompt = ""
    @State private var showsPrompt = UserDefaults.standard.bool(forKey: "setupPrompt")
    @State private var isCopied = false
    @State private var failure: String?

    private var hasOwn: Bool { facts?.hasOwn == true }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Set Up \(item.name)").font(.headline)
                Text(intro).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let failure { Text(failure).foregroundStyle(Palette.coral).fixedSize(horizontal: false, vertical: true) }
                    if let facts {
                        hasSection(facts)
                        doesSection
                        promptSection
                    } else {
                        Text("Looking at the repo…").foregroundStyle(.secondary)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            footer.padding(14)
        }
        .frame(width: 660, height: 600)
        .background(Palette.panel)
        .task { await load() }
    }

    private var intro: String {
        guard facts != nil else { return "A session in this repo works out with you what your workflow means here." }
        return hasOwn
            ? "It has instructions of its own, so a session fits your workflow to them, together with you."
            : "It has no instructions of its own yet, so a session works out what's specific to it and confirms the general part, together with you."
    }

    // MARK: - What it says

    private func hasSection(_ facts: WorkflowSetup.Facts) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(hasOwn ? "What it has already" : "What's there").font(.subheadline.weight(.semibold))
            VStack(alignment: .leading, spacing: 6) {
                ForEach(facts.found, id: \.path) { line($0.path, $0.detail) }
                if !facts.skills.isEmpty {
                    line(facts.skills.count == 1 ? "1 skill of its own" : "\(facts.skills.count) skills of its own",
                         facts.skills.prefix(3).joined(separator: ", ") + (facts.skills.count > 3 ? ", …" : ""))
                }
                if !hasOwn {
                    line(facts.files == 0 ? "No files yet" : (facts.hasReadme ? "A README, " : "") + (facts.files == 1 ? "1 file" : "\(facts.files) files") + " in git", "no instructions, rules or skills")
                }
                if facts.isSplit {
                    Text("AGENTS.md and CLAUDE.md are separate texts, and Claude Code reads only CLAUDE.md. The session settles which one is the source.")
                        .font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
                }
            }
            .modifier(RowCard(padding: 12))
        }
    }

    private func line(_ name: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name)
            Spacer(minLength: 12)
            Text(detail).foregroundStyle(.secondary).lineLimit(1)
        }
        .font(.callout)
    }

    private var steps: [String] {
        var steps = hasOwn
            ? ["Reads all of these in full, and what they point to.",
               "Shows you where they and your workflow agree, where they clash, and what neither covers. This repo's rules win unless you say otherwise.",
               "Goes through the clashes and gaps with you one at a time, with a suggestion for each."]
            : ["Reads the code, README and scripts, and tells you what it worked out.",
               "Asks what it can't see, one question at a time: who uses this, what it mustn't touch, how it's released.",
               "Shows your general workflow in a few lines, and asks what's different here."]
        steps.append(item.isShared
            ? "Shows you the change before it writes anything. Others read these files, so it commits nothing unless you ask."
            : "Shows you the change before it writes anything, and asks before it commits.")
        return steps
    }

    private var doesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What the session does with you").font(.subheadline.weight(.semibold))
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(index + 1).").foregroundStyle(.secondary).monospacedDigit()
                        Text(step).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.callout)
            Text("The result goes in the repo's agent file under “\(WorkflowSetup.heading)”, where every later session reads it.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var promptSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(showsPrompt ? "Hide Prompt" : "Show Prompt") { showsPrompt.toggle() }.buttonStyle(.link)
            if showsPrompt {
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

    // MARK: - The bottom

    private var claudeCommand: String? { ToolLocator.command(["claude"], home: model.agentHome) }

    /// The Claude app is on this Mac, so it opens the link.
    private var hasClaudeApp: Bool {
        URL(string: "claude://code/new").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) } != nil
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if hasClaudeApp {
                Text("Open in Claude starts a Code session in this repo with the prompt filled in. Claude asks you to confirm the folder, and you press send.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button("Mark as Set Up", action: mark)
                    .buttonStyle(SoftButtonStyle())
                    .help("It needs no session, or it's set up already")
                Spacer()
                Button("Cancel") { done(nil) }.buttonStyle(SoftButtonStyle()).keyboardShortcut(.cancelAction)
                if hasClaudeApp || claudeCommand != nil {
                    Button(isCopied ? "Copied" : "Copy Prompt", action: copy).buttonStyle(SoftButtonStyle()).help("For any other AI tool, in a session in this repo")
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
            .disabled(facts == nil)
        }
    }

    // MARK: - Doing it

    private func load() async {
        let path = item.path
        let out = model.outDirectory
        let record = WorkflowServing.load(from: out).repos[path] ?? WorkflowServing.Repo(servedAt: .now)
        let isShared = item.isShared
        let workflow = workflow
        let (found, text): (WorkflowSetup.Facts, String) = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let facts = WorkflowSetup.facts(of: path, store: WorkflowServing.storeURL(out), copies: WorkflowSetup.starterCopies(of: record.project, outDirectory: out))
                var brief = WorkflowSetup.brief(for: path, record: record, workflow: workflow, isShared: isShared, facts: facts, outDirectory: out)
                brief.sessionName = WorkflowSetup.sessionName(for: path)
                continuation.resume(returning: (facts, WorkflowSetup.prompt(brief)))
            }
        }
        facts = found
        prompt = text
    }

    private var started: String {
        "The session opens in \(item.name). Its row says Ready once “\(WorkflowSetup.heading)” is " + (item.isShared ? "in its agent file." : "on its main branch.")
    }

    private func openInClaude() {
        guard let link = WorkflowSetup.claudeLink(prompt: prompt, folder: item.path), NSWorkspace.shared.open(link) else {
            failure = "Couldn't open the Claude app. Copy the prompt and paste it into a new session in this repo."
            return
        }
        done(started)
    }

    private func startInTerminal() {
        guard let claudeCommand else { return }
        if model.startClaudeCode(claudeCommand, in: item.path, prompt: prompt, sessionName: WorkflowSetup.sessionName(for: item.path), script: "graphitree-workflow-setup") { done(started) }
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

    private func mark() {
        do {
            try WorkflowSetup.markSetUp([item.path], outDirectory: model.outDirectory)
            done("\(item.name) is marked as set up.")
        } catch {
            failure = "Couldn't save that: \(error.localizedDescription)"
        }
    }
}

extension AppModel {
    /// Opens Terminal in `folder` running Claude Code with the prompt, in a session called
    /// `sessionName`. The prompt goes through a file, so its quotes and line breaks reach Claude
    /// Code as written. `script` names the file Terminal opens.
    func startClaudeCode(_ claude: String, in folder: String, prompt: String, sessionName: String, script: String) -> Bool {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-workflow-prompt-\(UUID().uuidString).txt")
        do {
            try prompt.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            errorMessage = "Couldn't write the prompt for Terminal: \(error.localizedDescription)"
            return false
        }
        runInTerminal(WorkflowPrompts.terminalCommand(claude: claude, folder: folder, promptFile: file.path, sessionName: sessionName), name: script, closing: nil)
        return true
    }
}
