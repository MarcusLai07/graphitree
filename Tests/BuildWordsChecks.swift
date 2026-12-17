import Foundation

// What Build and the move screen say, worked out from a project's state, a left-out line, or what
// the move did.

func buildWordsChecks() {
    projectWordsChecks()
    leftOutWordsChecks()
    moveStepChecks()
    moveReportChecks()
    afterMoveWordsChecks()
}

private func moveStepChecks() {
    func marks(_ steps: [MoveWords.StepLine]) -> String { steps.map { ["done": "x", "now": ">", "later": "."][$0.state.rawValue]! }.joined() }
    expectEqual(marks(MoveWords.steps(isStarted: false, step: nil)), "........", "before the move, all eight steps are still to come")
    expectEqual(marks(MoveWords.steps(isStarted: true, step: nil)), ">.......", "it starts with the indexing")
    expectEqual(marks(MoveWords.steps(isStarted: true, step: .copying)), "x>......", "which is done once files are copied")
    expectEqual(marks(MoveWords.steps(isStarted: true, step: .decisions)), "xxxx>...", "each step is marked when it's reached")
    expectEqual(marks(MoveWords.steps(isStarted: true, step: .notes)), "xxxxxxx>", "to the last one")
    expectEqual(Set(MoveWords.steps(isStarted: false, step: nil).map(\.title)).count, 8, "and each has a name of its own")

    expectEqual(MoveWords.failure("The disk is full."), "The disk is full. Nothing was moved, and your old folder is still in use.", "a move that failed says what that means")
    expectEqual(MoveWords.failure("The disk is full"), "The disk is full. Nothing was moved, and your old folder is still in use.", "as a sentence of its own")
    expectEqual(MoveWords.failure("Stopped. Nothing was moved, and your old folder is still in use."), "Stopped. Nothing was moved, and your old folder is still in use.", "once")
    expectEqual(MoveWords.failure("graphs.json changed while it was being copied, so nothing was moved. Try again."), "graphs.json changed while it was being copied, so nothing was moved. Try again.", "also when it's said another way")
}

private func moveReportChecks() {
    let report = DataMove.Report(
        moved: ["AGENT_GUIDE.md", "PLAYBOOK.md", "curation.jsonl", "playbook.before-import-2026-11-02.json", "playbook.json"],
        leftOut: 2, carried: 5, lost: ["Hide \"oldThing\" in work/shop/src/gone.ts: that item isn't in the new index"],
        waiting: [.init(entry: "r1", project: "work/till", decision: "Hide \"openDrawer\" in work/till/src/drawer.ts")],
        notNeeded: ["Hide the config key \"scripts\": config files aren't in the new index"], relinked: ["work/shop", "work/till"], leftBehind: ["my-notes.txt"],
        problems: ["home/gone isn't there any more"]
    )
    let parts = MoveWords.parts(of: report)
    expectEqual(parts.map(\.kind), [.moved, .lost, .waiting, .notNeeded, .leftBehind, .problems], "what moved comes first, then what didn't, and problems last")
    expectEqual(parts[0].lines.map { "\($0.what): \($0.detail ?? "")" }, [
        "Your Playbook: playbook.json, PLAYBOOK.md, playbook.before-import-2026-11-02.json",
        "Cleanup decisions: curation.jsonl, with 5 still in force",
        "The guide AI tools read: AGENT_GUIDE.md",
        "What's left out of the index: 2 paths from .graphifyignore",
        "Links to the workflow's skills: 2 repos: work/shop, work/till",
    ], "files are told by what they are to you")
    expectEqual(parts[1].lines.map(\.what), ["Hide \"oldThing\" in work/shop/src/gone.ts: that item isn't in the new index"], "what was lost is named, line by line")
    expectEqual(parts[2].lines.map(\.what), ["Hide \"openDrawer\" in work/till/src/drawer.ts: work/till isn't indexed"], "what waits says for which project")
    expectEqual(parts.last?.lines.map(\.what), ["home/gone isn't there any more"], "and so is each problem")

    expectEqual(MoveWords.parts(of: DataMove.Report(moved: ["folders.json"])).map(\.kind), [.moved], "an empty part is left out")
    let single = MoveWords.parts(of: DataMove.Report(leftOut: 1, relinked: ["work/shop"]))
    expectEqual(single.first?.lines.map { $0.detail ?? "" }, ["1 path from .graphifyignore", "1 repo: work/shop"], "one isn't several")
}

