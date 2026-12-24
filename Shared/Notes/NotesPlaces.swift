import Foundation

/// `notes/places.json` in Graphitree's folder: which project's notes each folder beside it holds, and
/// what it takes to put them back.
struct NotesPlaces: Codable, Equatable, Sendable {
    struct Place: Codable, Equatable, Sendable {
        /// Under the projects folder, or empty for the general notes.
        var project: String
        /// Claude's folders the notes were moved from, by name. Notes saved there later are brought
        /// over, and Put Back copies them there.
        var cameFrom: [String] = []
        /// When they last came from Claude. What Claude saved after it is still to be brought over.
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

    /// Follows a folder moved in Graphitree, with every project in it. Returns how many followed. Notes
    /// of a repo that was there before and is gone keep a place of their own.
    static func followMove(from old: String, to new: String, in data: URL) throws -> Int {
        var places = load(from: data)
        let moving = places.places.filter { $0.value.project == old || $0.value.project.hasPrefix(old + "/") }
        guard !moving.isEmpty else { return 0 }
        for (name, place) in moving {
            let project = new + place.project.dropFirst(old.count)
            if let gone = places.folder(of: project), moving[gone] == nil {
                var name = project + "-old"
                while places.folder(of: name) != nil { name += "-old" }
                places.places[gone]!.project = name
            }
            places.places[name]!.project = project
        }
        try places.save(to: data)
        return moving.count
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
