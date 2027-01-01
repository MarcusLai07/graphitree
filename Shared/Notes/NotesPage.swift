import Foundation

/// A line on the Notes page: a project's notes, wherever they are.
struct NotesRow: Equatable, Identifiable, Sendable {
    enum State: Equatable, Sendable {
        /// In Graphitree, in this folder of `notes/`.
        case kept(String)
        /// With Claude, for a project that's here, or an empty one for the general notes.
        case withClaude(String)
        /// With Claude, from a folder that isn't there any more. The suggestion can be empty.
        case moved(suggestion: String)
        /// In Graphitree, in this folder of `notes/`, and nobody's until the owner says whose. The
        /// suggestion can be empty.
        case unclaimed(String, suggestion: String)
        /// With Claude, from a folder that isn't a project. They stay there.
        case outside
    }

    let id: String
    /// The project's path, `General`, or the place they came from. For ones that are nobody's, the
    /// project they were.
    let title: String
    let state: State
    let count: Int
    /// When the last of them changed.
    let changed: Date?
    /// Claude's folders that would move with it. A project that's kept can have some too, from
    /// another place that turned out to be its.
    var sources: [ClaudeNotes.Folder]
    /// How long the index is, for a project that's kept.
    var indexLines = 0
    var isIndexNearLimit = false
    /// How many the owner hasn't seen.
    var new = 0
    /// How many the index has no line for, so that Claude doesn't know of them.
    var unlisted = 0
    /// Whether what it was moved from is still with Claude.
    var hasOldCopies = false
    /// Whether they're worth going through again, and whether anyone can: there are notes, and their repo is here.
    var due = CleanUpDue.no
    var canCleanUp = false
    /// Why it can't move, or what's wrong with where it's kept.
    var problem: String?
    /// The other folders whose settings lead to these notes.
    var holders: [String] = []
    /// Whether the only one of them is no project of Graphitree's, so it can't be given them.
    var isHolderUnlisted = false
}

/// What serving a project does with its notes, said before it's done.
enum NotesWhenServed: Equatable, Sendable {
    /// They're here already, can't be kept here, or are another's, as a worktree's are. There's nothing to say.
    case here
    case starts
    case moves(Int)
    case stays(why: String)

    var words: String? {
        switch self {
        case .here: nil
        case .starts: "Its notes are kept in Graphitree from the start"
        case .moves(let notes): notes == 1 ? "1 note moves to Graphitree" : "\(notes) notes move to Graphitree"
        case .stays(let why): "Its notes stay with Claude: \(why)"
        }
    }
}

/// What the Notes page shows, and its words.
enum NotesPage {
    static let generalTitle = "General"

    /// Every line, in the order they're shown: the projects, the general notes, then those from
    /// folders that moved, then the ones that stay. `problem` says what's wrong with a project's
    /// settings file, by its path under the projects folder.
    static func rows(places: NotesPlaces, folders: [ClaudeNotes.Folder], data: URL, holders: [String: [String]] = [:], projects: [String] = [], now: Date = .now, problem: (String) -> String? = { _ in nil }) -> [NotesRow] {
        func title(_ project: String) -> String { project.isEmpty ? generalTitle : project }
        func project(of folder: ClaudeNotes.Folder) -> String? {
            switch folder.place {
            case .project(let project): return project
            case .general: return ""
            case .moved, .outside: return nil
            }
        }
        let root = GraphSource(outDirectory: data).rootPath, waiting = places.waiting(folders, root: root, moves: FolderMoves.load(from: data))
        func changed(_ folders: [ClaudeNotes.Folder]) -> Date? {
            folders.flatMap { folder in folder.notes.map { folder.folder.appendingPathComponent($0) } }
                .compactMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }.max()
        }
        func count(_ folders: [ClaudeNotes.Folder]) -> Int { folders.reduce(0) { $0 + $1.notes.count } }