private func afterMoveWordsChecks() {
    expectEqual([ToolChange.Kind.pointer, .chatApp, .graphifySkill, .yours].map(MoveWords.startsTicked), [true, true, false, nil], "what points at the old folder starts ticked, graphify's skill doesn't, and yours can't be ticked")

    expectEqual(MoveWords.applied(2, problems: 0), "2 changes made.", "it says how many changes were made")
    expectEqual(MoveWords.applied(1, problems: 0), "1 change made.", "also when it's one")
    expectEqual(MoveWords.applied(3, problems: 1), "2 of 3 changes made.", "and when not all were")
    expectEqual(MoveWords.applied(2, problems: 2), "No change was made.", "or none")

    func uv(_ there: String...) -> String? { MoveWords.uvPath(home: "/Users/sam", isThere: there.contains) }
    expectEqual(uv("/Users/sam/.local/bin/uv", "/opt/homebrew/bin/uv"), "/Users/sam/.local/bin/uv", "the uv Graphitree would have used is looked for first")
    expectEqual(uv("/usr/local/bin/uv"), "/usr/local/bin/uv", "then Homebrew's, on either kind of Mac")
    expectEqual(uv(), nil, "there may be none")
    let own = MoveWords.removing(uv: "/Users/sam/.local/bin/uv", home: "/Users/sam")
    expectEqual(own?.graphify, "~/.local/bin/uv tool uninstall graphifyy", "Terminal may not find that uv by its name, so the command has its path")
    expectEqual(own?.uv, "rm ~/.local/bin/uv ~/.local/bin/uvx", "and it's removed the way its own guide says")
    let brew = MoveWords.removing(uv: "/opt/homebrew/bin/uv", home: "/Users/sam")
    expectEqual(brew?.graphify, "/opt/homebrew/bin/uv tool uninstall graphifyy", "Homebrew's takes graphify away too")
    expectEqual(brew?.uv, "brew uninstall uv", "but Homebrew removes uv itself")
    check(MoveWords.removing(uv: nil, home: "/Users/sam") == nil, "with no uv, there's no command to give")
}

private func leftOutWordsChecks() {
    func words(_ project: String, _ pattern: String) -> String {
        let line = BuildWords.leftOut(LeftOut.Line(project: project, pattern: pattern))
        return "\(line.what) | \(line.place)"
    }
    expectEqual(words("home/old", ""), "All of home/old | Nothing in it is indexed", "a line with no pattern is the whole project, or a whole folder of them")
    expectEqual(words("*", ""), "Every project | Nothing is indexed", "for every project, it's everything")
    expectEqual(words("work/shop", "/vendor/"), "The folder vendor | In work/shop", "a path that ends in a slash is a folder")
    expectEqual(words("work/shop", "src/legacy/**"), "The folder src/legacy | In work/shop", "so is one that ends in two stars")
    expectEqual(words("work/shop", "/src/api.ts"), "The file src/api.ts | In work/shop", "any other path is a file")
    expectEqual(words("*", "**/dist/"), "Any folder called dist | In every project", "two stars in front mean at any depth, and a star for a project is every one")
    expectEqual(words("*", "**/api.ts"), "Any file called api.ts | In every project", "for a file too")
    expectEqual(words("work/shop", "api.ts"), "Any file called api.ts | In work/shop", "and a name with no slash is at any depth")
    expectEqual(words("*", "**/*.snap"), "Files ending in .snap | In every project", "a star and an ending is a kind of file")
    expectEqual(words("*", "*.min.js"), "Files ending in .min.js | In every project", "also a longer ending")
    expectEqual(words("work/shop", "/src/*.snap"), "Paths that match /src/*.snap | In work/shop", "a star anywhere else is shown as it was written")
    expectEqual(words("work/shop", "src/gen*/"), "Paths that match src/gen*/ | In work/shop", "also in a folder's name")
    expectEqual(words("work/shop", "**/*"), "All of work/shop | Nothing in it is indexed", "a pattern for everything is the whole project")

    let lines: [LeftOut.Line] = [
        .init(project: "work/shop", pattern: "/vendor/"), .init(project: "*", pattern: "**/*.snap"), .init(project: "home/old", pattern: ""),
        .init(project: "work/shop", pattern: "/src/legacy/"), .init(project: "home/notes", pattern: "/dist/"),
    ]
    expectEqual(BuildWords.inOrder(lines).map { $0.project + " " + $0.pattern }, ["home/old ", "* **/*.snap", "home/notes /dist/", "work/shop /src/legacy/", "work/shop /vendor/"], "whole projects come first, then what's left out everywhere, then each project's own")

    expectEqual(BuildWords.progress(done: 4, of: 7), "4 of 7 done", "a round says how far it is")
    expectEqual(BuildWords.progress(done: 0, of: 1), nil, "a round of one project has nothing to count")
    expectEqual(BuildWords.progress(done: 0, of: 0), nil, "nor has one that's just starting")
}

