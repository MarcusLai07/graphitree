import Foundation

/// `notes/places.json` in Graphitree's folder: which project's notes each folder beside it holds, and
/// what it takes to put them back.
struct NotesPlaces: Codable, Equatable, Sendable {
    struct Place: Codable, Equatable, Sendable {
        /// Under the projects folder, or empty for the general notes. See also `was`.
        var project: String
        /// Claude's folders the notes came from, by name, each with when they last did. What's saved
        /// there later isn't here yet.
        var cameFrom: [String: Date] = [:]
        /// When they last came from Claude. A note that's changed here after it was changed here.
        var movedAt = Date(timeIntervalSince1970: 0)
        /// Notes changed after it are new to the owner.
        var seenAt = Date(timeIntervalSince1970: 0)
        /// The folders whose settings file Graphitree made, and those where it hid the file from git,
        /// so that putting back undoes only that. See `settingsFolders`.
        var madeSettings: [String] = []
        var excluded: [String] = []
        /// The notes that were changed here since they came. One that Claude saves later at the old
        /// place is kept beside such a note, and never takes its place.
        var edited: [String]?
        /// Set when the notes came from a backup and the repo isn't on this Mac yet. Its line is added
        /// when it is.
        var waitsForRepo: Bool?

        /// The folders whose settings lead here: the project's own, or for the general notes the
        /// projects folder and the home folder. Named the same wherever they are now.
        var settingsFolders: [String] { project.isEmpty ? [Self.own, Self.home] : [Self.own] }
        static let own = "project", home = "home"

        /// The project that had these notes, when they're nobody's until the owner says whose they are.
        /// No folder of that name counts as a project, and none has a label, so no session finds
        /// them and no backup takes them.
        var was: String? { project.hasPrefix(Self.aside) ? String(project.dropFirst(Self.aside.count)) : nil }
        private static let aside = ".aside/"
        mutating func setAside() { if was == nil { project = Self.aside + project } }
        /// The project it is, or was until then.
        var lastProject: String { was ?? project }

        func path(of settingsFolder: String, root: String, home: String) -> String {
            settingsFolder == Self.home ? home : project.isEmpty ? root : root + "/" + project
        }
    }

    static let folderName = "notes", fileName = "places.json"
    /// The folder for notes that belong to no single project.
    static let general = "general"

    var version = 1
    /// By the folder's name in `notes/`.
    var places: [String: Place] = [:]

    // MARK: Where

    static func folder(in data: URL) -> URL { data.appendingPathComponent(folderName, isDirectory: true) }
    static func folder(_ name: String, in data: URL) -> URL { folder(in: data).appendingPathComponent(name, isDirectory: true) }
    static func url(_ data: URL) -> URL { folder(in: data).appendingPathComponent(fileName) }

    /// Makes `notes/`. It has a line of its own in git's exclude file, because Graphitree's folder
    /// isn't hidden where git followed the one before it.
    static func makeFolder(in data: URL) throws {
        let folder = folder(in: data)
        guard !FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try DataFolder.hideFromGit(folder)
    }

    // MARK: The file

    /// Empty when there's none, or when it can't be read (`save` stops then).
    static func load(from data: URL) -> NotesPlaces {
        (try? read(Data(contentsOf: url(data)))) ?? NotesPlaces()
    }

    static func isThere(in data: URL) -> Bool { FileManager.default.fileExists(atPath: url(data).path) }

    /// Whether any notes are kept in a folder of Graphitree's.
    static func hasSome(in data: URL) -> Bool { !load(from: data).places.isEmpty }

    static func read(_ data: Data) throws -> NotesPlaces {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try decoder.decode(NotesPlaces.self, from: data)
    }

    /// Why the record can't be used, or nil.
    static func problem(in data: URL) -> String? {
        do { try stopIfUnreadable(in: data) } catch { return error.localizedDescription }
        return nil
    }

