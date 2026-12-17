import AppKit
import SwiftUI

/// The move out of graphify's folder: what it will do, how far it is, and what it did.
struct MoveFolderView: View {
    enum Stage {
        case waiting
        /// Every project is indexed first.
        case indexing(project: String?, done: Int, of: Int)
        case moving(DataMove.Step)
        /// Nothing was moved.
        case failed(String)
        case done(DataMove.Report)
    }

    struct Actions {
        var start, stop, notNow, finish: () -> Void
        /// Makes the ticked changes, and gives back what went wrong.
        var apply: ([ToolChange]) async -> [String]
    }

    let stage: Stage
    /// The folder Graphitree's files are in, or were.
    let oldFolder: URL
    /// It can have gone to the Trash while the last screen waited to be read.
    var isOldFolderThere = true
    let changes: [ToolChange]
    let actions: Actions

    @State private var isStopping = false
    @State private var isApplying = false

    private var old: String { AgentGuide.abbreviate(oldFolder.path) }
    private var new: String { AgentGuide.abbreviate(oldFolder.deletingLastPathComponent().appendingPathComponent(DataFolder.name).path) }
    private var isIndexing: Bool { if case .indexing = stage { true } else { false } }

    var body: some View {
        if case .done(let report) = stage {
            FirstRunPage(title: "Graphitree's files have moved", detail: "They're in \(new), and Graphitree uses them from there. Nothing in the old folder changed.") {
                MoveReportParts(report: report)
                ToolChangesView(changes: changes, apply: actions.apply, isApplying: $isApplying)
                RemovingGraphify(oldFolder: isOldFolderThere ? oldFolder : nil)
                HStack(spacing: 12) {
                    Button("Done", action: actions.finish).buttonStyle(GoldButtonStyle()).disabled(isApplying)
                    Text("The lists of what moved are kept in \(new)/\(DataMove.reportName).").font(.caption).foregroundStyle(.secondary)
                }
            }
        } else {
            FirstRunPage(title: "Move Graphitree's files", detail: "Graphitree used to keep its files in graphify's folder, \(old). They're yours, such as your Playbook, folder labels and cleanup decisions, so they get a folder of their own beside it: \(new).") {
                if case .failed(let problem) = stage {
                    FirstRunCard(symbol: "exclamationmark.triangle", title: "The move didn't finish", detail: MoveWords.failure(problem), isProblem: true) {
                        Button("Try Again", action: actions.start).buttonStyle(GoldButtonStyle()).keyboardShortcut(.defaultAction)
                    }
                } else {
                    steps
                }
                if case .waiting = stage {
                    Button("Move", action: actions.start).buttonStyle(GoldButtonStyle()).keyboardShortcut(.defaultAction)
                }
                switch stage {
                case .waiting, .failed: NotNowRow(notNow: actions.notNow)
                default: EmptyView()
                }
            }
            .onChange(of: isIndexing) { isStopping = false }
        }
    }

    // MARK: - On the way

    private var steps: some View {
        let lines: [MoveWords.StepLine] = switch stage {
        case .indexing: MoveWords.steps(isStarted: true, step: nil)
        case .moving(let step): MoveWords.steps(isStarted: true, step: step)
        default: MoveWords.steps(isStarted: false, step: nil)
        }
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(lines, id: \.title) { line in
                HStack(alignment: .top, spacing: 10) {
                    mark(line.state).frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(line.title).foregroundStyle(line.state == .now ? .primary : .secondary).fontWeight(line.state == .now ? .semibold : .regular)
                        if case .indexing(let project, let done, let total) = stage, line.state == .now { indexing(project, done, total) }
                    }
                }
                .accessibilityElement(children: .contain)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            Text("The old folder stays where it is until you remove it, and it's the one in use until the copy is whole. Claude Code's own memory notes aren't touched. Indexing can take a few minutes the first time.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(BigCard(tint: nil))
    }

    @ViewBuilder
    private func mark(_ state: MoveWords.StepLine.State) -> some View {
        switch state {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.jade).accessibilityLabel("Done")
        case .now: ProgressView().controlSize(.small).accessibilityLabel("Under way")
        case .later: Image(systemName: "circle").foregroundStyle(.tertiary).accessibilityLabel("To come")
        }
    }

