import SwiftUI

/// What the window shows before the map can: getting codegraph, then moving Graphitree's files out
/// of the old folder when they're still there.
struct FirstRunView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.codegraph == .ready || model.moveReport != nil {
            MoveFolderView(stage: model.moveStage, oldFolder: model.oldFolder, isOldFolderThere: FileManager.default.fileExists(atPath: model.oldFolder.path), changes: model.toolChanges, actions: MoveFolderView.Actions(
                start: { Task { await model.move() } },
                stop: { model.stopRefreshing() },
                notNow: { model.notNow() },
                finish: { model.finishMove() },
                apply: { await model.apply($0) }
            ))
        } else {
            CodegraphSetupView(state: model.codegraph, install: { model.installCodegraph() }, notNow: { model.notNow() })
        }
    }
}

// MARK: - What both screens are made of

/// A screen that has the whole window: a large title, what it's about, then its parts.
struct FirstRunPage<Content: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 9) {
                    BrandMark()
                    Text("Graphitree").font(.headline)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.system(size: 32, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text(detail)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                content
            }
            .padding(.horizontal, 44)
            .padding(.top, 56)
            .padding(.bottom, 40)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollContentBackground(.hidden)
    }
}

/// The large card that says how something is going, or what went wrong.
struct FirstRunCard<Trailing: View>: View {
    let symbol: String
    let title: String
    let detail: String
    var isProblem = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 28))
                .foregroundStyle(isProblem ? Palette.coral : Palette.gold)
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title3.weight(.semibold))
                Text(detail).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            trailing
        }
        .modifier(BigCard(tint: isProblem ? Palette.coral : Palette.gold))
    }
}

/// "Not now", and what still works without this.
struct NotNowRow: View {
    let notNow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button("Not now", action: notNow)
                .buttonStyle(.plain)
                .foregroundStyle(Palette.gold)
                .underline()
            Text("Your Playbook, Workflow and Usage work without it. The map and questions wait.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, 4)
    }
}

/// The large cards on these screens.
struct BigCard: ViewModifier {
    let tint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content
            .padding(16)
            .background((tint ?? .white).opacity(tint == nil ? 0.035 : 0.07), in: shape)
            .overlay(shape.strokeBorder((tint ?? .white).opacity(tint == nil ? 0.08 : 0.35)))
    }
}
