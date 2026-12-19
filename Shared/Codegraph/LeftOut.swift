import Foundation

/// What's left out of the index: whole projects, folders of them, and paths inside one. It's one
/// file beside the Playbook, in place of graphify's `.graphifyignore`.
struct LeftOut: Codable, Equatable, Sendable {
    struct Line: Codable, Hashable, Sendable {
        /// From the graph's root, such as `work/shop`, or a folder of projects. `*` is every project.
        var project: String
        /// A `PathGlob` from the project's folder. Empty is the whole project.
        var pattern: String
    }

    var lines: [Line]

    static let fileName = "left-out.json"
    static let everyProject = "*"

    static func load(from folder: URL) -> LeftOut {
        (try? read(folder.appendingPathComponent(fileName))) ?? LeftOut(lines: [])
    }

    func save(to folder: URL) throws {
        let url = folder.appendingPathComponent(Self.fileName)
        // `load` takes a file it can't read for an empty list. Writing that over it would lose
        // decisions nothing can rebuild.
        if FileManager.default.fileExists(atPath: url.path), (try? Self.read(url)) == nil {
            throw PlaybookError(message: "\(Self.fileName) can't be read, so it wasn't changed. Put it right by hand, or move it away.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    private static func read(_ url: URL) throws -> LeftOut {
        try JSONDecoder().decode(LeftOut.self, from: Data(contentsOf: url))
    }

    /// The paths left out inside a project, its own and the ones for every project.
    func patterns(for project: String) -> [String] {
        var seen = Set<String>()
        return lines.filter { [project, Self.everyProject].contains($0.project) && !$0.pattern.isEmpty && seen.insert($0.pattern).inserted }.map(\.pattern)
    }

    /// Tells whether a file, from its project's folder, is in what patterns leave out.
    static func matcher(_ patterns: [String]) -> (String) -> Bool {
        let globs = patterns.map(PathGlob.init)
        return { file in globs.contains { $0.matches(file) } }
    }

    /// Whether the whole project is left out, by itself or with the folder it's in.
    func isLeftOut(_ project: String) -> Bool {
        lines.contains { $0.pattern.isEmpty && ([project, Self.everyProject].contains($0.project) || project.hasPrefix($0.project + "/")) }
    }

    /// Whether a line names exactly this project or folder of projects.
    func names(_ project: String) -> Bool { lines.contains(Self.whole(project)) }

    /// The line that leaves out all of a project, or of a folder of projects.
    static func whole(_ project: String) -> Line { Line(project: project, pattern: "") }
}

// MARK: - Changing it

extension LeftOut {
    /// Something on the map as a line of the list: a project, or a folder or file inside one. The
    /// path is from the graph's root, and a folder's ends in a slash.
    static func line(for path: String, in source: GraphSource) -> Line {
        let project = source.scheme.project(of: path)
        let inside = source.scheme.singleRepoName == nil ? String(path.dropFirst(project.count + 1)) : path
        return Line(project: project, pattern: inside.isEmpty ? "" : "/" + inside)
    }

    /// Adds lines and takes lines away. Gives the projects that have to be read again for it.
    static func change(in source: GraphSource, adding: [Line] = [], removing: [Line] = []) throws -> [String] {
        let before = try now(for: source)
        var after = LeftOut(lines: before.lines.filter { !removing.contains($0) })
        after.lines += unique(adding).filter { !after.lines.contains($0) }
        guard after != before else { return [] }
        let back = removing.filter(\.pattern.isEmpty).map(\.project)
        if let lost = try back.first(where: { try isNobodys($0, in: source.outDirectory) }) {
            throw PlaybookError(message: "Graphitree can't tell which graph \(lost) belongs to. Put it there in Arrange instead, so that what you decided about it goes in the right backup.")
        }
        try after.save(to: source.outDirectory)
        try include(back, in: source.outDirectory)
        return ProjectPlaces(source: source, leftOut: after).projects().filter { after.patterns(for: $0) != before.patterns(for: $0) || before.isLeftOut($0) }
    }

    /// Whether nothing says which of several graphs a project was in when it was left out.
    private static func isNobodys(_ project: String, in folder: URL) throws -> Bool {
        guard let place = FolderFile.load(from: folder)?.placement[project], place.isLeftOut, place.leftOutFrom == nil else { return false }
        return (GraphPlans.load(from: folder)?.count ?? 1) > 1
    }

    /// Arrange keeps what it leaves out with the labels too, where it would go on being left out.
    private static func include(_ projects: [String], in folder: URL) throws {
        guard let saved = FolderFile.load(from: folder) else { return }
        var map = saved
        for index in map.folders.indices where projects.contains(map.folders[index].path) { map.folders[index].isIncluded = true }
        // Each goes back where it was, which its main folder says by itself when it was there.
        for (project, value) in map.placement where value.isLeftOut && projects.contains(project) {
            map.placement[project] = value.leftOutFrom.flatMap { $0 == ProjectPlaces.mainFolder(of: project) ? nil : .area($0) }
        }
        if map != saved { try FolderFile.save(map, to: folder) }
    }

    /// The list once a folder has moved: lines about it, or about what's in it, go with it.
    func moving(_ old: String, to new: String) -> (list: LeftOut, count: Int) {
        var moved = self, count = 0
        for index in lines.indices {
            guard let name = FolderMoves.renamed(lines[index].project, from: old, to: new) else { continue }
            moved.lines[index].project = name
            count += 1
        }
        return (moved, count)
    }

    /// The projects where what's left out is only hidden, on the map and in searches, because the
    /// repo has codegraph settings of its own and Graphitree doesn't change those.
    static func hiddenOnly(_ projects: [String], in source: GraphSource) -> [String] {
        let places = ProjectPlaces(source: source, leftOut: LeftOut(lines: []))
        return projects.filter { ProjectIndex.hasOwnSettings(places.folder(of: $0)) }
    }
}

// MARK: - graphify's list

extension LeftOut {
    /// What's left out now: Graphitree's own list, or graphify's until there is one, so that what
    /// was left out before is never indexed.
    static func now(for source: GraphSource) throws -> LeftOut {
        let own = source.outDirectory.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: own.path) {
            guard let list = try? read(own) else { throw PlaybookError(message: "\(fileName) can't be read, so nothing is indexed until it's put right.") }
            return list
        }
        let ignored = URL(fileURLWithPath: source.rootPath).appendingPathComponent(".graphifyignore")
        guard FileManager.default.fileExists(atPath: ignored.path) else { return LeftOut(lines: []) }
        let text = try String(contentsOf: ignored, encoding: .utf8)
        return reading(graphifyIgnore: text, in: source).list
    }

    /// The lines of graphify's list that bring something back and have no match here.
    static func notCarried(for source: GraphSource) -> [String] {
        let ignored = URL(fileURLWithPath: source.rootPath).appendingPathComponent(".graphifyignore")
        return (try? String(contentsOf: ignored, encoding: .utf8)).map { reading(graphifyIgnore: $0, in: source).dropped } ?? []
    }

    private static func reading(graphifyIgnore text: String, in source: GraphSource) -> (list: LeftOut, dropped: [String]) {
        guard let repo = source.scheme.singleRepoName else { return sorting(graphifyIgnore: text, projects: ProjectPlaces.list(in: source), groups: source.scheme.groups) }
        // There the paths are from the repo, with no project in front.
        let found = sorting(graphifyIgnore: text, projects: [""], groups: [])
        return (LeftOut(lines: found.list.lines.map { Line(project: $0.project.isEmpty ? repo : $0.project, pattern: $0.pattern) }), found.dropped)
    }

    /// The lines of a `.graphifyignore`, which are from the graph's root, as ones about a project.
    /// A line that starts with `!` takes back an earlier one that says the same. Any other `!` line
    /// is dropped, because a `PathGlob` can't say it, so a little more is left out than before.
    /// `groups` are the main folders that hold projects.
    static func reading(graphifyIgnore text: String, projects: [String], groups: Set<String> = []) -> LeftOut {
        sorting(graphifyIgnore: text, projects: projects, groups: groups).list
    }

    private static func sorting(graphifyIgnore text: String, projects: [String], groups: Set<String>) -> (list: LeftOut, dropped: [String]) {
        var lines: [Line] = []
        var dropped: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("!") {
                let back = Self.lines(for: String(line.dropFirst()), projects: projects, groups: groups)
                if !lines.contains(where: back.contains) { dropped.append(line) }
                lines.removeAll { back.contains($0) }
            } else {
                for new in Self.lines(for: line, projects: projects, groups: groups) where !lines.contains(new) { lines.append(new) }
            }
        }
        return (LeftOut(lines: lines), dropped)
    }