    private func indexing(_ project: String?, _ done: Int, _ total: Int) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                ProgressView(value: Double(done), total: Double(max(total, 1))).tint(Palette.gold)
                HStack {
                    Text(project.map { isStopping ? "Stopping after \($0)" : $0 } ?? "Looking for your projects").lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if let progress = BuildWords.progress(done: done, of: total) { Text(progress).monospacedDigit() }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            Button("Stop") {
                isStopping = true
                actions.stop()
            }
            .buttonStyle(SoftButtonStyle())
            .disabled(isStopping)
            .help("Finishes this project, then stops. Nothing is moved.")
        }
    }
}

// MARK: - AI tools' settings

/// What in AI tools' settings still leads to the old folder, to tick and change. The move's last
/// screen shows it, and so does AI Models for as long as anything is left.
struct ToolChangesView: View {
    let changes: [ToolChange]
    /// Makes the ticked changes, and gives back what went wrong.
    let apply: ([ToolChange]) async -> [String]
    @Binding var isApplying: Bool

    /// What the person ticked or unticked. The rest are as they start.
    @State private var ticks: [String: Bool] = [:]
    @State private var appliedWords: String?
    @State private var problems: [String] = []

    private func isTicked(_ change: ToolChange) -> Bool? { MoveWords.startsTicked(change.kind).map { ticks[change.id] ?? $0 } }
    private var ticked: [ToolChange] { changes.filter { isTicked($0) == true } }

    var body: some View {
        if !changes.isEmpty || appliedWords != nil {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your AI tools' settings").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    if !changes.isEmpty {
                        Text("These still lead to the old folder. Only what you tick is changed, and a settings file is copied first, beside the original. Restart the tools that are open afterwards.")
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                let canTick = changes.filter { isTicked($0) != nil }
                ForEach(canTick) { change in
                    ToolChangeCard(change: change, isTicked: Binding(get: { isTicked(change) == true }, set: { ticks[change.id] = $0 }))
                        .disabled(isApplying)
                }
                if let appliedWords { ToolChangeOutcome(words: appliedWords, problems: problems) }
                if !canTick.isEmpty {
                    HStack(spacing: 10) {
                        Button("Make These Changes", action: make).buttonStyle(GoldButtonStyle()).disabled(ticked.isEmpty || isApplying)
                        if isApplying { ProgressView().controlSize(.small) }
                    }
                }
                ForEach(changes.filter { isTicked($0) == nil }) { ToolChangeCard(change: $0, isTicked: nil) }
            }
        }
    }

    private func make() {
        let asked = ticked
        isApplying = true
        Task {
            problems = await apply(asked)
            appliedWords = MoveWords.applied(asked.count, problems: problems.count)
            isApplying = false
        }
    }
}

// MARK: - What moved, and what didn't

private struct MoveReportParts: View {
    let report: DataMove.Report

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(MoveWords.parts(of: report), id: \.kind) { part in
                let words = words(for: part.kind)
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Label(MoveWords.title(of: part.kind), systemImage: words.symbol).font(.headline).foregroundStyle(words.colour).accessibilityAddTraits(.isHeader)
                        if let note = words.note { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                    FoldedRows(items: Array(part.lines.enumerated()), id: \.offset, limit: 10) { _, line in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(line.what).font(.callout)
                            if let detail = line.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                        }
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                    }
                    .background(Color.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .modifier(BigCard(tint: nil))
            }
        }
    }

    private func words(for kind: MoveWords.Part.Kind) -> (note: String?, symbol: String, colour: Color) {
        switch kind {
        case .moved: (nil, "checkmark.circle.fill", Palette.jade)
        case .waiting: ("These projects aren't indexed: they couldn't be just now, or they're left out. Once they are, Graphitree carries the decisions over by itself.", "hourglass", Palette.gold)
        case .lost: ("These decisions no longer do anything. Make them again if you still want them.", "exclamationmark.triangle", Palette.coral)
        case .notNeeded: ("These were about things the new index doesn't have.", "minus.circle", .secondary)
        case .leftBehind: ("Neither Graphitree nor graphify made these. Take out what you want to keep before you remove the folder.", "folder", Palette.gold)
        case .problems: (nil, "exclamationmark.triangle", Palette.coral)
        }
    }
}

