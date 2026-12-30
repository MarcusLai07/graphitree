import Foundation

/// Changes to the workflow and its skills that wait to be reviewed. Repos and AI tools keep what's saved
/// in playbook.json until the person saves these, so a stray click reaches nobody. It's kept in a file
/// of its own beside playbook.json, so closing Workflow or quitting loses nothing.
struct WorkflowDraft: Equatable, Sendable {
    static let fileName = "workflow-draft.json"

    /// Skills that were added, removed or changed.
    struct Skills: Codable, Equatable, Sendable {
        /// What was saved when the first of them was changed.
        let base: [PlaybookSkill]
        /// All of them, as they would be.
        let skills: [PlaybookSkill]

        /// Nil when there's nothing to save.
        init?(from saved: [PlaybookSkill], to skills: [PlaybookSkill], startedFrom base: [PlaybookSkill]) {
            guard skills != saved else { return nil }
            (self.base, self.skills) = (base, skills)
        }
    }

    /// Whether the workflow itself changed. When only skills did, `base` and `workflow` are nil, and
    /// saving leaves the workflow that's there.
    let changesWorkflow: Bool
    /// What was saved when the changes were started, or nil for Graphitree's default.
    let base: Workflow?
    /// What's on screen, or nil to go back to Graphitree's default.
    let workflow: Workflow?
    /// Nil when no skill changed.
    let skills: Skills?

    private init(changesWorkflow: Bool = true, base: Workflow?, workflow: Workflow?, skills: Skills?) {
        self.changesWorkflow = changesWorkflow
        self.base = base
        self.workflow = workflow
        self.skills = skills
    }

    init?(from saved: Workflow?, to workflow: Workflow?, skills: Skills? = nil) { self.init(from: saved, to: workflow, startedFrom: saved, skills: skills) }

    /// Nil when there's nothing to save: `workflow` reads the same as `saved`, and no skill changed.
    /// `base` is what was saved when the changes were started, which may not be what's saved now.
    init?(from saved: Workflow?, to workflow: Workflow?, startedFrom base: Workflow?, skills: Skills? = nil) {
        // One that isn't the default any more stops following it, so going back is a change even
        // when both read the same today. Editing the default and putting it back isn't.
        let goesBack = workflow == nil && saved != nil
        let isChanged = goesBack || !(workflow ?? .standard).reads(as: saved ?? .standard)
        guard isChanged || skills != nil else { return nil }
        self.init(changesWorkflow: isChanged, base: isChanged ? base : nil, workflow: isChanged ? workflow : nil, skills: skills)
    }

    /// What saving it changes, one line each. `saved` and `savedSkills` are what's saved now.
    func changes(from saved: Workflow?, skills savedSkills: [PlaybookSkill] = []) -> [String] {
        workflowChanges(from: saved, skills: savedSkills) + skillChanges(from: savedSkills).map(\.line)
    }

    /// The workflow's part of them. A skill's new name on its stations isn't in it.
    func workflowChanges(from saved: Workflow?, skills savedSkills: [PlaybookSkill]) -> [String] {
        guard changesWorkflow else { return [] }
        let lines = WorkflowDiff.changes(from: renaming(saved, skills: savedSkills) ?? .standard, to: workflow ?? .standard)
        return workflow == nil && saved != nil ? ["Goes back to Graphitree's default workflow"] + lines : lines
    }

    func skillChanges(from saved: [PlaybookSkill]) -> [SkillDiff.Change] { skills.map { SkillDiff.changes(from: saved, to: $0.skills) } ?? [] }

