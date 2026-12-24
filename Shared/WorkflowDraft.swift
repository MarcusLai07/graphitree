import Foundation

/// Changes to the workflow that wait to be reviewed. Repos and AI tools keep the saved workflow in
/// playbook.json until the person saves these, so a stray click reaches nobody. It's kept in a file
/// of its own beside playbook.json, so closing Workflow or quitting loses nothing.
struct WorkflowDraft: Equatable, Sendable {
    static let fileName = "workflow-draft.json"

    /// What was saved when the changes were started, or nil for Graphitree's default.
    let base: Workflow?
    /// What's on screen, or nil to go back to Graphitree's default.
    let workflow: Workflow?

    private init(base: Workflow?, workflow: Workflow?) {
        self.base = base
        self.workflow = workflow
    }

    init?(from saved: Workflow?, to workflow: Workflow?) { self.init(from: saved, to: workflow, startedFrom: saved) }

    /// Nil when there's nothing to save: `workflow` reads the same as `saved`. `base` is what was
    /// saved when the changes were started, which may not be what's saved now.
    init?(from saved: Workflow?, to workflow: Workflow?, startedFrom base: Workflow?) {
        // One that isn't the default any more stops following it, so going back is a change even
        // when both read the same today. Editing the default and putting it back isn't.
        let goesBack = workflow == nil && saved != nil
        guard goesBack || !(workflow ?? .standard).reads(as: saved ?? .standard) else { return nil }
        self.init(base: base, workflow: workflow)
    }

    /// What saving it changes, one line each. `saved` is what's saved now.
    func changes(from saved: Workflow?) -> [String] {
        (workflow == nil && saved != nil ? ["Goes back to Graphitree's default workflow"] : [])
            + WorkflowDiff.changes(from: saved ?? .standard, to: workflow ?? .standard)
    }

    /// Whether another workflow was saved after these changes were started, by a restore or in
    /// another window. Saving these replaces it.
    func isBehind(_ saved: Workflow?) -> Bool {
        !Self.isSame(base, saved)
    }

    /// Whether two saved workflows are the same: both Graphitree's default, or both one that reads the same.
    static func isSame(_ one: Workflow?, _ other: Workflow?) -> Bool {
        (one == nil) == (other == nil) && (one ?? .standard).reads(as: other ?? .standard)
    }

    /// Follows a skill's new name, by the same rules as the saved workflow (`Playbook.carrySkillRename`).
    static func carrySkillRename(of id: UUID, from known: String, in playbook: Playbook, directory: URL) {
        guard let draft = load(from: directory) else { return }
        func renamed(_ workflow: Workflow?) -> Workflow? {
            var book = playbook
            book.workflow = workflow
            book.carrySkillRename(of: id, from: known)
            return book.workflow
        }
        try? keep(WorkflowDraft(base: renamed(draft.base), workflow: renamed(draft.workflow)), in: directory)
    }

    // MARK: On disk

    private struct Stored: Codable {
        var version = 1
        var base: Workflow?
        var workflow: Workflow?
        /// Said outright, so a file with something missing isn't read as a reset.
        var goesBackToDefault: Bool
    }

    /// The one that's waiting, or nil when there's none or it can't be read. What's saved may have
    /// changed since, so hold it against that before showing it.
    static func load(from directory: URL) -> WorkflowDraft? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.workflow != nil || stored.goesBackToDefault else { return nil }
        return WorkflowDraft(base: stored.base, workflow: stored.workflow)
    }

    /// Takes the file away, unless what waits there isn't `mine`: another window put it there.
    static func clear(_ mine: WorkflowDraft?, in directory: URL) throws {
        if let there = load(from: directory), there != mine { return }
        try keep(nil, in: directory)
    }

    /// Writes it, or takes the file away when nothing waits.
    static func keep(_ draft: WorkflowDraft?, in directory: URL) throws {
        try DataFolder.stopIfUnreadable(fileName, in: directory) { try JSONDecoder().decode(Stored.self, from: $0) }
        let file = directory.appendingPathComponent(fileName)
        guard let draft else {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(Stored(base: draft.base, workflow: draft.workflow, goesBackToDefault: draft.workflow == nil)).write(to: file, options: .atomic)
    }
}

extension Workflow {
    /// Whether both say the same. The ids of steps, ways in, paths back and routes only tell lists
    /// on screen apart, so they don't count.
    func reads(as other: Workflow) -> Bool { withoutListIDs == other.withoutListIDs }

    private var withoutListIDs: Workflow {
        var plain = self
        for station in plain.stations.indices {
            for step in plain.stations[station].steps.indices { plain.stations[station].steps[step].id = "" }
        }
        for index in plain.entries.indices { plain.entries[index].id = "" }
        for index in plain.returns.indices { plain.returns[index].id = "" }
        for index in plain.routes.indices { plain.routes[index].id = "" }
        return plain
    }
}