    private static func lines(for ignored: String, projects: [String], groups: Set<String>) -> [Line] {
        // graphify needed `[` escaped. A PathGlob takes it as it is.
        let path = ignored.replacingOccurrences(of: "[[]", with: "[")
        var parts = path.split(separator: "/").map(String.init)
        var isFolder = path.hasSuffix("/")
        while parts.last == "**" {
            parts.removeLast()
            isFolder = true
        }
        // `**/dist/` says what `dist/` says.
        let hasAnyDepth = parts.first == "**"
        if hasAnyDepth { parts.removeFirst() }
        guard let last = parts.last else { return [] }
        // Without a slash after it, it can be a file or a folder. Code files have an extension.
        let end = isFolder || (last as NSString).pathExtension.isEmpty ? "/" : ""
        let anywhere = Line(project: everyProject, pattern: (parts.count == 1 && end.isEmpty ? "" : "**/") + parts.joined(separator: "/") + end)

        if hasAnyDepth || (parts.count == 1 && !path.hasPrefix("/")) {
            guard parts.count == 1 else { return [anywhere] }
            // The name can also be a project's, or a folder's of projects.
            let name = PathGlob("/" + last)
            return [anywhere] + unique(projects.compactMap { project in
                let folders = project.split(separator: "/").map(String.init)
                return folders.firstIndex(where: name.matches).map { Line(project: folders[...$0].joined(separator: "/"), pattern: "") }
            })
        }
        let found = unique(projects.compactMap { line(for: parts, end: end, in: $0) })
        if !found.isEmpty { return found }
        // It's in no project that's here. Where it starts says which one it was about, unless it's
        // one of graphify's own presets, such as `static/lib/`, which is meant for any project.
        let isInGroup = groups.contains(parts[0])
        guard path.hasPrefix("/") || isInGroup else { return [anywhere] }
        let project = parts.prefix(isInGroup ? 2 : 1), inside = parts.dropFirst(project.count)
        return [Line(project: project.joined(separator: "/"), pattern: inside.isEmpty ? "" : "/" + inside.joined(separator: "/") + end)]
    }

    /// What a path from the graph's root leaves out of one project, or nil when it isn't about it.
    private static func line(for parts: [String], end: String, in project: String) -> Line? {
        let folders = project.split(separator: "/").map(String.init)
        for (index, folder) in folders.enumerated() {
            guard index < parts.count else { return Line(project: folders[..<index].joined(separator: "/"), pattern: "") }
            if parts[index] == "**" { return Line(project: project, pattern: parts[index...].joined(separator: "/") + end) }
            guard PathGlob("/" + parts[index]).matches(folder) else { return nil }
        }
        let inside = parts[folders.count...]
        return Line(project: project, pattern: inside.isEmpty ? "" : "/" + inside.joined(separator: "/") + end)
    }

    private static func unique(_ lines: [Line]) -> [Line] {
        var seen = Set<Line>()
        return lines.filter { seen.insert($0).inserted }
    }
}