    /// The saved workflow with the skills' new names in it, so that a rename isn't said again for each station.
    /// All at once, since one can take another's old name.
    private func renaming(_ saved: Workflow?, skills savedSkills: [PlaybookSkill]) -> Workflow? {
        guard var workflow = saved, let skills = skills?.skills else { return saved }
        let before = Dictionary(savedSkills.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var names: [String: String] = [:]
        for skill in skills {
            guard let known = before[skill.id], known != skill.name,
                  // Two had one name, and the stations mean the one that kept it.
                  !skills.contains(where: { $0.name == known && before[$0.id] == known }) else { continue }
            names[known] = skill.name
        }
        func renamed(_ list: [String]) -> [String] {
            list.reduce(into: []) { list, name in
                let name = names[name] ?? name
                if !list.contains(name) { list.append(name) }
            }
        }
        for index in workflow.stations.indices { workflow.stations[index].skills = renamed(workflow.stations[index].skills) }
        workflow.always = renamed(workflow.always)
        workflow.team.leadSkill = workflow.team.leadSkill.map { names[$0] ?? $0 }
        return workflow
    }

    /// The Playbook as saving would leave it.
    func applied(to playbook: Playbook) -> Playbook {
        var book = playbook
        if changesWorkflow { book.workflow = workflow }
        if let skills { book.skills = skills.skills }
        return book
    }

    /// What Workflow shows: what's saved, with the changes that wait over it.
    struct Shown: Equatable, Sendable {
        let workflow: Workflow
        /// False while Graphitree's default is followed.
        let isCustom: Bool
        let startedFrom: Workflow?
        let skills: [PlaybookSkill]
        let skillsStartedFrom: [PlaybookSkill]
    }

    /// Only what the person changed is held against what's saved now. The rest follows it, or saving
    /// would put the older one back.
    static func shown(_ waiting: WorkflowDraft?, over saved: Playbook) -> Shown {
        let changed = waiting?.changesWorkflow == true, workflow = changed ? waiting?.workflow : saved.workflow
        return Shown(workflow: workflow ?? .standard, isCustom: workflow != nil, startedFrom: changed ? waiting?.base : saved.workflow,
                     skills: waiting?.skills?.skills ?? saved.skills, skillsStartedFrom: waiting?.skills?.base ?? saved.skills)
    }

    /// The changes on screen once another window kept or saved something: what waits `there` now, except
    /// where the workflow or the skills were changed here since they were last `kept`.
    static func joining(_ mine: WorkflowDraft?, kept: WorkflowDraft?, there: WorkflowDraft?) -> WorkflowDraft? {
        let isSameLine = (mine?.changesWorkflow ?? false) == (kept?.changesWorkflow ?? false) && mine?.workflow == kept?.workflow && mine?.base == kept?.base
        let line = isSameLine ? there : mine, skills = mine?.skills == kept?.skills ? there?.skills : mine?.skills
        guard line?.changesWorkflow == true || skills != nil else { return nil }
        return WorkflowDraft(changesWorkflow: line?.changesWorkflow == true, base: line?.base, workflow: line?.workflow, skills: skills)
    }

    /// Whether what these change was saved again after they were started, by a restore or in another
    /// window. Saving these replaces it.
    func isBehind(_ saved: Workflow?, skills savedSkills: [PlaybookSkill] = []) -> Bool {
        (changesWorkflow && !Self.isSame(base, saved)) || skills.map { $0.base != savedSkills } == true
    }

    /// Whether two saved workflows are the same: both Graphitree's default, or both one that reads the same.
    static func isSame(_ one: Workflow?, _ other: Workflow?) -> Bool {
        (one == nil) == (other == nil) && (one ?? .standard).reads(as: other ?? .standard)
    }

    /// Puts a skill the Playbook's chat wrote with the changes that wait, on top of what they already
    /// say about it.
    static func keepSkill(_ skill: SkillDraft, in directory: URL) throws {
        let book = try PlaybookFile.read(from: directory)
        let waiting = load(from: directory), changed = waiting?.changesWorkflow == true
        let skills = PlaybookChat.writing(skill, into: waiting?.skills?.skills ?? book.skills)
        try keep(WorkflowDraft(from: book.workflow, to: changed ? waiting?.workflow : book.workflow, startedFrom: changed ? waiting?.base : book.workflow,
                               skills: .init(from: book.skills, to: skills, startedFrom: waiting?.skills?.base ?? book.skills)), in: directory)
    }

    // MARK: On disk

    private struct Stored: Codable {
        var version = 1
        var base: Workflow?
        var workflow: Workflow?
        /// Said outright, so a file with something missing isn't read as a reset.
        var goesBackToDefault: Bool
        /// Not in a file from before 0.17, which held nothing but workflows.
        var changesWorkflow: Bool?
        var skills: Skills?
    }

    /// The one that's waiting, or nil when there's none or it can't be read. What's saved may have
    /// changed since, so hold it against that before showing it.
    static func load(from directory: URL) -> WorkflowDraft? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.workflow != nil || stored.goesBackToDefault || (stored.changesWorkflow == false && stored.skills != nil) else { return nil }
        return WorkflowDraft(changesWorkflow: stored.changesWorkflow ?? true, base: stored.base, workflow: stored.workflow, skills: stored.skills)
    }

    /// Whether changes wait that can't be read, which isn't the same as none.
    static func isUnreadable(in directory: URL) -> Bool {
        load(from: directory) == nil && FileManager.default.fileExists(atPath: directory.appendingPathComponent(fileName).path)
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
        let stored = Stored(base: draft.base, workflow: draft.workflow, goesBackToDefault: draft.changesWorkflow && draft.workflow == nil,
                            changesWorkflow: draft.changesWorkflow, skills: draft.skills)
        try encoder.encode(stored).write(to: file, options: .atomic)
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
