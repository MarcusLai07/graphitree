import Foundation

/// Answers questions about code, for the `graphitree` command and the MCP tools. Inside a project
/// codegraph answers, with the source. Across projects the combined index does, with names and places.
struct Answers {
    struct Answer: Equatable {
        var text: String
        /// For the usage log: how much was found, or 1 when the answer doesn't say.
        var found: Int
    }

    let source: GraphSource
    /// Where it's asked.
    let cwd: String
    /// Nil when codegraph isn't installed.
    let program: CodegraphProgram?
    /// Where the combined index is.
    let cacheDirectory: URL
    let locks: URL

    static let cutNote = "\n[Cut to fit the budget.]"
    /// How an answer from an old index starts.
    static let oldIndex = "This is from the index of "

    func ask(_ question: String, _ options: AskOptions) throws -> Answer {
        let setup = try setup()
        switch try setup.places.scope(from: cwd, options) {
        case .one(let project, let folder, let isWorktree):
            let age = try refresh(project, at: folder, isWorktree: isWorktree, setup)
            let answer = try explore(question, in: folder, setup.program)
            return Answer(text: age + Self.cut(answer, to: options.budget), found: Self.found(in: answer))
        case .many(let projects):
            let search = try search(question, in: projects, setup)
            let list = search.items.isEmpty ? "Nothing in \(Self.count(projects)) has a name or a path like that." : Self.cut(Self.list(search.items), to: options.budget)
            let advice = "For the code itself, ask inside a project or name one."
            return Answer(text: list + "\n\n" + (search.notes + [advice]).joined(separator: "\n"), found: search.items.count)
        }
    }

    /// What a question's words are found in, and what to know about how current that is.
    struct Search: Equatable, Sendable {
        var items: [AnswerItem]
        var notes: [String] = []
    }

    /// Looks in every project, or in only one, for the app's own search. They're brought up to date
    /// first, as for any question.
    func search(_ question: String, in project: String? = nil) throws -> Search {
        let setup = try setup()
        return try search(question, in: setup.places.projects(only: project), setup)
    }

    /// The same from what the last refresh left, which is there at once.
    func searchNow(_ question: String, in project: String? = nil) throws -> Search {
        let places = ProjectPlaces(source: source, leftOut: try LeftOut.now(for: source))
        return Search(items: try combined().searchItems(question, in: places.projects(only: project)))
    }

    private func search(_ question: String, in projects: [String], _ setup: Setup) throws -> Search {
        let round = try refresh(projects, setup)
        let indexed = Set(try round.index.projectStatuses().filter { $0.indexedAt != nil }.map(\.project))
        return Search(items: try round.index.searchItems(question, in: projects),
                      notes: round.notes(searched: indexed, unsearched: round.late.union(round.failed).subtracting(indexed)))
    }

    /// Where a function, class or file is used. codegraph links nothing between projects, so across
    /// several this is each project's own answer.
    func affected(_ name: String, _ options: AskOptions) throws -> Answer {
        let setup = try setup()
        switch try setup.places.scope(from: cwd, options) {
        case .one(let project, let folder, let isWorktree):
            let age = try refresh(project, at: folder, isWorktree: isWorktree, setup)
            let found = try uses(of: name, in: project, at: folder, setup, hiding: try? combined())
            let text = found.isEmpty ? "Nothing called \(name) in \(project)." : Self.list(found)
            return Answer(text: age + Self.cut(text, to: options.budget), found: Self.count(found))
        case .many(let projects):
            let round = try refresh(projects, setup)
            var found: [Found] = [], searched = Set<String>()
            for project in projects {
                guard let uses = try? uses(of: name, in: project, at: setup.places.folder(of: project), setup, hiding: round.index) else { continue }
                found += uses
                searched.insert(project)
            }
            let notes = round.notes(searched: searched, unsearched: Set(projects).subtracting(searched))
            let text = found.isEmpty ? "Nothing called \(name) in \(Self.count(projects))." : Self.cut(Self.list(found), to: options.budget)
            return Answer(text: ([text] + (notes.isEmpty ? [] : [notes.joined(separator: "\n")])).joined(separator: "\n\n"), found: Self.count(found))
        }
    }

    // MARK: Bringing it up to date

    private struct Setup {
        let program: CodegraphProgram
        let leftOut: LeftOut
        let places: ProjectPlaces
    }

