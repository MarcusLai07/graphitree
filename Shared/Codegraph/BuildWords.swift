import Foundation

/// What Build says about each project, and about what's left out of the index.
enum BuildWords {
    /// What's left to set up before anything can be indexed.
    static func setup(needsCodegraph: Bool, needsMove: Bool) -> String {
        let left = needsCodegraph && needsMove ? "Graphitree needs codegraph, and its own files out of graphify's folder, before it can index anything."
            : needsMove ? "codegraph is installed. What's left is moving Graphitree's own files out of graphify's folder."
            : "Graphitree needs codegraph before it can index anything."
        return left + " Set Up takes you there."
    }

    // MARK: Projects

    /// How a project's index is, in a line.
    static func state(_ project: ProjectStatus, now: Date, calendar: Calendar = .current) -> String {
        guard project.state != .noCode else { return "No code codegraph can read" }
        let age = project.indexedAt.map { Age($0, now: now, calendar: calendar) }
        switch (project.state, age) {
        case (.failed, nil): return "Couldn't be indexed, so there's nothing of it to show yet"
        case (.failed, let age?): return "Couldn't be refreshed. Showing \(age.index)"
        case (_, nil): return "Not indexed yet"
        case (_, let age?): return "Last indexed \(age.ago)"
        }
    }

    /// What went wrong with a refresh, as a sentence.
    static func reason(_ problem: String) -> String {
        let isProgram = problem.hasPrefix("codegraph")
        return (isProgram ? problem : problem.prefix(1).uppercased() + problem.dropFirst()) + (problem.hasSuffix(".") ? "" : ".")
    }

    /// How long ago something was, the way a person would say it.
    private enum Age {
        case recent(String), yesterday, day(String, isThisYear: Bool)

        init(_ date: Date, now: Date, calendar: Calendar) {
            func ago(_ count: Int, _ unit: String) -> Age { .recent("\(count) \(unit)\(count == 1 ? "" : "s") ago") }
            let minutes = Int(now.timeIntervalSince(date) / 60)
            if minutes < 1 {
                self = .recent("just now")
            } else if minutes < 60 {
                self = ago(minutes, "minute")
            } else if calendar.isDate(date, inSameDayAs: now) {
                self = ago(minutes / 60, "hour")
            } else if let before = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: before) {
                self = .yesterday
            } else {
                let isThisYear = calendar.isDate(date, equalTo: now, toGranularity: .year)
                // The words around it are English, so the month is too.
                var style = Date.FormatStyle(locale: Locale(identifier: "en_GB"), calendar: calendar, timeZone: calendar.timeZone).day().month(.wide)
                if !isThisYear { style = style.year() }
                self = .day(date.formatted(style), isThisYear: isThisYear)
            }
        }

        var ago: String {
            switch self {
            case .recent(let words): words
            case .yesterday: "yesterday"
            case .day(let day, _): "on \(day)"
            }
        }

