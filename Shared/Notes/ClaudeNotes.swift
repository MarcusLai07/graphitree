import Foundation

/// The notes Claude Code keeps by itself, in `~/.claude/projects/<folder>/memory`, and which project
/// each folder of them belongs to. Only reads. `NotesMover` moves them.
enum ClaudeNotes {
    enum Place: Equatable, Sendable {
        /// By its path under the projects folder.
        case project(String)
        /// From sessions started in the home folder or the projects folder itself.
        case general
        /// From a folder that isn't there any more, as Claude wrote it after the projects folder.
        /// `suggestion` is a project of the same name, or empty.
        case moved(from: String, suggestion: String)
        /// From a folder that isn't a project of yours, which keeps its notes with Claude.
        case outside(String)
    }

    struct Folder: Equatable, Sendable {
        /// Under `~/.claude/projects`: the path its sessions ran in, as `folderName` writes it.
        let name: String
        /// Where the notes are.
        let folder: URL
        let place: Place
        /// Whether the path is the project's, and always was as far as anyone knows. When it isn't, the
        /// notes can be another repo's that was there.
        var isHere = false
        /// The path under the projects folder. One that's gone is as Claude wrote it.
        var path = ""
        /// Every file in it, by its path from there, the index included.
        var files: [String]

        /// The notes among them.
        var notes: [String] { files.filter(Note.isNote) }

        /// Whether sessions in this project save here now. An empty one is the general notes.
        func isNow(_ project: String) -> Bool { isHere && place == (project.isEmpty ? .general : .project(project)) }
    }

    static func projectsFolder(home: String) -> URL { URL(fileURLWithPath: home).appendingPathComponent(".claude/projects", isDirectory: true) }

    /// How Claude Code names the folder of a path: everything but a plain letter or digit becomes
    /// `-`. So `/` and `-` look the same, and `/.claude` becomes `--claude`.
    static func folderName(for path: String) -> String {
        String(path.utf16.map { unit -> Character in
            let isPlain = (97...122).contains(unit) || (65...90).contains(unit) || (48...57).contains(unit)
            return isPlain ? Character(UnicodeScalar(UInt8(unit))) : "-"
        })
    }

    /// Every folder of notes, by where its sessions ran. `moves` are the ones made in Graphitree.
    static func folders(root: String, home: String, map: FolderMap?, moves: [FolderMove] = []) -> [Folder] {
        let base = projectsFolder(home: home)
        let rootNames = names(of: root), homeNames = names(of: home)
        let groups = ProjectScheme.groups(root: root, map: map)
        var projects: [String]?
        return subfolders(of: base.path).compactMap { name in
            let folder = base.appendingPathComponent(name).appendingPathComponent("memory", isDirectory: true)
            let files = files(in: folder)
            // An index can hold words of its own, without any notes.
            guard !files.isEmpty, files != [NotesIndex.fileName] || !NotesIndex.read(in: folder).text.allSatisfy(\.isWhitespace) else { return nil }
            func found(_ place: Place, isHere: Bool = false, path: String = "") -> Folder { Folder(name: name, folder: folder, place: place, isHere: isHere, path: path, files: files) }
            if rootNames.contains(name) || homeNames.contains(name) { return found(.general, isHere: true) }
            guard let rest = after(rootNames, in: name) else {
                return found(.outside(after(homeNames, in: name).map { "~/" + $0 } ?? name))
            }
            let now = resolve(rest, under: root)
            guard let path = now ?? following(rest, through: moves).flatMap({ resolve($0, under: root) }) else {
                let known = projects ?? ProjectPlaces.list(root: root, groups: groups).filter { WorkflowServing.mainCheckout(of: root + "/" + $0) == nil }
                projects = known
                return found(.moved(from: rest, suggestion: suggestion(for: rest, among: known)))
            }
            let project = project(of: path, root: root, groups: groups)
            return found(groups.contains(project) ? .outside(project) : .project(project), isHere: now != nil, path: now ?? rest)
        }
    }