    /// What every answer needs. It's read each time, because an MCP server runs for days.
    private func setup() throws -> Setup {
        guard let program else { throw PlaybookError(message: CodegraphSetup.notInstalled) }
        let leftOut = try LeftOut.now(for: source)
        return Setup(program: program, leftOut: leftOut, places: ProjectPlaces(source: source, leftOut: leftOut))
    }

    private func combined() throws -> GraphIndex { try GraphIndex.openCombined(source: source, cacheDirectory: cacheDirectory) }

    private func refresher(_ setup: Setup) throws -> ProjectRefresher {
        let rules = try CurationLog(url: source.outDirectory.appendingPathComponent("curation.jsonl")).entries
        return ProjectRefresher(index: try combined(), program: setup.program, locks: locks, rules: RuleSet(entries: rules), leftOut: setup.leftOut)
    }

    /// Refreshes one project or worktree. Gives what to say first when its index is an old one.
    private func refresh(_ project: String, at folder: URL, isWorktree: Bool, _ setup: Setup) throws -> String {
        let result: ProjectIndex.Refresh
        // A worktree never joins the combined index. A project doesn't have to: in a sandbox that
        // can't always be opened, and only answers across projects need it.
        if !isWorktree, let refresher = try? refresher(setup) {
            result = refresher.refresh(project, at: folder)
        } else {
            result = ProjectIndex(folder: folder, program: setup.program, locks: locks).refresh(leftOut: setup.leftOut.patterns(for: project))
        }
        switch result {
        case .ready: return ""
        case .old(let date, let why): return Self.oldIndex + "\(Self.format(date)). It couldn't be brought up to date: \(why).\n\n"
        case .noCode: throw PlaybookError(message: "\(project) has no code codegraph can read.")
        case .stillIndexing: throw PlaybookError(message: "\(project) is being indexed for the first time. Ask again in a minute.")
        case .failed(let why): throw PlaybookError(message: "\(project) couldn't be indexed: \(why)")
        }
    }

    /// What refreshing several projects left behind.
    private struct Round {
        let index: GraphIndex
        let late: Set<String>, failed: Set<String>

        func notes(searched: Set<String>, unsearched: Set<String>) -> [String] {
            func note(_ start: String, _ named: Set<String>) -> String? { named.isEmpty ? nil : "\(start): \(Answers.names(named))." }
            return [
                note("Not brought up to date in time, so these may be behind", late.intersection(searched)),
                note("Couldn't be refreshed, so these may be behind", failed.subtracting(late).intersection(searched)),
                note("No index to read, so not searched", unsearched),
            ].compactMap { $0 }
        }
    }

    /// Refreshes what there's time for.
    private func refresh(_ projects: [String], _ setup: Setup) throws -> Round {
        let refresher: ProjectRefresher
        do { refresher = try self.refresher(setup) } catch {
            throw PlaybookError(message: "The index of all your projects can't be opened: \(error.localizedDescription) Ask inside a project, or name one.")
        }
        var failed = Set<String>()
        let late = Set(refresher.refresh(projects.map { ($0, setup.places.folder(of: $0)) }, within: 20, fresherThan: 600) { project, result in
            switch result {
            case .old, .failed: failed.insert(project)
            case .ready, .noCode, .stillIndexing: break
            }
        })
        return Round(index: refresher.index, late: late, failed: failed)
    }

    // MARK: Asking codegraph

