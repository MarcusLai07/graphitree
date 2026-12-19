import SwiftUI

/// Build: every project with how its index is, and what's left out of it.
struct BuildView: View {
    /// What it shows, as plain values, so a picture can show any state.
    struct Status {
        var projects: [ProjectStatus]
        /// The project being refreshed, and how many of them are done.
        var refreshing: String?
        var count: (done: Int, of: Int)
        /// Why none could be refreshed.
        var problem: String?
        /// What the map still waits for.
        var needsCodegraph: Bool, needsMove: Bool
        var needsSetup: Bool { needsCodegraph || needsMove }
        var leftOut: [LeftOut.Line]
    }

    struct Actions {
        /// Nil is every project.
        var refresh: (_ project: String?, _ rebuild: Bool) -> Void
        var stop, setUp: () -> Void
        /// Gives back what went wrong, or nil.
        var putBack: ([LeftOut.Line]) async -> String?
    }

    let status: Status
    let snapshot: WorkspaceSnapshot
    let actions: Actions

    @State private var isStopping = false
    @State private var puttingBack: LeftOut.Line?
    @State private var putBackProblem: String?

    /// Nothing can be refreshed before setup is done, and a round that's under way comes first.
    private var canRefresh: Bool { !status.needsSetup && status.refreshing == nil }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Build", subtitle: "Each project's index, and what's left out of it")
            hairline
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if status.needsSetup { setupCard } else { roundCard }
                    if !status.projects.isEmpty {
                        // "5 minutes ago" stays true while the panel is open.
                        TimelineView(.everyMinute) { context in projectLists(now: context.date) }
                    }
                    leftOutList
                    section("Cleanup rules", count: snapshot.rules.count) { CleanupRulesList(snapshot: snapshot).modifier(RowCard()) }
                }
                .padding(18)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: status.refreshing == nil) { isStopping = false }
    }

    private var hairline: some View { Rectangle().fill(Palette.hairline).frame(height: 1) }

    private func section<Content: View>(_ title: String, count: Int, note: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                if count > 0 { Text(count.formatted()).font(.callout).foregroundStyle(.secondary) }
            }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            content()
        }
    }

    // MARK: - Every project at once

    private var setupCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "hourglass").font(.title3).foregroundStyle(Palette.gold).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Your projects wait for setup").font(.body.weight(.semibold))
                Text(BuildWords.setup(needsCodegraph: status.needsCodegraph, needsMove: status.needsMove))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Set Up", action: actions.setUp).buttonStyle(GoldButtonStyle())
        }
        .modifier(RowCard())
    }

    private var roundCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let project = status.refreshing {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(isStopping ? "Stopping after \(project)" : "Indexing \(project)").font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                        if let progress = BuildWords.progress(done: status.count.done, of: status.count.of) {
                            Text(progress).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    Button("Stop") {
                        isStopping = true
                        actions.stop()
                    }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(isStopping)
                    .help("Finishes this project, and leaves the rest as they are")
                }
                if status.count.of > 1 {
                    ProgressView(value: Double(status.count.done), total: Double(status.count.of)).tint(Palette.gold)
                } else {
                    ProgressView().progressViewStyle(.linear).tint(Palette.gold)
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Your projects").font(.title3.weight(.semibold))
                        Text(BuildWords.summary(status.projects))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("Rebuild All") { actions.refresh(nil, true) }
                        .buttonStyle(SoftButtonStyle())
                        .help("Indexes every project from nothing")
                    Button("Refresh All", systemImage: "arrow.clockwise") { actions.refresh(nil, false) }
                        .buttonStyle(GoldButtonStyle())
                }
                .disabled(!canRefresh)
            }
            if let problem = status.problem {
                Label("Nothing could be refreshed. \(problem)", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(Palette.coral)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            hairline
            Text("Refresh reads what changed since the last time. Rebuild starts from nothing, for when an index looks wrong. Graphitree refreshes every project when it opens, and an AI tool's question refreshes the one it's about.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .modifier(RowCard())
    }

    // MARK: - One by one

    private func projectLists(now: Date) -> some View {
        let groups = BuildWords.groups(status.projects)
        return VStack(alignment: .leading, spacing: 18) {
            if !groups.problems.isEmpty {
                section("Couldn't be refreshed", count: groups.problems.count, note: "Refresh tries again. If that keeps failing, Rebuild starts the project from nothing.") {
                    rows(groups.problems, limit: 20, now: now)
                }
            }
            if !groups.indexed.isEmpty {
                section("Indexed", count: groups.indexed.count) { rows(groups.indexed, limit: 10, now: now) }
            }
            if !groups.noCode.isEmpty {
                section("No code", count: groups.noCode.count, note: "Nothing is wrong with these. They're indexed as soon as they have code.") {
                    rows(groups.noCode, limit: 3, now: now)
                }
            }
        }
    }

    private func rows(_ projects: [ProjectStatus], limit: Int, now: Date) -> some View {
        FoldedRows(items: projects, id: \.project, limit: limit) { row($0, now: now) }
            .modifier(RowCard(padding: 0))
    }

    private func row(_ project: ProjectStatus, now: Date) -> some View {
        let isProblem = project.state == .failed, isBeingIndexed = project.project == status.refreshing
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(project.project).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(isBeingIndexed ? "Being indexed now" : BuildWords.state(project, now: now))
                    .font(.caption)
                    .foregroundStyle(isBeingIndexed ? Palette.gold : isProblem ? Palette.coral : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if isProblem, !isBeingIndexed, let problem = project.problem {
                    Text(BuildWords.reason(problem)).font(.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled).help(problem)
                }
            }
            Spacer(minLength: 8)
            if isBeingIndexed {
                ProgressView().controlSize(.small).frame(width: 30, height: 30)
            } else {
                Group {
                    Button("Refresh \(project.project)", systemImage: "arrow.clockwise") { actions.refresh(project.project, false) }
                        .help("Refresh: read what changed")
                    Button("Rebuild \(project.project)", systemImage: "hammer") { actions.refresh(project.project, true) }
                        .help("Rebuild: start from nothing")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(ChromeButtonStyle())
                .disabled(!canRefresh)
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
    }

    // MARK: - Left out

    private var leftOutList: some View {
        section("Left out of the index", count: status.leftOut.count, note: (status.leftOut.isEmpty ? "" : "None of this is on the map or in searches, and codegraph only reads it in a repo that has a codegraph.json of its own. ") + "What a repo's .gitignore names is always skipped, and isn't listed here.") {
            if let putBackProblem {
                Label("That couldn't be put back. \(putBackProblem)", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(Palette.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if status.leftOut.isEmpty {
                Text("You haven't left anything out. You can do that in Graph health.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(RowCard())
            } else {
                FoldedRows(items: BuildWords.inOrder(status.leftOut), id: \.self, limit: 8) { leftOutRow($0) }
                    .modifier(RowCard(padding: 0))
            }
        }
    }

    private func leftOutRow(_ line: LeftOut.Line) -> some View {
        let words = BuildWords.leftOut(line)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(words.what).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(words.place).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if puttingBack == line { ProgressView().controlSize(.small) }
            Button("Put Back") { putBack(line) }
                .buttonStyle(SoftButtonStyle())
                .disabled(puttingBack != nil)
                .accessibilityLabel("Put back: \(words.what), \(words.place)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func putBack(_ line: LeftOut.Line) {
        puttingBack = line
        putBackProblem = nil
        Task {
            putBackProblem = await actions.putBack([line])
            puttingBack = nil
        }
    }
}

/// Rows with a line between them. Past the first few there's a button for the rest, so that a
/// hundred don't push everything below out of reach.
struct FoldedRows<Item, ID: Hashable, Row: View>: View {
    let items: [Item]
    let id: KeyPath<Item, ID>
    let limit: Int
    @ViewBuilder let row: (Item) -> Row

    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(showsAll ? items : Array(items.prefix(limit)), id: id) { item in
                row(item)
                if item[keyPath: id] != items.last?[keyPath: id] { line }
            }
            if items.count > limit {
                if showsAll { line }
                Button(showsAll ? "Show Fewer" : "Show All \(items.count.formatted())") { showsAll.toggle() }
                    .buttonStyle(.plain)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Palette.gold)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var line: some View { Rectangle().fill(Palette.hairline).frame(height: 1) }
}