        let unclaimed = places.places.filter { $0.value.was != nil }.map { name, place -> NotesRow in
            let notes = Note.all(in: NotesPlaces.folder(name, in: data)), here = holders[name] ?? [], only = here.count == 1 ? here[0] : "", isListed = projects.contains(only)
            return NotesRow(id: "kept:" + name, title: place.lastProject, state: .unclaimed(name, suggestion: isListed ? only : ""), count: notes.count, changed: notes.first?.changed, sources: [], holders: here, isHolderUnlisted: !only.isEmpty && !isListed)
        }
        var rows = places.places.filter { $0.value.was == nil }.map { name, place -> NotesRow in
            // A session starts in the repo, so it has to be there. The general notes have none to miss.
            let isRepoHere = place.waitsForRepo != true && (place.project.isEmpty || FileManager.default.fileExists(atPath: root + "/" + place.project))
            let folder = NotesPlaces.folder(name, in: data), notes = Note.all(in: folder), index = NotesIndex.read(in: folder)
            return NotesRow(
                id: "kept:" + name, title: title(place.project), state: .kept(name), count: notes.count, changed: notes.first?.changed,
                sources: waiting.filter { project(of: $0) == place.project }, indexLines: index.lines.count, isIndexNearLimit: index.isNearLimit,
                new: notes.filter { $0.changed > place.seenAt }.count,
                unlisted: notes.filter { !index.notes.contains($0.path) }.count,
                hasOldCopies: folders.contains { places.isOldCopy($0, of: place) },
                due: !isRepoHere ? .no : due(changed: notes.map(\.changed), cleanedAt: place.cleanedAt, movedAt: place.movedAt, now: now),
                canCleanUp: !notes.isEmpty && isRepoHere,
                problem: problem(place.project), holders: (holders[name] ?? []).filter { $0 != place.project }
            )
        }
        for (project, folders) in Dictionary(grouping: waiting.filter { project(of: $0) != nil }, by: { project(of: $0)! }) where places.folder(of: project) == nil {
            rows.append(NotesRow(id: "claude:" + project, title: title(project), state: .withClaude(project), count: count(folders), changed: changed(folders), sources: folders, problem: problem(project)))
        }
        rows.sort { ($0.title == generalTitle ? 1 : 0, $0.title.lowercased()) < ($1.title == generalTitle ? 1 : 0, $1.title.lowercased()) }
        rows += unclaimed.sorted { $0.title.lowercased() < $1.title.lowercased() }
        for folder in waiting {
            switch folder.place {
            case .moved(let from, let suggestion):
                rows.append(NotesRow(id: "moved:" + folder.name, title: from, state: .moved(suggestion: suggestion), count: count([folder]), changed: changed([folder]), sources: [folder]))
            case .project, .general, .outside: break
            }
        }
        for folder in waiting {
            guard case .outside(let name) = folder.place else { continue }
            rows.append(NotesRow(id: "outside:" + folder.name, title: name, state: .outside, count: count([folder]), changed: changed([folder]), sources: [folder]))
        }
        return rows
    }
}

// MARK: - Words

extension NotesPage {
    static let subtitle = "What your AI tools have learned about your projects"
    static let generalMeans = "For no single project"
    static let empty = ["What Claude learns about your projects is listed here, project by project.",
                        "Once a project's notes are kept here, other AI tools can save notes to them too."]

    static func count(_ notes: Int) -> String { notes == 0 ? "No notes" : "\(notes) note\(notes == 1 ? "" : "s")" }

    /// When the last note changed, by the days on the calendar.
    static func changed(_ date: Date?, now: Date, calendar: Calendar = .current) -> String? {
        guard let date else { return nil }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days < 1 { return "changed today" }
        if days == 1 { return "changed yesterday" }
        if days < 31 { return "changed \(days) days ago" }
        // The words around it are English, so the month is too.
        var style = Date.FormatStyle(locale: Locale(identifier: "en_GB"), calendar: calendar, timeZone: calendar.timeZone).day().month(.wide)
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { style = style.year() }
        return "changed on " + date.formatted(style)
    }

    // MARK: A row

    static func place(_ state: NotesRow.State) -> String {
        switch state {
        case .kept, .unclaimed: "Kept here"
        case .withClaude, .moved, .outside: "With Claude"
        }
    }

    /// A project is called by its own folder, with the main folder after it. An old place is shown as
    /// Claude wrote it.
    static func name(_ row: NotesRow) -> (name: String, folder: String?) {
        switch row.state {
        case .moved, .unclaimed, .outside: return (row.title, nil)
        case .kept, .withClaude:
            let folder = (row.title as NSString).deletingLastPathComponent
            return ((row.title as NSString).lastPathComponent, folder.isEmpty ? nil : folder)
        }
    }