    static func stopIfUnreadable(in data: URL) throws {
        try DataFolder.stopIfUnreadable(fileName, in: folder(in: data), read: read)
    }

    func save(to data: URL) throws {
        try Self.stopIfUnreadable(in: data)
        try Self.makeFolder(in: data)
        try encoded().write(to: Self.url(data), options: .atomic)
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    // MARK: Whose
    //
    // A repo has the notes its settings lead to, and takes that line along wherever it goes. A path
    // says nothing: another repo can be there next, and another main folder can be someone else's.

    /// The record as the folders are now. Only reads: `NotesMover.record` saves it.
    static func current(in data: URL, root: String) -> NotesPlaces { load(from: data).current(in: data, root: root) }

    /// The repo with the line keeps its notes, and one that was renamed in its main folder takes them
    /// along. When another repo has the line in any other way, or a repo with other notes is in its
    /// place, they're nobody's until the owner says.
    func current(in data: URL, root: String) -> NotesPlaces {
        var now = self, unsure: [String] = []
        for (name, place) in places where !place.project.isEmpty {
            if leads(place.lastProject, to: name, root: root, data: data) { now.places[name]!.project = place.lastProject } else { unsure.append(name) }
        }
        guard !unsure.isEmpty else { return now }
        let holders = holders(in: data, root: root), placed = FolderFile.load(from: data)?.placement ?? [:]
        for name in unsure {
            let old = places[name]!.lastProject
            guard let here = holders[name] else {
                // It's gone, or the owner took the line out. Then they're still its, unless a repo with other notes is there.
                if holders.values.contains(where: { $0.contains(old) }) { now.places[name]!.setAside() }
                continue
            }
            func isRenamed(to new: String) -> Bool {
                if old.lowercased() == new.lowercased() { return FolderMoves.realPath(root + "/" + old) == FolderMoves.realPath(root + "/" + new) }
                return ProjectPlaces.mainFolder(of: old) == ProjectPlaces.mainFolder(of: new) && placed[old] == placed[new] && !FileManager.default.fileExists(atPath: root + "/" + old)
            }
            if here.contains(old) {
                now.places[name]!.project = old
            } else if here.count == 1, isRenamed(to: here[0]) {
                now.places[name]!.project = here[0]
            } else {
                now.places[name]!.setAside()
            }
        }
        return now
    }

    /// Whether a project is there, by exactly that name, and its settings lead to these notes. One that's
    /// a link isn't found this way, but `holders` has it.
    private func leads(_ project: String, to name: String, root: String, data: URL) -> Bool {
        let path = root + "/" + project
        // The disk takes `Shop` for `shop`.
        guard FolderMoves.realPath(path).hasSuffix("/" + project) else { return false }
        return NotesSetting.notesFolder(in: path).map { NotesSetting.isSame($0, Self.folder(name, in: data)) } ?? false
    }

    /// Whether a project's settings lead to notes that are nobody's until the owner says.
    func isWaiting(for project: String, root: String, data: URL) -> Bool {
        places.contains { $0.value.was != nil && leads(project, to: $0.key, root: root, data: data) }
    }

    /// The projects whose settings lead to each folder of notes, which is where Claude loads and saves
    /// them. More than one, once a repo was copied.
    func holders(in data: URL, root: String) -> [String: [String]] {
        let names = Dictionary(places.keys.map { (NotesSetting.plain(Self.folder($0, in: data).path), $0) }, uniquingKeysWith: { first, _ in first })
        guard !names.isEmpty else { return [:] }
        return ProjectPlaces.every(root: root, map: FolderFile.load(from: data)).sorted().reduce(into: [:]) { found, project in
            guard let name = NotesSetting.notesFolder(in: root + "/" + project).flatMap({ names[NotesSetting.plain($0)] }),
                  WorkflowServing.mainCheckout(of: root + "/" + project) == nil else { return }
            found[name, default: []].append(project)
        }
    }

    /// Follows a folder moved in Graphitree, with every project in it. Returns how many followed. When a
    /// repo was at the new place before, it's gone, and its notes are nobody's now.
    static func followMove(from old: String, to new: String, root: String, in data: URL) throws -> Int {
        var places = load(from: data), followed = 0
        let before = places, holders = places.holders(in: data, root: root)
        for (name, place) in before.places where !place.project.isEmpty {
            let had = place.lastProject
            if had == old || had.hasPrefix(old + "/") {
                let project = new + had.dropFirst(old.count)
                // Their own repo can have gone somewhere else before, and this be another one.
                guard before.leads(project, to: name, root: root, data: data) || (place.was == nil && holders[name] == nil) else { continue }
                places.places[name]!.project = project
                followed += 1
            } else if had == new || had.hasPrefix(new + "/"), FileManager.default.fileExists(atPath: root + "/" + had), !before.leads(had, to: name, root: root, data: data) {
                places.places[name]!.setAside()
            }
        }
        if places != before { try places.save(to: data) }
        return followed
    }

    // MARK: Claude's folders

    /// When notes last came from one of Claude's folders, whichever project they went to.
    func lastCame(from folder: String) -> Date? { places.values.compactMap { $0.cameFrom[folder] }.max() }

    /// The files in one of Claude's folders that never came here, by their date.
    func new(in folder: ClaudeNotes.Folder) -> [String] {
        guard let last = lastCame(from: folder.name) else { return folder.files }
        return folder.files.filter { ClaudeNotes.isLater(folder.folder.appendingPathComponent($0), than: last) }
    }

    /// What's with Claude and waits for the owner. What's saved in a folder that some came from comes
    /// over by itself, as long as it's still one of that project's.
    func waiting(_ folders: [ClaudeNotes.Folder]) -> [ClaudeNotes.Folder] {
        folders.compactMap { folder in
            guard !places.values.contains(where: { $0.cameFrom[folder.name] != nil && folder.isNow($0.project) }) else { return nil }
            var folder = folder
            folder.files = new(in: folder)
            return folder.files.isEmpty ? nil : folder
        }
    }

    /// Whether one of Claude's folders has only what came here, and went to this place last.
    func isOldCopy(_ folder: ClaudeNotes.Folder, of place: Place) -> Bool {
        place.cameFrom[folder.name].map { $0 == lastCame(from: folder.name) } == true && new(in: folder).isEmpty
    }

    /// Whether a record leads only into its own folder and yours, for one that came from somewhere else.
    static func isSafe(_ name: String, _ place: Place) -> Bool {
        func isPlain(_ part: some StringProtocol) -> Bool { !part.isEmpty && !part.hasPrefix(".") && !part.contains("\0") }
        return isPlain(name) && !name.contains("/") && (place.project.isEmpty || place.project.split(separator: "/", omittingEmptySubsequences: false).allSatisfy(isPlain))
    }

    // MARK: Which folder

    /// The folder that holds a project's notes, or the general ones for an empty project.
    func folder(of project: String) -> String? { places.first { $0.value.project == project }?.key }

    /// The name for a project's new folder: the repo's, with its main folder after it when that's
    /// taken, then a number.
    func newFolder(for project: String) -> String {
        guard !project.isEmpty else { return Self.general }
        // The disk doesn't tell `Shop` from `shop`.
        let taken = Set(places.keys.map { $0.lowercased() } + [Self.general, Self.fileName])
        func isFree(_ name: String) -> Bool { !taken.contains(name.lowercased()) && !name.hasSuffix(Self.partial) }
        let name = (project as NSString).lastPathComponent
        if isFree(name) { return name }
        let longer = name + "-" + ProjectPlaces.mainFolder(of: project)
        if isFree(longer) { return longer }
        return (2...).lazy.map { "\(longer)-\($0)" }.first(where: isFree)!
    }

    /// What a folder is called while it's being filled.
    static let partial = ".partial"
}
