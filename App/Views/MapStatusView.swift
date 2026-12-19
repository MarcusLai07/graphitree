import SwiftUI

/// What the map says while it has nothing to show: what it waits for, or how far indexing is.
struct MapStatusView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 12) {
            if model.codegraph != .ready {
                words("The map needs codegraph", "codegraph reads your code into an index on this Mac. Your Playbook, Workflow and Usage work without it.")
                Button("Get codegraph…") { model.setUp() }.buttonStyle(GoldButtonStyle())
            } else if model.folderToMove != nil {
                words("Graphitree's files move first", "They're still in graphify's folder. Once they've moved, your projects show here.")
                Button("Move Them…") { model.setUp() }.buttonStyle(GoldButtonStyle())
            } else if let project = model.refreshing {
                ProgressView(value: Double(model.refreshCount.done), total: Double(max(model.refreshCount.of, 1))).frame(width: 220)
                words("Indexing \(project)", "\(model.refreshCount.done + 1) of \(model.refreshCount.of). Projects show here as they're done.")
            } else if let problem = model.refreshError {
                words("Your projects can't be read", problem)
                Button("Try Again") { model.refreshAll() }.buttonStyle(SoftButtonStyle())
            } else {
                let empty = BuildWords.emptyMap(model.projects, hiddenItems: model.snapshot?.overview.hiddenNodes ?? 0, root: AgentGuide.abbreviate(model.graphRoot))
                words(empty.title, empty.detail)
                if empty.canRefresh { Button("Refresh All") { model.refreshAll() }.buttonStyle(SoftButtonStyle()) }
            }
        }
        .padding(24)
        .glassPanel(cornerRadius: 18)
    }

    private func words(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 5) {
            Text(title).font(.title3.weight(.semibold))
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
