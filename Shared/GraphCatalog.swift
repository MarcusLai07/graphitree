import Foundation

struct GraphEntry: Identifiable, Hashable, Sendable {
    let name: String
    let outDirectory: URL
    let modifiedAt: Date

    var id: String { outDirectory.path }
}

/// Finds every folder Graphitree maps under a root, the machine-wide one first.
enum GraphCatalog {
    /// Folders the person mapped elsewhere, named after the folder.
    static func mapped(_ roots: [String], excluding known: Set<String>) -> [GraphEntry] {
        roots.compactMap { root in
            guard let out = DataFolder.inside(URL(fileURLWithPath: root, isDirectory: true)), !known.contains(out.standardizedFileURL.path) else { return nil }
            return entry((root as NSString).lastPathComponent, out)
        }
    }

    static func discover(under root: URL, maxDepth: Int = 3) -> [GraphEntry] {
        let fileManager = FileManager.default
        var found: [GraphEntry] = []
        let rootPath = root.standardizedFileURL.path

        func visit(_ directory: URL, depth: Int) {
            guard depth <= maxDepth else { return }
            if let out = DataFolder.inside(directory) {
                let path = directory.standardizedFileURL.path
                found.append(entry(path == rootPath ? "Machine-wide" : String(path.dropFirst(rootPath.count + 1)), out))
            }
            let children = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
            for child in children {
                let name = child.lastPathComponent
                guard (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                      name != "node_modules", !DataFolder.isOwnName(name) else { continue }
                visit(child, depth: depth + 1)
            }
        }

        visit(root, depth: 1)
        return found.sorted {
            if ($0.name == "Machine-wide") != ($1.name == "Machine-wide") { return $0.name == "Machine-wide" }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func entry(_ name: String, _ out: URL) -> GraphEntry {
        // The graph's own date while there is one.
        let dates = ["graph.json", ""].lazy.compactMap { file in
            (try? FileManager.default.attributesOfItem(atPath: out.appendingPathComponent(file).path))?[.modificationDate] as? Date
        }
        return GraphEntry(name: name, outDirectory: out, modifiedAt: dates.first ?? .distantPast)
    }
}
