import Foundation

/// Graphitree's folder, and the folder of projects it's in, which paths start from.
struct GraphSource: Sendable {
    let outDirectory: URL
    let rootPath: String
    let scheme: ProjectScheme

    init(outDirectory: URL) {
        self.outDirectory = outDirectory
        rootPath = outDirectory.deletingLastPathComponent().path
        let isRepo = FileManager.default.fileExists(atPath: rootPath + "/.git")
        if isRepo {
            scheme = ProjectScheme(singleRepoName: (rootPath as NSString).lastPathComponent)
        } else {
            let map = FolderFile.load(from: outDirectory).flatMap { $0.folders.isEmpty ? nil : $0 }, groups = ProjectScheme.groups(root: rootPath, map: map)
            scheme = map.map { ProjectScheme(singleRepoName: nil, groups: groups, areas: $0.areasByFolder, projectAreas: $0.areasByProject) } ?? ProjectScheme(singleRepoName: nil, groups: groups)
        }
    }

    /// The same one as it is now: the files can have moved since, and the labels can have changed.
    var current: GraphSource { GraphSource(outDirectory: DataFolder.named(outDirectory.path) ?? outDirectory) }

    /// Where a source file is on disk, or nil if it's gone.
    func existingPath(for path: String) -> String? {
        let full = SourcePath.absolute(path, root: rootPath)
        return FileManager.default.fileExists(atPath: full) ? full : nil
    }
}

/// How paths map to projects. In a single repo, top-level folders like `src` aren't projects.
/// Otherwise a group folder, like `work/`, holds projects, and any other top-level folder is one.
struct ProjectScheme: Sendable, Equatable {
    let singleRepoName: String?
    var groups: Set<String> = SourcePath.defaultGroups
    /// Areas by top-level folder, from the person's labels.
    var areas: [String: FolderArea] = [:]
    /// Areas by project, where Arrange put a project somewhere its main folder doesn't.
    var projectAreas: [String: FolderArea] = [:]

    /// The main folders that hold projects: the ones the person's labels say, or before there are any,
    /// the ones that have repos in them.
    static func groups(root: String, map: FolderMap?) -> Set<String> {
        if let map, !map.folders.isEmpty { return map.groups }
        let detected = FolderScan.detectedGroups(root: root)
        return detected.isEmpty ? SourcePath.defaultGroups : detected
    }

    func project(of path: String) -> String {
        guard let singleRepoName else { return SourcePath.project(of: path, groups: groups) }
        return path.isEmpty ? SourcePath.noProject : singleRepoName
    }

    /// Where a project sits on the map: where Arrange put it, its own or its group's label, or a
    /// group's name when nothing is labelled. Nil means "Other".
    func area(ofProject project: String) -> FolderArea? {
        if let area = projectAreas[project] { return area }
        let top = project.split(separator: "/").first.map(String.init) ?? project
        if let area = areas[top] { return area }
        guard areas.isEmpty, groups.contains(top), project.contains("/") else { return nil }
        return FolderArea(name: top.capitalized, purpose: FolderPurpose.defaults.first { $0.id == top.lowercased() } ?? .other)
    }
}

enum NoiseKind: String, Sendable {
    case generated
    case vendored
}

enum SourcePath {
    static let noProject = "(none)"

    /// Folders whose subfolders are projects, when nothing else says so.
    static let defaultGroups: Set<String> = ["work", "personal"]

    /// `work/foo/src/a.ts` is project `work/foo`; `demo-app/a.md` is project `demo-app`.
    static func project(of path: String, groups: Set<String> = defaultGroups) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard let first = parts.first, !first.isEmpty else { return noProject }
        if groups.contains(String(first)), parts.count > 2 {
            return parts.prefix(2).joined(separator: "/")
        }
        return String(first)
    }

    /// Matches build output and third-party code. Deliberately leaves `components/ui` alone:
    /// those files are copied into a project and are the owner's to edit.
    static func noiseKind(of path: String) -> NoiseKind? {
        // The leading slash lets folder markers match at the very start of a per-repo path.
        let rooted = "/" + path
        let vendored = ["/static/lib/", "/vendor/", "/node_modules/", "/third_party/"]
        if path.hasSuffix(".min.js") || path.hasSuffix(".min.css")
            || vendored.contains(where: rooted.contains) {
            return .vendored
        }
        let generated = ["/generated/", ".gen.", "/dist/", "/build/", "/.next/", "/migrations/"]
        // Bundlers write `*.bundle.js`, which is minified output even without `.min` in its name.
        if path.hasSuffix(".d.ts") || path.hasSuffix(".bundle.js") || generated.contains(where: rooted.contains) {
            return .generated
        }
        return nil
    }

    static func absolute(_ path: String, root: String) -> String {
        path.hasPrefix("/") ? path : root + "/" + path
    }

    /// The folder a noisy file belongs to, or the file itself for one-off matches like `routeTree.gen.ts`.
    static func noiseGroup(of path: String) -> String? {
        guard noiseKind(of: path) != nil else { return nil }
        let rooted = "/" + path
        let folders = ["/static/lib/", "/vendor/", "/node_modules/", "/third_party/", "/generated/", "/dist/", "/build/", "/.next/", "/migrations/"]
        let earliest = folders.compactMap { rooted.range(of: $0) }.min { $0.lowerBound < $1.lowerBound }
        guard let earliest else { return path }
        return String(rooted[rooted.index(after: rooted.startIndex)..<earliest.upperBound])
    }
}
