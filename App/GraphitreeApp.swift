import SwiftUI

@main
struct GraphitreeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel
    @State private var lab = LabRouter()
    /// Started by the login job: the window stays closed until it's asked for.
    private let launchBehavior: SceneLaunchBehavior

    init() {
        _model = State(initialValue: AppModel())
        launchBehavior = MenuBarSettings.startsInMenuBar ? .suppressed : .automatic
        // Up to 0.14.1, answers about usage could be kept in a file, with the sign-in that asked for them.
        URLCache.shared.removeAllCachedResponses()
        // Starts the daily update check.
        _ = Updates.shared
    }

    var body: some Scene {
        WindowGroup("Graphitree", id: "main") {
            RootView()
                .environment(model)
                .environment(lab)
                .frame(minWidth: 1240, minHeight: 720)
                .task {
                    model.load()
                    model.refreshCatalog()
                }
                // Widgets and notifications open graphitree:// links. An open window takes them;
                // with none open, SwiftUI opens one for them.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .onOpenURL { AppRouter.shared.handle($0) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1400, height: 860)
        .defaultLaunchBehavior(launchBehavior)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Graphitree") { AboutPanel.show() }
                CheckForUpdatesButton(updates: .shared)
                Button("Uninstall Graphitree…") { UninstallCommand.confirmAndUninstall(model: model) }
            }
            CommandMenu("Graph") {
                ForEach(model.catalog) { entry in
                    Button(entry.name) { model.choose(entry.outDirectory) }
                }
                Divider()
                Button("Reload") { model.load() }
                    .keyboardShortcut("r")
                    .disabled(model.isLoading)
            }
            CommandGroup(replacing: .undoRedo) {
                // Never disabled: a menu can't tell that typing has begun in a text field, and a disabled
                // item would keep ⌘Z from it.
                Button(model.panelUndo?.title ?? "Undo") { undo() }
                    .keyboardShortcut("z")
                Button("Redo") { KeyCode.sendToText("redo:") }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
        }

        // The Playbook lab: try a library live before verifying it. Playbook cards open it.
        Window("Playbook Lab", id: "lab") {
            LabWindow()
                .environment(lab)
        }
        .defaultSize(width: 1320, height: 880)
        // Links go to the main window, never here.
        .handlesExternalEvents(matching: [])

        // The menu bar item is AppKit's, not a scene: `MenuBarStatusItem`, started at launch.
    }

    private func undo() {
        switch UndoTarget.now(isEditingText: KeyCode.undoesTyping, hasPanel: model.panelUndo != nil, canUndoDecision: model.snapshot?.canUndo == true) {
        case .text: KeyCode.sendToText("undo:")
        case .panel: model.panelUndo?.run()
        case .decision: model.undoLast()
        case .nothing: NSSound.beep()
        }
    }
}