    /// The project a row's notes go to: empty for the general notes, and nil until one is picked for
    /// notes from a folder that moved and for those that are nobody's.
    static func project(of row: NotesRow, picked: String? = nil) -> String? {
        switch row.state {
        case .withClaude(let project): return project
        case .kept(let place): return place == NotesPlaces.general ? "" : row.title
        case .moved(let suggestion), .unclaimed(_, let suggestion): return picked ?? (suggestion.isEmpty ? nil : suggestion)
        case .outside: return nil
        }
    }

    static func goesTo(_ project: String?) -> String { "goes to: " + (project ?? "choose…") }

    /// The projects and the general notes, then those from folders that moved, then the ones that stay.
    static func groups(_ rows: [NotesRow]) -> (projects: [NotesRow], moved: [NotesRow], staying: [NotesRow]) {
        var groups: (projects: [NotesRow], moved: [NotesRow], staying: [NotesRow]) = ([], [], [])
        for row in rows {
            switch row.state {
            case .kept, .withClaude: groups.projects.append(row)
            case .moved, .unclaimed: groups.moved.append(row)
            case .outside: groups.staying.append(row)
            }
        }
        return groups
    }

    static func canMove(_ row: NotesRow) -> Bool { row.problem == nil && !row.sources.isEmpty && row.state != .outside }

    /// What Move All moves: every project that can, and neither General nor a folder that moved. For one
    /// that's kept, what can be another repo's waits for its own button.
    static func moveAll(_ rows: [NotesRow]) -> [NotesRow] {
        rows.compactMap { row in
            var row = row
            switch row.state {
            case .moved: return nil
            case .kept: row.sources = row.sources.filter(\.isHere)
            case .withClaude, .unclaimed, .outside: break
            }
            return canMove(row) && project(of: row) != "" ? row : nil
        }
    }

    // MARK: Serving

    /// What serving takes of a project's notes with Claude, which is only what's surely its own. Why it
    /// takes none: its settings can't have the line, or the line would hide notes from Claude that stay
    /// there, as those in its own folder would be.
    static func servingTakes(_ rows: [NotesRow], project: String) -> (sources: [ClaudeNotes.Folder], why: String?) {
        for folder in rows.flatMap(\.sources) where !folder.others.isEmpty {
            if ([folder.path] + folder.others).contains(project) { return ([], "\(together(folder)), so nobody can tell whose they are.") }
        }
        guard let row = rows.first(where: { $0.state == .withClaude(project) }) else { return ([], nil) }
        if let problem = row.problem { return ([], problem) }
        let own = row.sources.filter { !$0.isHere && $0.path == project }
        guard own.isEmpty else { return ([], "Some were saved in \(project). If another repo was there before, they can be that one's.") }
        return (row.sources.filter(\.isHere), nil)
    }

    static func whenServed(_ look: NotesLook, project: String) -> NotesWhenServed {
        guard look.unavailable == nil, !look.withoutOwn.contains(project) else { return .here }
        // A copy of a repo has the line of the one it's a copy of.
        var isHere: Bool {
            look.rows.contains { row in
                if row.holders.contains(project) { return true }
                if case .kept = row.state { return self.project(of: row) == project }
                return false
            }
        }
        guard !isHere else { return .here }
        let takes = servingTakes(look.rows, project: project)
        if let why = takes.why ?? look.settingsProblems[project] { return .stays(why: why) }
        let count = takes.sources.reduce(0) { $0 + $1.notes.count }
        return count == 0 ? .starts : .moves(count)
    }

    /// The projects you serve that still have notes with Claude.
    static func toBring(_ rows: [NotesRow], served: Set<String>) -> [NotesRow] {
        moveAll(rows).filter { row in project(of: row).map(served.contains) == true }
    }

    /// The projects you serve whose notes can't move, or nil when there are none.
    static func cantBring(_ rows: [NotesRow], served: Set<String>) -> String? {
        let stuck = rows.compactMap { row -> String? in
            guard case .withClaude(let project) = row.state, row.problem != nil, served.contains(project) else { return nil }
            return project
        }
        return stuck.isEmpty ? nil : "The notes of \(listed(stuck)) can't move yet. The Notes page says why."
    }

    static func stillWithClaude(_ projects: Int) -> String {
        projects == 1 ? "1 project you serve still has notes with Claude." : "\(projects) projects you serve still have notes with Claude."
    }

    /// What Stop Serving says about notes, or nil when none of these projects' are here.
    static func whenStopped(_ look: NotesLook, projects: [String]) -> String? {
        let kept = look.rows.contains { row in
            if case .kept = row.state { projects.contains(row.title) } else { false }
        }
        guard kept else { return nil }
        return "\(projects.count == 1 ? "Its" : "Their") notes stay in Graphitree. Put Back on the Notes page returns them to Claude."
    }

