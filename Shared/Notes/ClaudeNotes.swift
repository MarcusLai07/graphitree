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
        /// Whether the notes are surely the project's: it, or its worktree, is the only place with this name,
        /// and always was as far as anyone knows. When it isn't, some can be another repo's. `fits` tells
        /// what's there now, and `NotesPlaces.waiting` what was there before. Nothing else decides it.
        var isHere = false
        /// The path under the projects folder. One that's gone is as Claude wrote it.
        var path = ""
        /// Other places whose sessions save in this folder too, because Claude gives their paths the same name.
        var others: [String] = []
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
            let fits = fits(rest, root: root, groups: groups), now = fits.path
            guard let path = now ?? following(rest, through: moves).flatMap({ resolve($0, under: root).first }) else {
                let known = projects ?? NotesPlaces.withOwnNotes(ProjectPlaces.list(root: root, groups: groups), root: root)
                projects = known
                return found(.moved(from: rest, suggestion: suggestion(for: rest, among: known)))
            }
            let project = project(of: path, root: root, groups: groups)
            var result = found(groups.contains(project) ? .outside(project) : .project(project), isHere: fits.isSure, path: now ?? rest)
            result.others = fits.others
            return result
        }
    }

    /// The names Claude gives a project's own folder, by its true path and as it's spelled here, without
    /// those that another place has as well.
    static func own(_ project: String, root: String, map: FolderMap?) -> Set<String> {
        let path = root + "/" + project
        return Set([FolderMoves.realPath(path), path].map(folderName)).filter { !isAnothers($0, than: project, root: root, map: map) }
    }

    /// Whether sessions in another place than this project's save in the folder of this name.
    static func isAnothers(_ name: String, than project: String, root: String, map: FolderMap?) -> Bool {
        guard let rest = after(names(of: root), in: name) else { return false }
        let fits = fits(rest, root: root, groups: ProjectScheme.groups(root: root, map: map))
        return !fits.others.isEmpty || fits.owner.map { $0 != project } == true
    }

    /// The place that one of Claude's names stands for, whose it surely is, and the other ones it can be.
    /// Only a project's own path or its worktree's counts, and a folder of projects'. Sessions in a repo's
    /// subfolder save under the repo's name, so what has a subfolder's can be from a repo that's gone. A repo
    /// in another project, or a folder in no git at all, saves by itself, so it can be that one's.
    private static func fits(_ rest: String, root: String, groups: Set<String>) -> (path: String?, isSure: Bool, owner: String?, others: [String]) {
        let found = resolve(rest, under: root).map { (path: $0, owner: project(of: $0, root: root, groups: groups)) }
        let own = found.filter { $0.path == $0.owner && !groups.contains($0.path) }
        let worktrees = found.filter { $0.path != $0.owner && isWorktree(root + "/" + $0.path) }
        let all = own + worktrees + found.filter { groups.contains($0.path) }, first = all.first
        let known = all.isEmpty ? Array(found.prefix(1)) : all
        let inside = found.map(\.path).filter { path in !known.contains { $0.path == path } && savesByItself(path, root: root) }
        let others = all.dropFirst().map(\.owner).filter { $0 != first?.owner } + inside + beside(root, rest)
        // Where a project was whose notes are still here, a folder of another one can have the name by now.
        let owner = first?.owner ?? found.first.flatMap { savesByItself($0.path, root: root) ? $0.owner : nil }
        return (first?.path ?? found.first?.path, first != nil && others.isEmpty, owner, others)
    }

    /// Whether sessions in a folder save under its own name: it's a repo, or there's none above it.
    private static func savesByItself(_ path: String, root: String) -> Bool {
        func isRepo(_ folder: String) -> Bool { FileManager.default.fileExists(atPath: root + "/" + folder + "/.git") }
        if isRepo(path) { return !isWorktree(root + "/" + path) }
        let parts = path.split(separator: "/")
        return !(1..<max(parts.count, 1)).contains { isRepo(parts.prefix($0).joined(separator: "/")) }
    }

    /// Whether a folder that was moved in Graphitree took along another place with this one's name: `a/b`
    /// with the repo `c` in it has what sessions saved for `a/b/c` left where `a-b/c` has its own.
    static func wasAnothers(_ path: String, root: String, moves: [FolderMove]) -> Bool {
        following(folderName(for: path), through: moves).map { resolve($0, under: root).contains { $0 != path && savesByItself($0, root: root) } } ?? false
    }

    private static func isWorktree(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: path + "/.git") && WorkflowServing.mainCheckout(of: path) != nil
    }

    /// Repos beside the projects folder that Claude names as if they were in it: `Code-old/shop` is `old/shop`
    /// in `Code`.
    private static func beside(_ root: String, _ rest: String) -> [String] {
        let folder = (root as NSString).deletingLastPathComponent, start = folderName(for: (root as NSString).lastPathComponent).lowercased() + "-", rest = rest.lowercased()
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted().flatMap { child -> [String] in
            let name = folderName(for: child).lowercased()
            guard name.hasPrefix(start) else { return [] }
            let left = name.dropFirst(start.count), path = folder + "/" + child
            if left == rest { return [path] }
            return rest.hasPrefix(left + "-") ? resolve(String(rest.dropFirst(left.count + 1)), under: path).map { path + "/" + $0 } : []
        }.filter { FileManager.default.fileExists(atPath: $0 + "/.git") }.map(AgentGuide.abbreviate)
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

    /// The folders under `base` that Claude would call `rest`, by their paths from there. Exact names come
    /// first, then longer ones, so `weather-widget` wins over `weather` with `widget` in it. The disk takes
    /// `Shop` and `shop` for one, so both save in the same folder.
    private static func resolve(_ rest: String, under base: String, depth: Int = 0) -> [String] {
        guard depth < 8, !rest.isEmpty else { return [] }
        let rest = rest.lowercased(), named = subfolders(of: base).map { (child: $0, name: folderName(for: $0).lowercased()) }
        return named.filter { $0.name == rest }.map(\.child)
            + named.filter { rest.hasPrefix($0.name + "-") }.sorted { $0.name.count > $1.name.count }.flatMap { candidate in
                resolve(String(rest.dropFirst(candidate.name.count + 1)), under: base + "/" + candidate.child, depth: depth + 1).map { candidate.child + "/" + $0 }
            }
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
