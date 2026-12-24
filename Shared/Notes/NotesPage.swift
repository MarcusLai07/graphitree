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
        /// With Claude, from a folder that isn't a project. They stay there.
        case outside
    }

    let id: String
    /// The project's path, `General`, or the place they came from.
    let title: String
    let state: State
    let count: Int
    /// When the last of them changed.
    let changed: Date?
    /// Claude's folders that would move with it. A project that's kept can have some too, from
    /// another place that turned out to be its.
    let sources: [ClaudeNotes.Folder]
    /// How long the index is, for a project that's kept.
    var indexLines = 0
    var isIndexNearLimit = false
    /// How many the owner hasn't seen.
    var new = 0
    /// How many the index has no line for, so that Claude doesn't know of them.
    var unlisted = 0
    /// Whether what it was moved from is still with Claude.
    var hasOldCopies = false
    /// Why it can't move, or what's wrong with where it's kept.
    var problem: String?
}

/// What the Notes page shows, and its words.
enum NotesPage {
    static let generalTitle = "General"

    /// Every line, in the order they're shown: the projects, the general notes, then those from
    /// folders that moved, then the ones that stay. `problem` says what's wrong with a project's
    /// settings file, by its path under the projects folder.
    static func rows(places: NotesPlaces, folders: [ClaudeNotes.Folder], data: URL, problem: (String) -> String? = { _ in nil }) -> [NotesRow] {
        let known = Set(places.places.values.flatMap(\.cameFrom))
        let waiting = folders.filter { !known.contains($0.name) }
        func title(_ project: String) -> String { project.isEmpty ? generalTitle : project }
        func project(of folder: ClaudeNotes.Folder) -> String? {
            switch folder.place {
            case .project(let project): return project
            case .general: return ""
            case .moved, .outside: return nil
            }
        }
        func changed(_ folders: [ClaudeNotes.Folder]) -> Date? {
            folders.flatMap { folder in folder.notes.map { folder.folder.appendingPathComponent($0) } }
                .compactMap { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }.max()
        }
        func count(_ folders: [ClaudeNotes.Folder]) -> Int { folders.reduce(0) { $0 + $1.notes.count } }

        var rows = places.places.map { name, place -> NotesRow in
            let folder = NotesPlaces.folder(name, in: data), notes = Note.all(in: folder), index = NotesIndex.read(in: folder)
            return NotesRow(
                id: "kept:" + name, title: title(place.project), state: .kept(name), count: notes.count, changed: notes.first?.changed,
                sources: waiting.filter { project(of: $0) == place.project }, indexLines: index.lines.count, isIndexNearLimit: index.isNearLimit,
                new: notes.filter { $0.changed > place.seenAt }.count,
                unlisted: notes.filter { !index.notes.contains($0.file.lastPathComponent) }.count,
                hasOldCopies: folders.contains { place.cameFrom.contains($0.name) }, problem: problem(place.project)
            )
        }
        for (project, folders) in Dictionary(grouping: waiting.filter { project(of: $0) != nil }, by: { project(of: $0)! }) where places.folder(of: project) == nil {
            rows.append(NotesRow(id: "claude:" + project, title: title(project), state: .withClaude(project), count: count(folders), changed: changed(folders), sources: folders, problem: problem(project)))
        }
        rows.sort { ($0.title == generalTitle ? 1 : 0, $0.title.lowercased()) < ($1.title == generalTitle ? 1 : 0, $1.title.lowercased()) }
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