    /// Every file in a folder, by its path from there, in order.
    static func files(in folder: URL) -> [String] {
        let base = folder.resolvingSymlinksInPath().path
        return (FileManager.default.enumerator(atPath: base)?.compactMap { $0 as? String } ?? []).filter { path in
            var isFolder: ObjCBool = false
            let isThere = FileManager.default.fileExists(atPath: base + "/" + path, isDirectory: &isFolder)
            return (path as NSString).lastPathComponent != ".DS_Store" && !(isThere && isFolder.boolValue)
        }.sorted()
    }

    static func isLater(_ file: URL, than date: Date) -> Bool {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date).map { $0 > date } ?? false
    }

    /// Claude goes by the true path, and the one saved here can lead through a link.
    private static func names(of path: String) -> [String] {
        let plain = URL(fileURLWithPath: path).standardizedFileURL.path
        return Array(Set([plain, FolderMoves.realPath(plain)].map(folderName)))
    }

    private static func after(_ starts: [String], in name: String) -> String? {
        starts.first { name.hasPrefix($0 + "-") }.map { String(name.dropFirst($0.count + 1)) }
    }

    /// The project a folder is in: sessions in `work/shop/docs`, or in a worktree wherever it is,
    /// count as `work/shop`.
    private static func project(of path: String, root: String, groups: Set<String>) -> String {
        var path = path
        let real = FolderMoves.realPath(root)
        if let main = WorkflowServing.mainCheckout(of: root + "/" + path), let base = [root, real].first(where: { main.hasPrefix($0 + "/") }) {
            path = String(main.dropFirst(base.count + 1))
        }
        let visible = path.split(separator: "/").prefix { !$0.hasPrefix(".") }.joined(separator: "/")
        return SourcePath.project(of: visible + "/_", groups: groups)
    }

    /// The folder under `base` that Claude would call `rest`, by its path from there. Exact names come
    /// first, then longer ones, so `weather-widget` wins over `weather` with `widget` in it.
    private static func resolve(_ rest: String, under base: String, depth: Int = 0) -> String? {
        guard depth < 8, !rest.isEmpty else { return nil }
        let named = subfolders(of: base).map { (child: $0, name: folderName(for: $0)) }
        if let exact = named.first(where: { $0.name == rest }) { return exact.child }
        for candidate in named.filter({ rest.hasPrefix($0.name + "-") }).sorted(by: { $0.name.count > $1.name.count }) {
            if let found = resolve(String(rest.dropFirst(candidate.name.count + 1)), under: base + "/" + candidate.child, depth: depth + 1) {
                return candidate.child + "/" + found
            }
        }
        return nil
    }

    /// A project whose folder's name is in the old place, so `work/shop` for `old-shop`. The longest
    /// name wins. When two projects share it there's no telling which it was, so neither is offered.
    private static func suggestion(for old: String, among projects: [String]) -> String {
        let padded = "-" + old + "-"
        let matches = projects.map { (project: $0, name: folderName(for: ($0 as NSString).lastPathComponent)) }.filter { padded.contains("-" + $0.name + "-") }
        let longest = matches.map(\.name.count).max() ?? 0, best = matches.filter { $0.name.count == longest }
        return best.count == 1 ? best[0].project : ""
    }

    /// An old place after the moves made since, oldest first, or nil when none touched it.
    private static func following(_ place: String, through moves: [FolderMove]) -> String? {
        var current = place, moved = false
        for move in moves.sorted(by: { $0.at < $1.at }) {
            let from = folderName(for: move.from)
            guard current == from || current.hasPrefix(from + "-") else { continue }
            current = folderName(for: move.to) + current.dropFirst(from.count)
            moved = true
        }
        return moved ? current : nil
    }

    /// Hidden ones too, because sessions can run in `.claude/worktrees`.
    private static func subfolders(of base: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []).filter { child in
            var isFolder: ObjCBool = false
            return FileManager.default.fileExists(atPath: base + "/" + child, isDirectory: &isFolder) && isFolder.boolValue
        }.sorted()
    }
}
