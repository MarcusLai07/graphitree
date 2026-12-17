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
        guard let repo = source.scheme.singleRepoName else { return sorting(graphifyIgnore: text, projects: ProjectPlaces.list(in: source)) }
        // There the paths are from the repo, with no project in front.
        let found = sorting(graphifyIgnore: text, projects: [""])
        return (LeftOut(lines: found.list.lines.map { Line(project: $0.project.isEmpty ? repo : $0.project, pattern: $0.pattern) }), found.dropped)
    }

    /// The lines of a `.graphifyignore`, which are from the graph's root, as ones about a project.
    /// A line that starts with `!` takes back an earlier one that says the same. Any other `!` line
    /// is dropped, because a `PathGlob` can't say it, so a little more is left out than before.
    static func reading(graphifyIgnore text: String, projects: [String]) -> LeftOut {
        sorting(graphifyIgnore: text, projects: projects).list
    }

    private static func sorting(graphifyIgnore text: String, projects: [String]) -> (list: LeftOut, dropped: [String]) {
        var lines: [Line] = []
        var dropped: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if line.hasPrefix("!") {
                let back = Self.lines(for: String(line.dropFirst()), projects: projects)
                if !lines.contains(where: back.contains) { dropped.append(line) }
                lines.removeAll { back.contains($0) }
            } else {
                for new in Self.lines(for: line, projects: projects) where !lines.contains(new) { lines.append(new) }
            }
        }
        return (LeftOut(lines: lines), dropped)
    }

    private static func lines(for ignored: String, projects: [String]) -> [Line] {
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
        // graphify's own presets have `static/lib/`, meant for any project.
        return path.hasPrefix("/") ? [Line(project: parts.joined(separator: "/"), pattern: "")] : [anywhere]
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