    /// Why some of these can be another project's, for a question: Claude keeps more than one's in a folder,
    /// or another repo can have been where they were saved.
    private static func whose(_ rows: [NotesRow]) -> String {
        let sources = rows.filter { if case .moved = $0.state { false } else { true } }.flatMap(\.sources)
        let shared = sources.filter { !$0.others.isEmpty }.map { " \(together($0)), so some can be another's." }
        let left = sources.filter { $0.others.isEmpty && !$0.isHere && !$0.path.isEmpty }.map(\.path)
        return shared.joined() + (left.isEmpty ? "" : " Some were saved in \(named(left)). If another repo was there before, they can be that one's.")
    }

    private static func together(_ folder: ClaudeNotes.Folder) -> String {
        "Claude Code keeps the notes of \(named(([folder.path] + folder.others).sorted())) in one folder"
    }

    /// The places that some of a project's notes with Claude are from, where another repo can have been.
    private static func unsure(_ row: NotesRow) -> [String] {
        if case .moved = row.state { return [] }
        return row.sources.filter { !$0.isHere && !$0.path.isEmpty }.map(\.path)
    }

    private static func waitingCount(_ row: NotesRow) -> Int { row.sources.reduce(0) { $0 + $1.notes.count } }

    /// What's still with Claude for a project that's kept.
    static func waiting(_ row: NotesRow) -> String? {
        guard case .kept = row.state, !row.sources.isEmpty else { return nil }
        let count = waitingCount(row)
        let left = unsure(row)
        return (count == 0 ? "More with Claude" : "\(count) more with Claude") + (left.isEmpty ? "" : ", from \(named(left))")
    }

    static func new(_ count: Int) -> String? { count > 0 ? "\(count) new" : nil }

    static func staying(_ folders: Int) -> String { folders == 1 ? "1 folder stays with Claude" : "\(folders) folders stay with Claude" }

    /// Why a folder's notes stay with Claude, by what it's called.
    static func why(_ title: String) -> String {
        title.hasPrefix("~/") || title.hasPrefix("-") ? "Outside your projects folder" : "A folder of projects, not a project"
    }

    // MARK: A project that's open

    static func index(lines: Int) -> String { "index \(lines) of 200 lines" }

    /// An index is near the limit by its lines or by its size.
    static func indexWarning(_ row: NotesRow) -> String? {
        guard row.isIndexNearLimit else { return nil }
        return row.indexLines >= NotesIndex.nearLines ? "Claude loads the first 200 lines" : "Claude loads the first 25 KB"
    }

    static func unlisted(_ count: Int) -> String {
        count == 1 ? "1 note has no line in the index, so Claude doesn't know of it"
            : "\(count) notes have no line in the index, so Claude doesn't know of them"
    }

    static func marks(_ note: Note, isNew: Bool) -> [String] {
        [isNew ? "New" : nil, note.savedBy.map { "by \($0)" }, note.isAboutYou ? "About you" : nil].compactMap { $0 }
    }

    /// What Add to Playbook starts with.
    static func playbookLine(_ note: Note) -> String { oneLine(note.about.isEmpty ? note.name : note.about) }