    private func explore(_ question: String, in folder: URL, _ program: CodegraphProgram) throws -> String {
        // After the two dashes, a question can start with one.
        let run = try program.run(["explore", "--", question], folder, 60)
        guard !run.timedOut else { throw PlaybookError(message: "codegraph took too long to answer, so it was stopped.") }
        guard run.status == 0 else {
            throw PlaybookError(message: "codegraph couldn't answer: \(run.lastLine ?? "it didn't say why.")")
        }
        return run.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// How much codegraph says it found.
    private static func found(in answer: String) -> Int {
        if answer.hasPrefix("No relevant code found") { return 0 }
        guard let range = answer.range(of: #"Found \d+ symbol"#, options: .regularExpression) else { return 1 }
        return Int(answer[range].filter(\.isNumber)) ?? 1
    }

    // MARK: What uses a name

    /// One thing with the name that was asked for, and what uses it, less what's hidden.
    private struct Found {
        let project: String
        let use: Use
        let hidden: Int
    }

    private func uses(of name: String, in project: String, at folder: URL, _ setup: Setup, hiding index: GraphIndex?) throws -> [Found] {
        // It can be in the index all the same, where codegraph couldn't be told.
        let isLeftOut = LeftOut.matcher(setup.leftOut.patterns(for: project))
        var uses = try ProjectDatabase(folder: folder).usersOf(Self.plain(name, in: folder), project: project).filter { !isLeftOut($0.item.file) }
        for index in uses.indices { uses[index].users.removeAll { isLeftOut($0.file) } }
        let hidden = try index?.hiddenItems(among: Set(uses.flatMap(\.users).map(\.id))) ?? []
        return uses.map { use in
            var shown = use
            shown.users.removeAll { hidden.contains($0.id) }
            return Found(project: project, use: shown, hidden: use.users.count - shown.users.count)
        }
    }

    /// A name as codegraph has it, from one written as a call, `add()`, or a file's path from here or
    /// in full.
    private static func plain(_ name: String, in folder: URL) -> String {
        if name.hasSuffix("()") { return String(name.dropLast(2)) }
        for start in ["./", folder.path + "/", folder.resolvingSymlinksInPath().path + "/"] where name.hasPrefix(start) { return String(name.dropFirst(start.count)) }
        return name
    }

    private static func places(_ count: Int) -> String { "\(count) place\(count == 1 ? "" : "s")" }

    private static func count(_ uses: [Found]) -> Int { uses.reduce(0) { $0 + $1.use.users.count } }

    /// Two things with the same name are listed apart.
    private static func list(_ uses: [Found]) -> String {
        let blocks = uses.map { found -> String in
            let item = found.use.item, users = found.use.users
            let title = "\(found.project): \(item.kind) \(found.use.fullName)" + (item.kind == "file" ? "" : ", \(item.file):\(item.line)")
            let total = switch (users.count, found.hidden) {
            case (0, 0): "Nothing uses it."
            case (0, let hidden): "\(Self.places(hidden)), hidden by your cleanup."
            case (let shown, 0): "\(Self.places(shown))."
            case (let shown, let hidden): "\(Self.places(shown)). \(hidden) more \(hidden == 1 ? "is" : "are") hidden by your cleanup."
            }
            return ([title] + users.map { "  \($0.file):\($0.line)  \($0.label)  \($0.relation)" } + [total]).joined(separator: "\n")
        }
        let isSwift = uses.contains { $0.use.item.file.hasSuffix(".swift") }
        return blocks.joined(separator: "\n\n") + (isSwift ? "\nIn Swift, some calls can be missed. Search for the name before you change it." : "")
    }

    // MARK: Wording

    /// By project, the one with the closest match first.
    private static func list(_ items: [AnswerItem]) -> String {
        var order: [String] = []
        var lines: [String: [String]] = [:]
        for item in items {
            if lines[item.project] == nil { order.append(item.project) }
            let file = item.path.hasPrefix(item.project + "/") ? String(item.path.dropFirst(item.project.count + 1)) : item.path
            lines[item.project, default: []].append("  \(file):\(item.location.dropFirst())  \(item.kind)  \(item.label)")
        }
        return order.map { ([$0] + (lines[$0] ?? [])).joined(separator: "\n") }.joined(separator: "\n\n")
    }

    private static func count(_ projects: [String]) -> String { "\(projects.count) project\(projects.count == 1 ? "" : "s")" }

    private static func names(_ projects: Set<String>) -> String {
        let shown = 12
        let sorted = projects.sorted()
        return sorted.prefix(shown).joined(separator: ", ") + (sorted.count > shown ? " and \(sorted.count - shown) more" : "")
    }

    /// Keeps whole lines within a budget in tokens, at four characters to one.
    private static func cut(_ text: String, to budget: Int?) -> String {
        guard let budget else { return text }
        let limit = min(max(budget, 0), text.count) * 4
        guard text.count > limit else { return text }
        let start = text.prefix(limit + 1)
        return (start.lastIndex(of: "\n").map { start[..<$0] } ?? start.prefix(limit)) + cutNote
    }

    private static func format(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy, HH:mm"
        return formatter.string(from: date)
    }
}