        /// The index from then.
        var index: String {
            switch self {
            case .recent(let words): "the index from \(words)"
            case .yesterday: "yesterday's index"
            case .day(let day, isThisYear: true): "\(day)'s index"
            case .day(let day, isThisYear: false): "the index from \(day)"
            }
        }
    }

    /// The projects as Build lists them, each group by name.
    static func groups(_ projects: [ProjectStatus]) -> (problems: [ProjectStatus], indexed: [ProjectStatus], noCode: [ProjectStatus]) {
        func those(_ state: ProjectState) -> [ProjectStatus] {
            projects.filter { $0.state == state }.sorted { $0.project.localizedStandardCompare($1.project) == .orderedAscending }
        }
        return (those(.failed), those(.ready), those(.noCode))
    }

    /// All of them in a line, with how many need a look.
    static func summary(_ projects: [ProjectStatus]) -> String {
        guard !projects.isEmpty else { return "No project is indexed yet. Refresh All looks for them." }
        let groups = groups(projects)
        let count = "\(projects.count) project\(projects.count == 1 ? "" : "s")"
        var parts: [String] = []
        if !groups.problems.isEmpty { parts.append("\(groups.problems.count) couldn't be refreshed.") }
        if !groups.noCode.isEmpty { parts.append("\(groups.noCode.count) \(groups.noCode.count == 1 ? "has" : "have") no code codegraph can read.") }
        guard !parts.isEmpty else { return count + (projects.count == 1 ? ", indexed." : ", all indexed.") }
        return ([count + "."] + parts).joined(separator: " ")
    }

    /// How far a round is, or nil when it's about one project.
    static func progress(done: Int, of total: Int) -> String? { total > 1 ? "\(done) of \(total) done" : nil }

    // MARK: What's left out

    /// What a line of the list leaves out, and where.
    static func leftOut(_ line: LeftOut.Line) -> (what: String, place: String) {
        let isEverywhere = line.project == LeftOut.everyProject
        // As a `PathGlob` reads it: a name with no slash, or two stars in front, is at any depth.
        var path = line.pattern
        let isFolder = path.hasSuffix("/") || path.hasSuffix("/**")
        if path.hasSuffix("/**") { path.removeLast(2) }
        let isAnyDepth = path.hasPrefix("**/") || !path.contains("/")
        if path.hasPrefix("**/") { path.removeFirst(3) }
        path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        if ["", "*", "**"].contains(path) {
            return isEverywhere ? ("Every project", "Nothing is indexed") : ("All of \(line.project)", "Nothing in it is indexed")
        }
        let place = isEverywhere ? "In every project" : "In \(line.project)"
        if !path.contains("*") {
            let kind = isFolder ? "folder" : "file"
            return (isAnyDepth ? "Any \(kind) called \(path)" : "The \(kind) \(path)", place)
        }
        let ending = path.dropFirst()
        if isAnyDepth, !isFolder, path.hasPrefix("*."), !ending.contains("*"), !ending.contains("/") { return ("Files ending in \(ending)", place) }
        return ("Paths that match \(line.pattern)", place)
    }

    /// Whole projects, then what's left out of every one, whose star sorts before any name, then the
    /// rest by project.
    static func inOrder(_ lines: [LeftOut.Line]) -> [LeftOut.Line] {
        func key(_ line: LeftOut.Line) -> (Int, String, String) { (line.pattern.isEmpty ? 0 : 1, line.project, line.pattern) }
        return lines.sorted { key($0) < key($1) }
    }
}

extension BuildWords {
    /// What the map says while it's empty and nothing is being indexed, and whether a refresh could help.
    static func emptyMap(_ projects: [ProjectStatus], hiddenItems: Int, root: String) -> (title: String, detail: String, canRefresh: Bool) {
        let failed = projects.filter { $0.state == .failed }.count
        if projects.isEmpty { return ("Nothing is indexed yet", "A refresh looks for your projects in \(root).", true) }
        if failed > 0 { return ("Your projects couldn't be indexed", "\(failed) of \(projects.count) went wrong. Build says why for each.", true) }
        if projects.allSatisfy({ $0.state == .noCode }) { return ("No code found", "codegraph found nothing it can read in \(root). Build lists each project.", false) }
        if hiddenItems > 0 { return ("Nothing to show", "Your projects are indexed, and everything in them is hidden by your cleanup. Build lists each project.", false) }
        return ("Nothing to show", "Your projects are indexed, and codegraph found nothing in them to draw. Build lists each project.", false)
    }

    static let itemGone = "That isn't in the index any more. Its code has changed, or its project was left out."

    /// When every project was last up to date: the date of the one that's furthest behind. One that
    /// can't be refreshed says so in Build, and isn't counted here.
    static func refreshedAt(_ projects: [ProjectStatus]) -> Date? {
        let ready = projects.filter { $0.state == .ready }.compactMap(\.indexedAt)
        return (ready.isEmpty ? projects.compactMap(\.indexedAt) : ready).min()
    }
}

/// What the move screen says: its steps, what it did, and what's left for the person to do.
enum MoveWords {
    struct StepLine: Equatable {
        enum State: String { case done, now, later }
        var title: String
        var state: State
    }

    /// Every step of the move, with how far it is. `step` is nil while the projects are indexed,
    /// which comes first.
    static func steps(isStarted: Bool, step: DataMove.Step?) -> [StepLine] {
        let all: [DataMove.Step?] = [nil] + DataMove.Step.allCases
        let now = isStarted ? all.firstIndex(of: step) ?? 0 : -1
        return all.enumerated().map { place, step in
            StepLine(title: title(of: step), state: place < now ? .done : place == now ? .now : .later)
        }
    }

    private static func title(of step: DataMove.Step?) -> String {
        switch step {
        case nil: "Index every project"
        case .copying: "Copy the files"
        case .checking: "Check the copy"
        case .leftOut: "Carry over what you left out"
        case .decisions: "Carry over your cleanup decisions"
        case .finishing: "Put the new folder in use"
        case .links: "Fix links in your repos"
        case .notes: "Remove Graphitree's copies of AI memory notes"
        }
    }