// MARK: - One change

private struct ToolChangeCard: View {
    let change: ToolChange
    /// Nil for what the person changes themselves.
    let isTicked: Binding<Bool>?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let isTicked {
                Toggle(isOn: isTicked) { heading.padding(.leading, 4) }.toggleStyle(.checkbox)
            } else {
                heading
            }
            if change.before != nil || change.after != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if let before = change.before { text(change.kind == .yours ? "What's there" : "Now", before) }
                    if let after = change.after { text("After", after) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(BigCard(tint: nil))
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(change.tool).font(.body.weight(.semibold))
                Text(AgentGuide.abbreviate(change.file)).font(.callout.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Text(about).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var about: String {
        switch change.kind {
        case .pointer: "The lines Graphitree added, which tell it to read the guide."
        case .chatApp: "The folder it starts Graphitree's tools with."
        case .graphifySkill: "graphify's skill, which tells it to ask the old graph. It goes to the Trash."
        case .yours: "Yours to change. It mentions graphify, and Graphitree leaves it alone."
        }
    }

    private func text(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            // A chat app's setting is a folder. The rest is text from a file, shown as it is.
            Text(change.kind == .chatApp ? AgentGuide.abbreviate(text) : text)
                // Not selectable: selectable text of several lines loses the bottom of its last one.
                .font(.caption.monospaced())
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }
}

/// How making the ticked changes went.
struct ToolChangeOutcome: View {
    let words: String
    let problems: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(words, systemImage: problems.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle")
                .font(.callout.weight(.semibold))
                .foregroundStyle(problems.isEmpty ? Palette.jade : Palette.coral)
            ForEach(Array(problems.enumerated()), id: \.offset) { _, problem in
                Text(problem).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - What the person can remove

private struct RemovingGraphify: View {
    /// Nil once it has gone.
    let oldFolder: URL?
    @State private var commands: (graphify: String, uv: String)?
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("What you can remove yourself").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Graphitree no longer uses these, and never removes them.").font(.callout).foregroundStyle(.secondary)
            }
            if let oldFolder {
                item("The old folder", "Move \(AgentGuide.abbreviate(oldFolder.path)) to the Trash once you've been through the lists above. An older Graphitree still opens it, so keep it while you might go back.") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([oldFolder]) }.buttonStyle(SoftButtonStyle())
                }
            }
            if let commands {
                VStack(alignment: .leading, spacing: 7) {
                    item("graphify", "If you don't use it yourself, run this in Terminal:") { EmptyView() }
                    command(commands.graphify)
                }
                VStack(alignment: .leading, spacing: 7) {
                    item("uv", "It installed graphify, and other programs on this Mac may use it too. Remove it after graphify, and only if you're sure nothing else needs it:") { EmptyView() }
                    command(commands.uv)
                }
            } else {
                item("graphify", "If it's still on this Mac and you don't use it yourself, remove it the way it was installed.") { EmptyView() }
            }
        }
        .modifier(BigCard(tint: nil))
        .onAppear {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            commands = MoveWords.removing(uv: MoveWords.uvPath(home: home, isThere: FileManager.default.isExecutableFile), home: home)
        }
    }

    private func item<Trailing: View>(_ title: String, _ detail: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing()
        }
    }

    private func command(_ command: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(command).font(.callout.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            Button(copied == command ? "Copied" : "Copy", systemImage: copied == command ? "checkmark" : "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = command
            }
            .buttonStyle(SoftButtonStyle())
        }
        .padding(10)
        .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
