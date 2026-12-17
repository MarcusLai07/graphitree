import SwiftUI

// The screens for getting codegraph, moving and building, in states a made-up folder isn't in.

/// `firstrun`, with `-installState missing|downloading|checking|unpacking|failed`.
@MainActor
func installShot() -> some View {
    let state: AppModel.CodegraphState = switch UserDefaults.standard.string(forKey: "installState") {
    case "failed": .failed("Couldn't download codegraph. Check the internet connection and try again.")
    case let step?: CodegraphSetup.Step(rawValue: step).map { .installing($0) } ?? .missing
    case nil: .missing
    }
    return CodegraphSetupView(state: state, install: {}, notNow: {})
}

/// `move`, with `-moveState waiting|indexing|moving|failed|stopped|done|problems|applied`. `applied`
/// is only what's shown after the ticked changes were made, with one that wasn't.
@MainActor
func moveShot() -> some View {
    let home = NSHomeDirectory()
    let state = UserDefaults.standard.string(forKey: "moveState")
    let stage: MoveFolderView.Stage = switch state {
    case "indexing": .indexing(project: "work/stock", done: 2, of: 7)
    case "moving": .moving(.decisions)
    case "failed": .failed("There's already a folder called graphitree-data in ~/Code, and it isn't Graphitree's. Rename it or move it away first.")
    case "stopped": .failed("Stopped. Nothing was moved, and your old folder is still in use.")
    case "done": .done(DataMove.Report(moved: ["AGENT_GUIDE.md", "PLAYBOOK.md", "curation.jsonl", "folders.json", "graphs.json", "playbook.json"], leftOut: 4, carried: 31, relinked: ["work/shop"]))
    case "problems": .done(DataMove.Report(
        moved: ["AGENT_GUIDE.md", "PLAYBOOK.md", "curation.jsonl", "playbook.json", "served", "workflow-serving.json"], leftOut: 4, carried: 28,
        lost: ["Hide \"oldThing\" in work/shop/src/gone.ts: that item isn't in the new index"] + (1...12).map { "Hide \"total\($0)\" in work/shop/src/cart/cart.ts: 2 items there have that name" },
        waiting: [WaitingDecision(entry: "r1", project: "work/prices", decision: "Hide \"oldPrice\" in work/prices/src/prices.ts")],
        notNeeded: ["Hide the config key \"scripts\": config files aren't in the new index", "Reject links between projects on \"Json\": the new index has none"],
        relinked: ["work/shop"], leftBehind: ["my-notes.txt"],
        problems: [
            "The line \"!work/shop/vendor/keep.ts\" in .graphifyignore has no match in the new list, so what it brings back stays left out.",
            "home/gone isn't at ~/Code/home/gone any more, so its links to the workflow's skills weren't changed.",
        ]
    ))
    default: .waiting
    }
    let before = """
        <!-- graphitree:knowledge-base:start -->
        ## Code knowledge base
        A knowledge graph of the code under `~/Code` is kept by Graphitree. Before exploring or changing code there, read `~/Code/graphify-out/AGENT_GUIDE.md` and follow its steps.
        <!-- graphitree:knowledge-base:end -->
        """
    let changes = [
        ToolChange(tool: "Claude Code", file: home + "/.claude/CLAUDE.md", kind: .pointer, before: before, after: AgentSetup.block(guidePath: home + "/Code/graphitree-data/AGENT_GUIDE.md", root: home + "/Code")),
        ToolChange(tool: "Claude Desktop", file: home + "/Library/Application Support/Claude/claude_desktop_config.json", kind: .chatApp, before: home + "/Code/graphify-out", after: home + "/Code/graphitree-data"),
        ToolChange(tool: "Codex", file: home + "/.codex/skills/graphify", kind: .graphifySkill),
        ToolChange(tool: "Claude Code", file: home + "/.claude/CLAUDE.md", kind: .yours, before: "# graphify\n- **graphify** (`~/.claude/skills/graphify/SKILL.md`)"),
    ]
    return Group {
        if state == "applied" {
            FirstRunPage(title: "Your AI tools' settings", detail: "What's shown once the ticked changes are made.") {
                ToolChangeOutcome(words: MoveWords.applied(2, problems: 0), problems: [])
                ToolChangeOutcome(words: MoveWords.applied(3, problems: 1), problems: ["~/.claude/CLAUDE.md has changed since it was shown here, so it was left alone."])
            }
        } else {
            MoveFolderView(stage: stage, oldFolder: URL(fileURLWithPath: home + "/Code/graphify-out"), changes: changes,
                           actions: MoveFolderView.Actions(start: {}, stop: {}, notNow: {}, finish: {}, apply: { _ in [] }))
        }
    }
}

/// `build`, with `-buildState refreshing|one|many|setup|move|problem|empty`: a round that's under way,
/// one project's refresh, a hundred projects, before setup, with only the move left, a round that couldn't start, and a
/// folder with nothing indexed yet.
@MainActor
func buildShot(_ model: AppModel, _ snapshot: WorkspaceSnapshot) -> some View {
    var status = BuildView.Status(projects: model.projects, refreshing: nil, count: (0, 0), problem: nil, needsCodegraph: false, needsMove: false, leftOut: model.leftOut())
    switch UserDefaults.standard.string(forKey: "buildState") {
    case "refreshing": (status.refreshing, status.count) = ("work/shop", (4, model.projects.count))
    case "one": (status.refreshing, status.count) = ("work/prices", (0, 1))
    case "many":
        let names = ["shop", "till", "stock", "prices", "orders"]
        status.projects = (1...100).map { number in
            let state: ProjectState = number % 33 == 0 ? .failed : number % 20 == 0 ? .noCode : .ready
            return ProjectStatus(project: "\(number % 4 == 0 ? "home" : "work")/\(names[number % 5])-\(number)", state: state, indexedAt: number == 66 ? nil : .now.addingTimeInterval(-Double(number) * 1800), problem: state == .failed ? number == 66 ? "it took too long" : "codegraph said “Failed to sync: disk is full”" : nil)
        }
        status.leftOut += (1...20).map { LeftOut.Line(project: "work/shop-\($0)", pattern: $0 % 2 == 0 ? "/src/generated/" : "**/*.min.js") }
    case "setup": (status.projects, status.needsCodegraph, status.needsMove) = ([], true, true)
    case "move": (status.projects, status.needsMove) = ([], true)
    case "problem": status.problem = "left-out.json can't be read, so nothing is indexed until it's put right."
    case "empty": (status.projects, status.leftOut) = ([], [])
    default: break
    }
    return BuildView(status: status, snapshot: snapshot, actions: BuildView.Actions(refresh: { _, _ in }, stop: {}, setUp: {}, putBack: { _ in nil }))
}
