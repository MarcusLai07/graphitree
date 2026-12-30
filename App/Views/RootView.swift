import AppKit
import SwiftUI

/// A screen that floats over the graph.
enum ShellPanel: Hashable {
    /// Browse and the folder tools. Without a tab, it opens where it was last left.
    case folders(FoldersTab?)
    case detector(Detector)
    case build
    case agents
    /// Claude's plan limits and Claude Code's activity on this Mac.
    case usage
    case playbook
    case insights
    /// How work moves from idea to production.
    case workflow
    /// What AI tools have learned about each project.
    case notes
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var panel: ShellPanel?
    @State private var isChoosingFolder = false

    var body: some View {
        @Bindable var model = model

        ZStack {
            CanvasBackdrop().ignoresSafeArea()
            // Without codegraph, or with files still to move, that comes first. The map opens behind it.
            if model.firstRunOpen {
                FirstRunView()
            } else {
                content
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.appBecameActive()
        }
        // The menu bar, widgets and notifications ask for the Usage page through the router.
        .onReceive(AppRouter.shared.$pending.compactMap { $0 }) { _ in
            route(AppRouter.shared.take())
        }
        .background(WindowReader { MainWindow.current = $0 })
        .preferredColorScheme(.dark)
        .tint(Palette.gold)
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.mapFolder(url) }
        }
        .alert("Something Went Wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .alert("Open Someone Else's Map?", isPresented: Binding(
            get: { model.folderToTrust != nil },
            set: { if !$0 { model.folderToTrust = nil } }
        ), presenting: model.folderToTrust) { folder in
            Button("Open") { model.trust(folder) }
            Button("Cancel", role: .cancel) {}
        } message: { folder in
            Text("Graphitree has no record of opening \(AgentGuide.abbreviate(folder.path)) on this Mac. If it came with someone's repo, they wrote what's in it. Once it's open, its Playbook and rules count as yours, and your AI tools are told to follow them. Open it only if it's yours or you trust who made it.")
        }
        .alert("Changed in the Old Folder", isPresented: Binding(
            get: { !model.changedInOldFolder.isEmpty && !model.firstRunOpen },
            set: { if !$0 { model.closeOldFolderNotice() } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(MoveWords.changedInOldFolder(model.changedInOldFolder, old: AgentGuide.abbreviate(model.oldFolder.path), new: AgentGuide.abbreviate(model.outDirectory.path)))
        }
    }

    private func route(_ request: AppRouter.Request?) {
        switch request {
        case .usage(let provider)?:
            if let provider { UserDefaults.standard.set(provider.rawValue, forKey: ClaudeUsageStore.Key.provider) }
            panel = .usage
        case .running?:
            UserDefaults.standard.set(UsageProvider.claude.rawValue, forKey: ClaudeUsageStore.Key.provider)
            AppRouter.shared.usageTab = .running
            panel = .usage
        case .usageSettings?:
            panel = .usage
            AppRouter.shared.showsUsageSettings = true
        case .window?, nil:
            break
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
                .controlSize(.large)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready(let snapshot):
            // Each graph gets a fresh stage, so a position in the old graph doesn't carry over.
            GraphView(snapshot: snapshot, panel: $panel, isChoosingFolder: $isChoosingFolder)
                .id(model.outDirectory)
        case .nothingMapped:
            ContentUnavailableView {
                Label("Map Your Code", systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text("Choose the folder your projects are in, or a single repo. Graphitree makes a folder called \(DataFolder.name) in it, for your Playbook and what you decide. Each project's index goes in the project, kept out of git.")
            } actions: {
                Button("Choose a Folder to Map…") { isChoosingFolder = true }
                    .buttonStyle(GoldButtonStyle())
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't Open the Map", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Choose a Folder to Map…") { isChoosingFolder = true }
                Button("Try Again") { model.load() }
            }
        }
    }
}

/// The screen shown in the floating panel.
struct PanelContent: View {
    @Environment(AppModel.self) private var model
    let panel: ShellPanel
    let snapshot: WorkspaceSnapshot
    let open: (ShellPanel) -> Void

    var body: some View {
        switch panel {
        case .detector(let detector):
            TriageView(detector: detector, findings: snapshot.findings[detector] ?? [])
                .id(detector)
        case .build:
            BuildView(
                status: BuildView.Status(
                    projects: model.projects, refreshing: model.refreshing, count: model.refreshCount, problem: model.refreshError,
                    needsCodegraph: model.codegraph != .ready, needsMove: model.folderToMove != nil, leftOut: model.leftOut()
                ),
                snapshot: snapshot,
                actions: BuildView.Actions(
                    refresh: { project, rebuild in
                        if let project { model.refresh(project, rebuild: rebuild) } else { model.refreshAll(rebuild: rebuild) }
                    },
                    stop: { model.stopRefreshing() },
                    setUp: { model.setUp() },
                    putBack: { await model.putBack($0) }
                )
            )
        case .folders(let start):
            // A link to another tab while Folders is open starts it afresh on that tab.
            FoldersView(start: start)
                .id(start)
        case .agents:
            AgentsView()
        case .usage:
            UsageView(openModels: { open(.agents) })
        case .playbook:
            PlaybookView(openModels: { open(.agents) }, openSkills: {
                UserDefaults.standard.set(WorkflowTab.skills.rawValue, forKey: WorkflowView.lastTabKey)
                open(.workflow)
            })
        case .insights:
            InsightsView(openPlaybook: { open(.playbook) })
        case .workflow:
            WorkflowView(openModels: { open(.agents) })
        case .notes:
            NotesPanel()
        }
    }
}