private func projectWordsChecks() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }
    let now = date(2026, 12, 17, 12, 30)
    func words(_ state: ProjectState, _ indexedAt: Date?) -> String {
        BuildWords.state(ProjectStatus(project: "work/shop", state: state, indexedAt: indexedAt), now: now, calendar: calendar)
    }

    // MARK: How old an index is

    expectEqual(words(.ready, now.addingTimeInterval(-20)), "Last indexed just now", "an index from this minute is from just now")
    expectEqual(words(.ready, now.addingTimeInterval(30)), "Last indexed just now", "so is one from a clock that's a little ahead")
    expectEqual(words(.ready, date(2026, 12, 17, 12, 29)), "Last indexed 1 minute ago", "one minute isn't minutes")
    expectEqual(words(.ready, date(2026, 12, 17, 12, 25)), "Last indexed 5 minutes ago", "a recent index is told in minutes")
    expectEqual(words(.ready, date(2026, 12, 17, 11, 30)), "Last indexed 1 hour ago", "then in hours")
    expectEqual(words(.ready, date(2026, 12, 17, 3, 0)), "Last indexed 9 hours ago", "for the rest of the day")
    expectEqual(words(.ready, date(2026, 12, 16, 23, 0)), "Last indexed yesterday", "the day before is yesterday, however few hours ago")
    expectEqual(words(.ready, date(2026, 12, 14, 9, 0)), "Last indexed on 14 December", "an older one is told by its day")
    expectEqual(words(.ready, date(2025, 12, 14, 9, 0)), "Last indexed on 14 December 2025", "with the year, when it isn't this one")
    expectEqual(words(.ready, nil), "Not indexed yet", "a project with no date hasn't been indexed")

    // MARK: When a refresh failed

    expectEqual(words(.failed, date(2026, 12, 14, 9, 0)), "Couldn't be refreshed. Showing 14 December's index", "after a failed refresh, it says which index is shown")
    expectEqual(words(.failed, date(2026, 12, 16, 9, 0)), "Couldn't be refreshed. Showing yesterday's index", "also yesterday's")
    expectEqual(words(.failed, date(2026, 12, 17, 9, 30)), "Couldn't be refreshed. Showing the index from 3 hours ago", "or one from today")
    expectEqual(words(.failed, date(2025, 12, 14, 9, 0)), "Couldn't be refreshed. Showing the index from 14 December 2025", "or one from another year")
    expectEqual(words(.failed, nil), "Couldn't be indexed, so there's nothing of it to show yet", "a project that never worked shows nothing")
    expectEqual(BuildWords.reason("codegraph said “disk is full”"), "codegraph said “disk is full”.", "why it failed is a sentence")
    expectEqual(BuildWords.reason("it took too long"), "It took too long.", "that starts as one")
    expectEqual(BuildWords.reason("codegraph took too long, so it was stopped."), "codegraph took too long, so it was stopped.", "and ends once")
    check(BuildWords.setup(needsCodegraph: true, needsMove: false).hasPrefix("Graphitree needs codegraph before"), "before setup, Build says codegraph is missing")
    check(BuildWords.setup(needsCodegraph: false, needsMove: true).hasPrefix("codegraph is installed."), "or that only the move is left")
    check(BuildWords.setup(needsCodegraph: true, needsMove: true).contains("codegraph, and"), "or both")
    func window(_ isNeeded: Bool, putOff: Bool = false, moving: Bool = false, moved: Bool = false) -> Bool {
        CodegraphSetup.hasWindow(isNeeded: isNeeded, isPutOff: putOff, isMoving: moving, hasMoved: moved)
    }
    expectEqual([window(true), window(false)], [true, false], "setup has the window for as long as something is left to set up")
    check(!window(true, putOff: true), "\"Not now\" gives the window back")
    expectEqual([window(true, putOff: true, moving: true), window(false, moving: true)], [true, true], "but never hides a move that's under way")
    expectEqual([window(true, putOff: true, moved: true), window(false, moved: true)], [true, true], "or what it did, until that's closed")
    let onMap = [(ProjectState.ready, now as Date?), (.failed, now), (.failed, nil), (.noCode, now)].map { ProjectStatus(project: "work/shop", state: $0, indexedAt: $1).isOnMap }
    expectEqual(onMap, [true, true, false, false], "a project is on the map once it has been indexed, if it has code")
    expectEqual(words(.noCode, now), "No code codegraph can read", "a project without code isn't a failure")

    let changed = MoveWords.changedInOldFolder(["Your Playbook", "Cleanup decisions"], old: "~/Code/graphify-out", new: "~/Code/graphitree-data")
    check(changed.contains("these changed there: Your Playbook, Cleanup decisions.") && changed.contains("rename graphitree-data, and open"), "what changed in the old folder is named, with how to have it here")

    // MARK: An empty map

    func empty(_ states: [ProjectState]) -> String {
        let words = BuildWords.emptyMap(states.map { ProjectStatus(project: "work/shop", state: $0) }, hiddenItems: 0, root: "~/Code")
        return words.title + (words.canRefresh ? ", refresh" : "")
    }
    expectEqual(empty([.noCode, .noCode]), "No code found", "an empty map says there's no code only when no project has any")
    expectEqual(empty([.noCode, .failed]), "Your projects couldn't be indexed, refresh", "not when one went wrong")
    expectEqual(empty([]), "Nothing is indexed yet, refresh", "nor before anything was looked at")
    expectEqual(empty([.ready, .noCode]), "Nothing to show", "nor when the cleanup hides all of it")
    let isSaidHidden = [3, 0].map { BuildWords.emptyMap([ProjectStatus(project: "work/shop", state: .ready)], hiddenItems: $0, root: "~/Code").detail.contains("hidden by your cleanup") }
    expectEqual(isSaidHidden, [true, false], "which it says only when something is hidden")

    func at(_ project: String, _ state: ProjectState, _ date: Date?) -> ProjectStatus { ProjectStatus(project: project, state: state, indexedAt: date) }
    let early = date(2026, 12, 17, 9, 0), late = date(2026, 12, 17, 12, 0), old = date(2026, 12, 1, 9, 0)
    expectEqual(BuildWords.refreshedAt([at("a", .ready, late), at("b", .ready, early), at("c", .failed, old), at("d", .noCode, old)]), early, "the rail goes by the project that's furthest behind, of those that can be refreshed")
    expectEqual(BuildWords.refreshedAt([at("c", .failed, old)]), old, "or of all, when none can")
    expectEqual(BuildWords.refreshedAt([at("a", .failed, nil)]), nil, "and has no time when nothing was ever indexed")

    // MARK: The list

    func status(_ project: String, _ state: ProjectState) -> ProjectStatus { ProjectStatus(project: project, state: state, indexedAt: now) }
    let mixed = [status("home/letters", .noCode), status("home/notes", .ready), status("work/till", .failed), status("work/shop", .ready), status("work/prices", .failed)]
    let groups = BuildWords.groups(mixed)
    expectEqual(groups.problems.map(\.project), ["work/prices", "work/till"], "projects that couldn't be refreshed are a group of their own, by name")
    expectEqual(groups.indexed.map(\.project), ["home/notes", "work/shop"], "apart from the ones that could")
    expectEqual(groups.noCode.map(\.project), ["home/letters"], "and the ones with no code")

    expectEqual(BuildWords.summary(mixed), "5 projects. 2 couldn't be refreshed. 1 has no code codegraph can read.", "the summary counts what needs a look")
    expectEqual(BuildWords.summary([status("work/shop", .ready), status("work/till", .ready)]), "2 projects, all indexed.", "and says so when nothing does")
    expectEqual(BuildWords.summary([status("work/shop", .ready)]), "1 project, indexed.", "one project isn't all of them")
    expectEqual(BuildWords.summary([]), "No project is indexed yet. Refresh All looks for them.", "with none, it says what to do")
    expectEqual(BuildWords.groups([status("work/till-12", .ready), status("work/till-4", .ready)]).indexed.map(\.project), ["work/till-4", "work/till-12"], "numbers in names are in the order a person counts")
}