    /// Why a move failed, with what that means for the old folder unless it says so itself.
    static func failure(_ problem: String) -> String {
        guard !problem.localizedCaseInsensitiveContains("nothing was moved") else { return problem }
        return problem + (problem.hasSuffix(".") ? " " : ". ") + "Nothing was moved, and your old folder is still in use."
    }

    // MARK: What it did

    struct Part: Equatable {
        enum Kind { case moved, lost, waiting, notNeeded, leftBehind, problems }
        struct Line: Equatable { var what: String; var detail: String? }
        var kind: Kind
        var lines: [Line]
    }

    static func title(of kind: Part.Kind) -> String {
        switch kind {
        case .moved: "What moved"
        case .lost: "Couldn't be carried over"
        case .waiting: "Waiting for a project"
        case .notNeeded: "No longer needed"
        case .leftBehind: "Stayed behind in \(DataFolder.oldName)"
        case .problems: "To look at"
        }
    }

    /// The report in parts, without the empty ones.
    static func parts(of report: DataMove.Report) -> [Part] {
        func repos(_ count: Int) -> String { "\(count) repo\(count == 1 ? "" : "s")" }
        var moved = DataFolder.contents.compactMap { name, files -> Part.Line? in
            let found = files.flatMap { file in report.moved.filter { PathGlob("/" + file).matches($0) } }
            guard !found.isEmpty else { return nil }
            return .init(what: name, detail: found.joined(separator: ", ") + (found.contains("curation.jsonl") ? ", with \(report.carried) still in force" : ""))
        }
        if report.leftOut > 0 { moved.append(.init(what: "What's left out of the index", detail: "\(report.leftOut) path\(report.leftOut == 1 ? "" : "s") from .graphifyignore")) }
        if !report.relinked.isEmpty { moved.append(.init(what: "Links to the workflow's skills", detail: "\(repos(report.relinked.count)): \(report.relinked.joined(separator: ", "))")) }
        func lines(_ texts: [String]) -> [Part.Line] { texts.map { .init(what: $0) } }
        return [
            Part(kind: .moved, lines: moved),
            Part(kind: .lost, lines: lines(report.lost)),
            Part(kind: .waiting, lines: lines(report.waiting.map(\.inWords))),
            Part(kind: .notNeeded, lines: lines(report.notNeeded)),
            Part(kind: .leftBehind, lines: lines(report.leftBehind)),
            Part(kind: .problems, lines: lines(report.problems + report.unfinished)),
        ].filter { !$0.lines.isEmpty }
    }

    // MARK: AI tools' settings

    /// Whether a change starts ticked. Nil is one the person makes themselves.
    static func startsTicked(_ kind: ToolChange.Kind) -> Bool? {
        switch kind {
        case .pointer, .chatApp: true
        // It takes something away from a tool, so that's theirs to say.
        case .graphifySkill: false
        case .yours: nil
        }
    }

    /// How making the ticked changes went.
    static func applied(_ count: Int, problems: Int) -> String {
        let made = max(0, count - problems)
        if made == 0 { return "No change was made." }
        return made == count ? "\(count) change\(count == 1 ? "" : "s") made." : "\(made) of \(count) changes made."
    }

    // MARK: After the move

    /// Says what was changed in the old folder since the move, and how to have it here.
    static func changedInOldFolder(_ what: [String], old: String, new: String) -> String {
        let name = (new as NSString).lastPathComponent
        return "Since Graphitree's files moved out of \(old), these changed there: \(what.joined(separator: ", ")). Graphitree uses \(new), so it doesn't have those changes.\n\n"
            + "To have them here, quit Graphitree, rename \(name), and open Graphitree again. It then moves the old files once more. What you changed since the move stays in the folder you renamed."
    }

    // MARK: Removing graphify

    /// Where the uv is that installed graphify: Astral's own installer, which Graphitree used, then
    /// Homebrew on Apple silicon and on Intel.
    static func uvPath(home: String, isThere: (String) -> Bool) -> String? {
        ["\(home)/.local/bin/uv", "/opt/homebrew/bin/uv", "/usr/local/bin/uv"].first(where: isThere)
    }

    /// What to run in Terminal to remove graphify, and then uv. The full path is there because
    /// Graphitree's install of uv left the shell settings alone, so Terminal may not know its name.
    static func removing(uv: String?, home: String) -> (graphify: String, uv: String)? {
        guard let uv else { return nil }
        let isInHome = uv.hasPrefix(home + "/")
        let path = isInHome ? "~" + uv.dropFirst(home.count) : uv
        return ("\(path) tool uninstall graphifyy", isInHome ? "rm \(path) \(path)x" : "brew uninstall uv")
    }
}
