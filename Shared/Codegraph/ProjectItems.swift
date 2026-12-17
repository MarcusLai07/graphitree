import Foundation

/// What one project's index holds, in Graphitree's terms: the files codegraph read, the things in
/// them, and the links between those things.
struct ProjectItems: Equatable, Sendable {
    /// A function, type, route or file.
    struct Item: Equatable, Sendable {
        var id: String
        var label: String
        var kind: String
        /// From the project's folder, such as `src/cart/cart.ts`.
        var file: String
        var line: Int
        /// codegraph takes the file for one a tool wrote.
        var isGenerated: Bool
    }

    struct Link: Equatable, Sendable {
        var source: String
        var target: String
        /// codegraph's word for it, such as `calls` or `imports`.
        var relation: String
        var line: Int?
    }

    /// From the graph's root, such as `work/shop`.
    var project: String
    var files: [String]
    var items: [Item]
    var links: [Link]

    /// How cleanup decisions remember an item. codegraph's own ids change when code moves down a
    /// file, so this uses names only. Items that share all of them are numbered from 1, with how many
    /// there are: when one goes or comes, a decision about another is one to make again, and never
    /// comes to be about the wrong one.
    static func id(project: String, file: String, kind: String, name: String, copy: Int = 1, of count: Int = 1) -> String {
        let id = [project, file, kind, name].joined(separator: "|")
        return count > 1 ? "\(id)|\(copy)/\(count)" : id
    }

    /// Less what's in files these left-out patterns match. codegraph leaves them out by itself,
    /// except where it can't be told: in a repo with settings of its own, or one that can't be written.
    func leavingOut(_ patterns: [String]) -> ProjectItems {
        guard !patterns.isEmpty else { return self }
        let isOut = LeftOut.matcher(patterns)
        var kept = self
        kept.files.removeAll(where: isOut)
        kept.items.removeAll { isOut($0.file) }
        let ids = Set(kept.items.map(\.id))
        kept.links.removeAll { !ids.contains($0.source) || !ids.contains($0.target) }
        return kept
    }
}
