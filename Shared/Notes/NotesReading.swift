import Foundation

/// Which of the notes kept here a session may see from where it runs, and the ones its words are in.
/// Another project's notes show only when the owner has said that the two belong together: they're in
/// the same separate graph, and a work or client folder's stay inside that folder.
struct NotesReading {
    struct Found {
        /// Empty for the general notes.
        let project: String
        let note: Note
        /// Whether it's likely about the words, and doesn't only have one of them somewhere.
        let isLikely: Bool
    }

    let record: NotesPlaces
    private let data: URL, root: String, home: String
    private let projects: ProjectPlaces
    private let map: FolderMap
    private let owners: DecisionOwners

    init(source: GraphSource, home: String) throws {
        data = source.outDirectory
        root = source.rootPath
        self.home = home
        try NotesPlaces.stopIfUnreadable(in: data)
        // Without what the owner said, nobody can tell whose notes these are.
        try GraphPlans.stopIfUnreadable(in: data)
        try FolderFile.stopIfUnreadable(in: data)
        record = NotesPlaces.current(in: data, root: root)
        projects = ProjectPlaces(source: source, leftOut: try LeftOut.now(for: source))
        let saved = FolderFile.load(from: data)
        map = saved ?? FolderMap()
        owners = DecisionOwners(arrangement: projects.arrangement, map: saved, plans: GraphPlans.load(from: data))
    }

    /// The project a folder is in, also from a worktree of it. Empty for the home folder and the
    /// projects folder, which have the general notes, and nil for a folder that's neither.
    func own(at cwd: String) -> String? {
        if let project = projects.project(around: cwd) { return project }
        return [root, home].contains { FolderMoves.realPath($0) == FolderMoves.realPath(cwd) } ? "" : nil
    }

    /// The folders of the notes a session there may see, its own first.
    func visible(at cwd: String, all: Bool) -> [String] {
        guard let own = own(at: cwd) else { return [] }
        let mine = record.folder(of: own).map { [$0] } ?? []
        guard all, !own.isEmpty, let here = standing(own) else { return mine }
        let others = record.places.filter { !$0.value.project.isEmpty && $0.value.project != own && isOpen($0.value.project, to: here) }
        return mine + others.sorted { $0.value.project < $1.value.project }.map(\.key)
    }

    // MARK: Whose

    /// What the owner has said about a project: its graph, its main folder and the one they put it in.
    private struct Standing { let graph: String?, main: String, area: String }

    /// Nil when they haven't said, or left it out.
    private func standing(_ project: String) -> Standing? {
        let main = ProjectPlaces.mainFolder(of: project), area = map.placement[project]?.areaID ?? main
        guard !projects.isLeftOut(project), purpose(area) != nil else { return nil }
        // With one graph, everything that has a label is in it.
        guard owners.isSplit else { return Standing(graph: nil, main: main, area: area) }
        return owners.graph(ofProject: project).map { Standing(graph: $0, main: main, area: area) }
    }

    private func isOpen(_ project: String, to here: Standing) -> Bool {
        guard let there = standing(project), there.graph == here.graph else { return false }
        // A folder nobody labelled can be anyone's.
        func isShared(_ folder: String) -> Bool { purpose(folder)?.isShared != false }
        return (!isShared(there.main) || there.main == here.main) && (!isShared(there.area) || there.area == here.area)
    }

    private func purpose(_ folder: String) -> FolderPurpose? {
        map.label(folder)?.purpose ?? map.arrangedAreas.first { $0.id == folder }?.purpose
    }

    // MARK: Finding

    func notes(in place: String) -> [Note] { Note.all(in: NotesPlaces.folder(place, in: data)) }

    /// The notes that the words are in, best first. A word counts for more when few notes have it, and
    /// when it's in the name or the line that says what the note is about.
    func find(_ words: String, in places: [String], limit: Int = 3) -> [Found] {
        let words = GraphIndex.words(of: words).map(Self.stem)
        let notes = places.flatMap { place in self.notes(in: place).map { (project: record.places[place]?.project ?? "", note: $0) } }
        guard !words.isEmpty, !notes.isEmpty else { return [] }
        let counts = notes.map { _, note in
            words.map { (title: Self.count($0, in: note.name + " " + note.about), text: Self.count($0, in: note.text)) }
        }
        let weights = words.indices.map { word in
            log(1 + Double(notes.count) / Double(1 + counts.filter { $0[word].title + $0[word].text > 0 }.count))
        }
        let scored = zip(notes, counts).compactMap { entry, counts -> (score: Double, found: Found)? in
            let hits = counts.filter { $0.title + $0.text > 0 }
            guard !hits.isEmpty else { return nil }
            let sum = zip(weights, counts).reduce(0) { $0 + $1.0 * Double(($1.1.title > 0 ? 2 : 0) + min($1.1.text, 2)) }
            let length = (entry.note.name + " " + entry.note.about + " " + entry.note.text).split(whereSeparator: \.isWhitespace).count
            return (sum / Double(max(length, 1)).squareRoot(), Found(project: entry.project, note: entry.note, isLikely: hits.count > 1 || hits.contains { $0.title > 0 }))
        }
        return scored.sorted { ($1.score, $0.found.note.file.path) < ($0.score, $1.found.note.file.path) }.prefix(limit).map(\.found)
    }

    /// `price` for `prices`, which is also at the start of both.
    private static func stem(_ word: String) -> String { word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word }

    /// How often a word starts with these letters.
    private static func count(_ word: String, in text: String) -> Int {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.filter { $0.hasPrefix(word) }.count
    }
}