    /// A rule is one line.
    static func oneLine(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    static func goesIn(_ part: String?) -> String { "goes in: " + (part ?? "choose…") }

    // MARK: What's wrong

    static func broken(_ projects: [String]) -> String? {
        guard !projects.isEmpty else { return nil }
        return "Claude can't find the notes of \(listed(projects)), because \(projects.count == 1 ? "its" : "their") settings lead somewhere else"
    }

    /// Projects by their folders' names, in a sentence. Two of one name keep their main folders.
    private static func listed(_ projects: [String]) -> String {
        let short = projects.map { $0.isEmpty ? generalTitle : ($0 as NSString).lastPathComponent }
        let names = zip(projects, short).map { project, name in short.filter { $0 == name }.count > 1 ? project : name }
        return named(names)
    }

    private static func named(_ names: [String]) -> String {
        names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }

    // MARK: Asking first

    private static let settingsFile = "personal settings file (.claude/settings.local.json)"
    private static let settingsDo = "tell Claude to read and save them there, and let it open that folder without asking."
    private static let bothFolders = "of your home folder and your projects folder"

    static func askMove(_ row: NotesRow, to project: String) -> String {
        let count = waitingCount(row)
        let what = count == 0 ? "The index is" : count == 1 ? "1 note is" : "\(count) notes are"
        let originals = whose([row]) + " Claude's own copies stay until you remove them."
        let copied: String
        switch row.state {
        // Its line is there already.
        case .kept: return what + " copied to Graphitree's folder, compared, and listed with the ones kept here." + originals
        case .moved: copied = " copied to Graphitree's folder, compared, and kept with \(project)'s."
        case .withClaude, .unclaimed, .outside: copied = " copied to Graphitree's folder and compared with Claude's."
        }
        let file = project.isEmpty ? "the \(settingsFile) \(bothFolders)" : "the repo's \(settingsFile)"
        return what + copied + " Then two settings in \(file) \(settingsDo)" + originals
    }

    static func askMoveAll(_ rows: [NotesRow]) -> String {
        let moving = moveAll(rows).compactMap { project(of: $0) }
        let what = moving.count > 4 ? "\(moving.count) projects" : listed(moving)
        let general = rows.contains { canMove($0) && project(of: $0) == "" }
        return "The notes of \(what) are copied to Graphitree's folder and compared with Claude's. Then two settings in \(moving.count == 1 ? "the" : "each") repo's \(settingsFile) \(settingsDo) Claude's own copies stay until you remove them."
            + whose(moveAll(rows))
            + (general ? " General moves with its own button." : "")
    }

    static func askPutBack(_ row: NotesRow) -> String {
        let file = project(of: row) == "" ? "the personal settings files \(bothFolders)" : "the repo's personal settings file"
        return "The notes are copied back to Claude's folder, and the settings come out of \(file), so Claude reads and saves them there again. The copies kept here go to the Trash."
    }

    /// Why the owner is asked whose they are.
    static func whyUnclaimed(_ row: NotesRow) -> String {
        let who = switch row.holders.count {
        case 0: "The repo these belonged to isn't in its place any more."
        case 1: "The settings of \(row.holders[0]) lead to these notes now."
        default: "The settings of \(named(row.holders)) lead to these notes now."
        }
        let unlisted = !row.isHolderUnlisted ? "" : " \(row.holders[0]) isn't one of your projects in Graphitree, so it can't be picked here. "
            + "Label its main folder in Folders first if that has no label, or press Put Back to return them to Claude there."
        return who + " Until you say whose they are, Graphitree tells no AI tool about them and puts them in no backup."
            + (row.holders.isEmpty ? "" : " Claude Code still reads and saves them there.") + unlisted
    }

    /// `rows` are the page's, for what the project has already.
    static func askGive(_ row: NotesRow, to project: String, among rows: [NotesRow] = []) -> String {
        let others = row.holders.filter { $0 != project }
        let line = others.isEmpty ? "" : " The settings come out of the personal settings file of \(listed(others))."
        let own = switch rows.first(where: { $0.id != row.id && self.project(of: $0) == project })?.state {
        case .kept: " They join the ones that \(project) has here."
        case .withClaude: " The notes that Claude has for \(project) stay there, and it doesn't load them until you move them here too."
        case .moved, .unclaimed, .outside, nil: ""
        }
        let copied = rows.first { if case .kept = $0.state { $0.holders.contains(project) } else { false } }
            .map { " \(project)'s settings lead to \($0.title)'s notes now, as a copy's do, and lead to these after that." } ?? ""
        return "These are \(project)'s notes from now on. AI tools there are told about them, and they go in a backup with the rest of \(ProjectPlaces.mainFolder(of: project))'s." + own + copied + line
    }

    static func copy(_ project: String) -> String { "\(project) has the same settings, as a copy of a repo does, so Claude reads and saves these notes there too." }

    /// A folder in `notes/` that the record doesn't know.
    static func stray(_ folder: String) -> String {
        "Graphitree has no record of notes/\(folder), so no AI tool reads what's in it. A session that was still open when its notes went somewhere else can have saved there."
    }

    static func askTakeLine(_ project: String) -> String {
        "The settings come out of the \(settingsFile) of \(project), so Claude reads and saves that repo's notes in its own folder. The notes kept here stay."
    }

    static func askRemoveCopies(_ row: NotesRow) -> String {
        "Claude's own copies of \(name(row).name)'s notes go to the Trash. The ones kept here stay."
    }

    static func askDelete(_ note: Note) -> String { "“\(note.name)” goes to the Trash, and its line comes out of the index." }
}
