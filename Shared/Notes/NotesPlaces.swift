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
        /// Those of them that the project has left since, by going to another path. Another repo can have
        /// been there meanwhile, so nothing comes over from one by itself again. Nil for a project that
        /// was never anywhere else: only then is what's at its path its own for sure.
        var left: [String]?
        /// When they last came from Claude. A note that's changed here after it was changed here.
        var movedAt = Date(timeIntervalSince1970: 0)
        /// Notes changed after it are new to the owner.
        var seenAt = Date(timeIntervalSince1970: 0)
        /// When they were last cleaned up, or nil when they never were.
        var cleanedAt: Date?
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
        mutating func setAside() { if was == nil { belong(to: Self.aside + project) } }
        /// Every change of whose they are goes through here.
        mutating func belong(to project: String) {
            guard project != self.project else { return }
            self.project = project
            left = left ?? []
            leave(cameFrom.keys)
        }
        /// Another repo can have been in these of Claude's folders. The general ones are nobody else's.
        mutating func leave(_ folders: some Sequence<String>) {
            let all = Set(left ?? []).union(folders)
            guard !project.isEmpty, !all.isEmpty else { return }
            left = all.sorted()
        }
        func hasLeft(_ folder: String) -> Bool { left?.contains { NotesPlaces.isSame($0, folder) } == true }
        /// Whether one of Claude's folders has had notes of this place.
        func knows(_ folder: String) -> Bool { hasLeft(folder) || cameFrom.keys.contains { NotesPlaces.isSame($0, folder) } }
        /// The project it is, or was until then.
        var lastProject: String { was ?? project }

        func path(of settingsFolder: String, root: String, home: String) -> String {
            settingsFolder == Self.home ? home : project.isEmpty ? root : root + "/" + project
        }
    }

    /// A place whose notes went back to Claude or joined another project's. It isn't forgotten, only not in
    /// use: its project gets it again with all it knew, and another one gets neither its name nor the
    /// folders of Claude's that were its. A session that was open then goes on saving in its folder.
    struct Past: Codable, Equatable, Sendable {
        var place: Place
        /// Claude's folders that have its notes now. None when they joined another project's.
        var backIn: [String]
        /// Which repo it was, as `NotesPlaces.repo` says. Without its line in there, that's all that tells it
        /// from another one at the same path. Nil when it wasn't there, and then no repo is it.
        var repo: String?
    }

    static let folderName = "notes", fileName = "places.json"
    /// The folder for notes that belong to no single project.
    static let general = "general"

    var version = 1
    /// By the folder's name in `notes/`.
    var places: [String: Place] = [:]
    /// By the same names. Nil in a record from before 0.17.
    var past: [String: Past]?

    /// The ones that aren't in use.
    var gone: [String: Past] { known.filter { places[$0.key] == nil } }
    /// Without what someone wrote in the file that would lead somewhere else.
    private var known: [String: Past] {
        (past ?? [:]).filter { name, past in Self.isSafe(name, past.place) && past.backIn.allSatisfy { Self.isSafe($0, past.place) } }
    }

    /// A folder by the number the disk gave it, which it keeps when it's renamed or moved. A new one at the
    /// same path gets another number. One that came back from a backup does too, and is asked about.
    static func repo(at path: String) -> String? {
        guard let found = try? FileManager.default.attributesOfItem(atPath: FolderMoves.realPath(path)),
              let number = found[.systemFileNumber] as? Int, let made = found[.creationDate] as? Date else { return nil }
        return "\(number)-\(Int(made.timeIntervalSince1970))"
    }

    /// Whether a project is the one that had a place. Its path says nothing.
    private func isSame(_ past: Past, _ project: String, root: String) -> Bool {
        guard !project.isEmpty, !past.place.project.isEmpty else { return project == past.place.project }
        return past.repo != nil && past.repo == Self.repo(at: root + "/" + project)
    }

    /// The disk takes `-work-Shop` for `-work-shop`.
    static func isSame(_ folder: String, _ other: String) -> Bool { folder.caseInsensitiveCompare(other) == .orderedSame }

    /// One of Claude's folders has a place's notes now, and isn't an old copy of anything that came from it.
    mutating func fill(_ folder: String, from name: String) {
        func emptied(_ place: Place, isIts: Bool) -> Place {
            var place = place
            guard place.cameFrom.removeValue(forKey: folder) != nil, !isIts else { return place }
            place.leave([folder])
            return place
        }
        for (other, place) in places { places[other] = emptied(place, isIts: other == name) }
        for (other, before) in past ?? [:] { past![other]!.place = emptied(before.place, isIts: other == name) }
    }

    /// Takes a place out of use, as `project`'s. `backIn` are Claude's folders that have its notes now.
    mutating func retire(_ name: String, of project: String, backIn: [String], root: String) {
        guard var place = places.removeValue(forKey: name) else { return }
        place.project = project
        place.leave((past?[name]?.backIn ?? []).filter { !backIn.contains($0) })
        // What Graphitree did in the repo is undone.
        (place.movedAt, place.madeSettings, place.excluded, place.edited, place.waitsForRepo) = (Place(project: "").movedAt, [], [], nil, nil)
        past = (past ?? [:]).merging([name: Past(place: place, backIn: backIn, repo: Self.repo(at: root + "/" + project))]) { $1 }
    }

    /// The place to put a project's notes in, under a name from `newFolder`: the one it had, or a new one.
    func place(_ name: String, for project: String, root: String) -> Place {
        if let place = places[name] { return place }
        guard let past = gone[name], isSame(past, project, root: root) else { return Place(project: project) }
        var place = past.place
        guard place.project != project else { return place }
        place.belong(to: project)
        place.leave(past.backIn)
        return place
    }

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

    /// Whether there are notes that an uninstall has to put back, or a record that hides whether there are.
    static func hasToPutBack(in data: URL) -> Bool {
        let record = load(from: data)
        return problem(in: data) != nil || !record.places.isEmpty || record.gone.contains { !$0.value.backIn.isEmpty && !ClaudeNotes.files(in: folder($0.key, in: data)).isEmpty }
    }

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
        let names = names(in: data)
        for (name, place) in places where !place.project.isEmpty {
            if leads(place.lastProject, to: name, names, root: root, data: data) { now.places[name]!.belong(to: place.lastProject) } else { unsure.append(name) }
        }
        guard !unsure.isEmpty else { return now }
        let holders = holders(in: data, root: root), projects = Self.projects(in: data), placed = FolderFile.load(from: data)?.placement ?? [:]
        for name in unsure {
            let old = places[name]!.lastProject
            guard let here = holders[name] else {
                // It's gone, or the owner took the line out. Then they're still its, unless a repo with other notes is there.
                if Self.place(for: root + "/" + old, names, data) != nil { now.places[name]!.setAside() }
                continue
            }
            func isRenamed(to new: String) -> Bool {
                guard projects.contains(new), ProjectPlaces.mainFolder(of: old) == ProjectPlaces.mainFolder(of: new), placed[old] == placed[new] else { return false }
                // It's still there when only the capitals changed.
                return !FileManager.default.fileExists(atPath: root + "/" + old) || FolderMoves.realPath(root + "/" + old) == FolderMoves.realPath(root + "/" + new)
            }
            if here.contains(old) {
                now.places[name]!.belong(to: old)
            } else if here.count == 1, isRenamed(to: here[0]) {
                now.places[name]!.belong(to: here[0])
            } else {
                now.places[name]!.setAside()
            }
        }
        return now
    }

    /// Whether a project is there, by exactly that name, and its settings lead to these notes. One that's
    /// a link isn't found this way, but `holders` has it.
    private func leads(_ project: String, to name: String, _ names: [String: String], root: String, data: URL) -> Bool {
        let path = root + "/" + project
        // The disk takes `Shop` for `shop`.
        guard FolderMoves.realPath(path).hasSuffix("/" + project) else { return false }
        return Self.place(for: path, names, data) == name
    }

    /// The places by their folder's path, as `NotesSetting.plain` writes it.
    private func names(in data: URL) -> [String: String] {
        Dictionary(places.keys.map { (NotesSetting.plain(Self.folder($0, in: data).path), $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The place that a project's settings lead to, whoever's it is.
    func place(ledToBy project: String, root: String, data: URL) -> String? { Self.place(for: root + "/" + project, names(in: data), data) }

    /// The place that a folder's settings lead to, also by where Graphitree's folder was before it moved.
    private static func place(for folder: String, _ names: [String: String], _ data: URL) -> String? {
        guard let line = NotesSetting.notesFolder(in: folder) else { return nil }
        return names[NotesSetting.plain(line)] ?? names.values.first { isLeftBehind(line, $0, data) }
    }

    /// Whether a path is where Graphitree's folder had these notes before it moved: named the same, with
    /// nothing else of Graphitree's there.
    static func isLeftBehind(_ path: String, _ name: String, _ data: URL) -> Bool {
        let folder = URL(fileURLWithPath: path), before = folder.deletingLastPathComponent().deletingLastPathComponent()
        return folder.lastPathComponent == name && Self.folder(name, in: before).path == folder.path && before.lastPathComponent == data.lastPathComponent && !DataFolder.isOne(before)
    }

    /// Every folder that Graphitree takes for a project, worktrees included.
    static func projects(in data: URL) -> [String] { ProjectPlaces.list(in: GraphSource(outDirectory: data)) }

    /// The projects without those whose notes are another's: a worktree's are its repo's, and a link's are
    /// those of the project it leads to.
    static func withOwnNotes(_ projects: [String], root: String) -> [String] {
        let all = Set(projects), base = FolderMoves.realPath(root) + "/"
        return projects.filter { project in
            let path = root + "/" + project, real = FolderMoves.realPath(path)
            let leadsTo = real.hasPrefix(base) ? String(real.dropFirst(base.count)) : project
            return WorkflowServing.mainCheckout(of: path) == nil && (leadsTo == project || !all.contains(leadsTo))
        }
    }

    /// Whether a project is there whose notes are another's.
    static func isAnothers(_ project: String, root: String, data: URL) -> Bool {
        let all = projects(in: data)
        return all.contains(project) && !withOwnNotes(all, root: root).contains(project)
    }

    /// Whether a project's settings lead to notes that are nobody's until the owner says.
    func isWaiting(for project: String, root: String, data: URL) -> Bool {
        let names = names(in: data)
        return places.contains { $0.value.was != nil && leads(project, to: $0.key, names, root: root, data: data) }
    }

    /// The folders whose settings lead to each place, which is where Claude loads and saves its notes.
    /// More than one, once a repo was copied. Some may be no project of Graphitree's.
    func holders(in data: URL, root: String) -> [String: [String]] {
        guard !places.isEmpty else { return [:] }
        let names = names(in: data)
        var found: [String: [String: [String]]] = [:]
        for folder in Self.everyFolder(root: root, data: data) {
            let path = root + "/" + folder
            guard let name = Self.place(for: path, names, data), WorkflowServing.mainCheckout(of: path) == nil else { continue }
            found[name, default: [:]][FolderMoves.realPath(path), default: []].append(folder)
        }
        // A repo with links to it is one: by the name the record has, or else by its own.
        return found.reduce(into: [:]) { holders, entry in
            holders[entry.key] = entry.value.map { path, folders in
                folders.first { $0 == places[entry.key]!.lastProject } ?? folders.first { path.hasSuffix("/" + $0) } ?? folders[0]
            }.sorted()
        }
    }

    /// Every folder a repo can be in: four levels down, and one into a repo. It can be somewhere that
    /// Graphitree looks for no projects, such as an archive or a main folder without a label.
    private static func everyFolder(root: String, data: URL) -> [String] {
        let manager = FileManager.default, groups = GraphSource(outDirectory: data).scheme.groups
        var found: [String] = []
        func look(in folder: String, level: Int) {
            let base = folder.isEmpty ? root : root + "/" + folder
            for name in ((try? manager.contentsOfDirectory(atPath: base)) ?? []).sorted() where !name.hasPrefix(".") && !FolderScan.isReserved(name) {
                let child = folder.isEmpty ? name : folder + "/" + name, path = root + "/" + child
                var isFolder: ObjCBool = false
                guard manager.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else { continue }
                if level == 1, GraphCopies.isOne(URL(fileURLWithPath: path)) { continue }
                found.append(child)
                // A link can lead to anything, so only a main folder that holds projects is followed.
                let isLink = (try? manager.destinationOfSymbolicLink(atPath: path)) != nil
                if level < 4, level == 1 && groups.contains(name) || !isLink && !FolderScan.isRepo(base) { look(in: child, level: level + 1) }
            }
        }
        // The whole home folder is no folder of projects, and looking there asks for permissions.
        guard FolderMoves.realPath(root) != FolderMoves.realPath(NSHomeDirectory()) else { return projects(in: data) }
        look(in: "", level: 1)
        return found
    }

    /// Follows a folder moved in Graphitree, with every project in it. Returns how many followed. When a
    /// repo was at the new place before, it's gone, and its notes are nobody's now.
    static func followMove(from old: String, to new: String, root: String, in data: URL) throws -> Int {
        var places = load(from: data), followed = 0
        let before = places, holders = places.holders(in: data, root: root), names = places.names(in: data)
        for (name, place) in before.places where !place.project.isEmpty {
            let had = place.lastProject
            if had == old || had.hasPrefix(old + "/") {
                let project = new + had.dropFirst(old.count)
                // Their own repo can have gone somewhere else before, and this be another one.
                guard before.leads(project, to: name, names, root: root, data: data) || (place.was == nil && holders[name] == nil) else { continue }
                places.places[name]!.belong(to: project)
                followed += 1
            } else if had == new || had.hasPrefix(new + "/"), FileManager.default.fileExists(atPath: root + "/" + had), !before.leads(had, to: name, names, root: root, data: data) {
                places.places[name]!.setAside()
            }
        }
        if places != before { try places.save(to: data) }
        return followed
    }

    // MARK: Claude's folders

    /// When notes last came from one of Claude's folders, whichever project they went to.
    func lastCame(from folder: String) -> Date? { (Array(places.values) + gone.values.map(\.place)).compactMap { $0.cameFrom[folder] }.max() }

    /// The files in one of Claude's folders that never came here, by their date.
    func new(in folder: ClaudeNotes.Folder) -> [String] {
        guard let last = lastCame(from: folder.name) else { return folder.files }
        return folder.files.filter { ClaudeNotes.isLater(folder.folder.appendingPathComponent($0), than: last) }
    }

    /// What's with Claude and waits for the owner. What's saved in a folder that some came from comes
    /// over by itself, as long as it's still surely that project's and always was. `moves` are the ones
    /// made in Graphitree: what's surely a project's by its path can be another's that was there before.
    func waiting(_ folders: [ClaudeNotes.Folder], root: String, moves: [FolderMove]) -> [ClaudeNotes.Folder] {
        folders.compactMap { folder in
            let now = places.values.first { folder.isNow($0.project) }
            guard now?.hasLeft(folder.name) == true || now?.cameFrom[folder.name] == nil else { return nil }
            var folder = folder
            folder.files = new(in: folder)
            if now?.left != nil { folder.isHere = false }
            if case .project(let project) = folder.place, wasAnothers(folder.name, at: folder.path, than: project, root: root, moves: moves) { folder.isHere = false }
            return folder.files.isEmpty ? nil : folder
        }
    }

    /// Whether another project has been at the path of one of Claude's folders, or at one of the same name.
    func wasAnothers(_ name: String, at path: String, than project: String, root: String, moves: [FolderMove]) -> Bool {
        places.values.contains { $0.project != project && $0.knows(name) }
            || isBack(name, than: project, root: root)
            || known.contains { folder, past in past.place.knows(name) && (!isSame(past, project, root: root) || places[folder] == nil && past.place.hasLeft(name)) }
            || moves.contains { ClaudeNotes.folderName(for: path) == ClaudeNotes.folderName(for: $0.from) || path.hasPrefix($0.from + "/") }
            || ClaudeNotes.wasAnothers(path, root: root, moves: moves)
    }

    /// Whether one of Claude's folders got the notes of another project that was put back. What a session of
    /// that one still saves here goes there too.
    func isBack(_ name: String, than project: String, root: String) -> Bool {
        known.values.contains { past in past.backIn.contains { Self.isSame($0, name) } && !isSame(past, project, root: root) }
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
    /// taken, then a number. One that was put back gets its own again, and no other project does, because a
    /// session can still save in there.
    func newFolder(for project: String, root: String) -> String {
        guard !project.isEmpty else { return Self.general }
        if let own = gone.filter({ !$0.value.backIn.isEmpty && isSame($0.value, project, root: root) }).keys.min() { return own }
        // The disk doesn't tell `Shop` from `shop`.
        let taken = Set((Array(places.keys) + gone.keys).map { $0.lowercased() } + [Self.general, Self.fileName])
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
