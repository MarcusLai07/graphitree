import AppKit
import SwiftUI

/// Folders: what's indexed and where it lives. Browse every item and each repo's pointer for
/// cloud agents, arrange projects into areas and graphs with the person's own labels, back each
/// graph up, and tidy up what's on disk.
struct FoldersView: View {
    @Environment(AppModel.self) private var model

    init(start: FoldersTab? = nil) {
        // `-foldersTab backup` opens a tab at launch, for screenshots. Otherwise a link picks the
        // tab, and the rail opens Folders where it was last left.
        let defaults = UserDefaults.standard
        let launchTab = defaults.string(forKey: "foldersTab").flatMap(FoldersTab.init(rawValue:))
        let lastTab = defaults.string(forKey: Self.lastTabKey).flatMap(FoldersTab.init(rawValue:))
        _tab = State(initialValue: launchTab ?? start ?? lastTab ?? .browse)
        // `-browsePointers YES` opens Browse on the repos' pointers, for screenshots.
        _showsPointers = State(initialValue: defaults.bool(forKey: "browsePointers"))
    }

    private static let lastTabKey = "foldersLastTab"

    @State private var tab: FoldersTab
    @State private var browseQuery = ""
    @State private var showsBrowseDetails = true
    @State private var showsPointers: Bool

    private var root: String { model.graphRoot }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Folders", subtitle: subtitle) {
                if tab == .browse {
                    if !showsPointers { browseSearch }
                    Button { showsPointers.toggle() } label: {
                        Label("Pointers", systemImage: "doc.badge.gearshape").padding(.horizontal, 8)
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonStyle(ChromeButtonStyle(isOn: showsPointers))
                    .help("Pointers for cloud agents: put your playbook in each repo's AGENTS.md")
                    Button("Details", systemImage: "sidebar.right") { showsBrowseDetails.toggle() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(ChromeButtonStyle(isOn: showsBrowseDetails))
                        .keyboardShortcut("i")
                        .help("Show details (⌘I)")
                } else {
                    Button("Show in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: root)])
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(ChromeButtonStyle())
                    .help("Show \(AgentGuide.abbreviate(root)) in Finder")
                }
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            Picker("Section", selection: $tab) {
                ForEach(FoldersTab.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            switch tab {
            case .browse:
                BrowseView(query: $browseQuery, showsInspector: $showsBrowseDetails, showsPointers: $showsPointers)
                    .id(model.outDirectory)
            case .arrange:
                ArrangeView(openBackup: { tab = .backup }, openTidy: { tab = .tidy })
            case .backup:
                BackupView(openArrange: { tab = .arrange })
            case .tidy:
                TidyView()
            }
        }
        .onChange(of: tab) { UserDefaults.standard.set(tab.rawValue, forKey: Self.lastTabKey) }
    }

    private var subtitle: String {
        switch tab {
        case .browse:
            return showsPointers ? "Pointers that put your playbook in each repo, for cloud agents" : "Everything in the index, project by project"
        case .arrange:
            return "What each folder under \(AgentGuide.abbreviate(root)) is for, and which graph it's in"
        case .backup:
            return "Where each graph is backed up"
        case .tidy:
            return "What to keep and what can go under \(AgentGuide.abbreviate(root))"
        }
    }

    private var browseSearch: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search names and paths", text: $browseQuery)
                .textFieldStyle(.plain)
        }
        .padding(.horizontal, 9)
        .frame(width: 260, height: 28)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }
}

enum FoldersTab: String, CaseIterable, Identifiable {
    case browse, arrange, backup, tidy

    var id: String { rawValue }
    var title: String {
        switch self {
        case .browse: return "Browse"
        case .arrange: return "Arrange"
        case .backup: return "Back Up"
        case .tidy: return "Tidy Up"
        }
    }
}
