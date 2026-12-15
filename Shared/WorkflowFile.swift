import Foundation

// A workflow in a folder, to share it or move it to another Mac: `workflow.json` at the top, and
// the skills it uses under `skills/<name>/`. Import reads the same layout, and Add Skills from a
// Folder… finds the skills there, so one person's export is another's import.

enum WorkflowFile {
    static let fileName = "workflow.json"
    /// What Export names the folder it makes.
    static let folderName = "Workflow"
    /// Bigger isn't a workflow.
    static let maxSize = 1_000_000

    struct ReadError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The workflow in `folder`'s `workflow.json`, cleaned up, or nil when it has none.
    static func read(in folder: String) throws -> Workflow? {
        let url = URL(fileURLWithPath: folder).appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard size <= maxSize else { throw ReadError(message: "\(fileName) is too big to be a workflow.") }
        var workflow: Workflow
        do {
            workflow = try JSONDecoder().decode(Workflow.self, from: Data(contentsOf: url))
        } catch {
            throw ReadError(message: "\(fileName) isn't a workflow Graphitree can read.")
        }
        guard !workflow.stations.isEmpty else { throw ReadError(message: "\(fileName) has no stations, so it isn't a Graphitree workflow.") }
        // Skill names become folder names, so only ones a skill can have come in.
        workflow.always = workflow.always.filter(PlaybookSkill.isValidName)
        for index in workflow.stations.indices { workflow.stations[index].skills = workflow.stations[index].skills.filter(PlaybookSkill.isValidName) }
        if let lead = workflow.team.leadSkill, !PlaybookSkill.isValidName(lead) { workflow.team.leadSkill = nil }
        return workflow.cleaned().workflow
    }

    static func data(_ workflow: Workflow) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(workflow)
    }

    /// Hooks in the folder, which import leaves out: they run code on the Mac, so they're
    /// installed by hand or not at all. Relative paths, such as `plugins/core/hooks`.
    static func hooks(in folder: String) -> [String] {
        let manager = FileManager.default
        func children(_ path: String) -> [String] {
            ((try? manager.contentsOfDirectory(atPath: (folder as NSString).appendingPathComponent(path))) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
        let places = ["hooks", ".claude/hooks"] + children("plugins").map { "plugins/\($0)/hooks" } + children(".").map { "\($0)/hooks" }
        var found: [String] = []
        for place in places where !found.contains(place) {
            var isFolder: ObjCBool = false
            if manager.fileExists(atPath: (folder as NSString).appendingPathComponent(place), isDirectory: &isFolder), isFolder.boolValue {
                found.append(place)
            }
        }
        return found
    }

    // MARK: Export

    struct Export: Equatable, Sendable {
        /// The workflow as written: it names only the skills that go with it.
        var workflow: Workflow
        var skills: [PlaybookSkill]
        /// Skills the workflow names that stay behind, with why.
        var leftOut: [String] = []
    }

    /// What exporting the workflow would write. Skills go along when they're in the Playbook, ready,
    /// and for every repo; one for personal repos or named repos stays behind, and so does its name.
    static func export(_ workflow: Workflow, playbook: Playbook) -> Export {
        let byName = Dictionary(playbook.skills.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var skills: [PlaybookSkill] = []
        var leftOut: [String] = []
        for (name, _) in WorkflowServing.uses(workflow) {
            guard let skill = byName[name] else {
                leftOut.append("\(name): it isn't in the Playbook")
                continue
            }
            if skill.drafted || !skill.problems.isEmpty {
                leftOut.append("\(name): it isn't ready")
            } else if skill.reach != .everywhere {
                leftOut.append("\(name): it's only for \(skill.reach == .personal ? "personal repos" : "the repos it names")")
            } else {
                var copy = PlaybookSkill(name: skill.name, description: skill.description, body: skill.body)
                copy.files = skill.files
                skills.append(copy)
            }
        }
        let kept = Set(skills.map(\.name))
        var written = workflow
        written.always = written.always.filter(kept.contains)
        for index in written.stations.indices { written.stations[index].skills = written.stations[index].skills.filter(kept.contains) }
        if let lead = written.team.leadSkill, !kept.contains(lead) { written.team.leadSkill = nil }
        return Export(workflow: written, skills: skills, leftOut: leftOut)
    }

    /// Writes the export into a new folder inside `parent`, never over anything, and returns it.
    static func write(_ export: Export, into parent: URL) throws -> URL {
        let manager = FileManager.default
        var folder = parent.appendingPathComponent(folderName, isDirectory: true)
        var count = 2
        while manager.fileExists(atPath: folder.path) {
            folder = parent.appendingPathComponent("\(folderName) \(count)", isDirectory: true)
            count += 1
        }
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        try data(export.workflow).write(to: folder.appendingPathComponent(fileName), options: .atomic)
        for skill in export.skills {
            let skillFolder = folder.appendingPathComponent("skills/\(skill.name)", isDirectory: true)
            try manager.createDirectory(at: skillFolder, withIntermediateDirectories: true)
            try skill.skillText.write(to: skillFolder.appendingPathComponent(PlaybookSkill.fileName), atomically: true, encoding: .utf8)
            for file in skill.files where PlaybookSkill.isValidFilePath(file.path) {
                let url = skillFolder.appendingPathComponent(file.path)
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.text.write(to: url, atomically: true, encoding: .utf8)
            }
        }
        return folder
    }

    /// What Export did, in words.
    static func summary(_ export: Export, folder: URL) -> String {
        let skills = export.skills.count
        var text = "Exported to \(AgentGuide.abbreviate(folder.path)): \(fileName)"
            + (skills == 0 ? "." : " and \(skills) skill\(skills == 1 ? "" : "s").")
        if !export.leftOut.isEmpty { text += " Left out: " + export.leftOut.joined(separator: "; ") + "." }
        return text
    }
}

// MARK: - Bringing a workflow in

extension WorkflowSkillImport {
    /// Where an incoming workflow and its skills stand against what's here.
    struct Arrival: Equatable, Sendable {
        /// In the Playbook already, word for word.
        var unchanged: [String] = []
        /// In the Playbook with other text.
        var changed: [String] = []
        /// Named by the workflow, but in neither the folder nor the Playbook.
        var missing: [String] = []
    }

    static func arrival(of workflow: Workflow, skills found: [Found], playbook: [PlaybookSkill]) -> Arrival {
        let mine = Dictionary(playbook.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var arrival = Arrival()
        for item in found {
            guard let existing = mine[item.skill.name] else { continue }
            if isSame(existing, item.skill) { arrival.unchanged.append(item.skill.name) } else { arrival.changed.append(item.skill.name) }
        }
        let here = Set(found.map(\.skill.name)).union(mine.keys)
        var named = workflow.always + workflow.stations.flatMap(\.skills)
        if let lead = workflow.team.leadSkill { named.append(lead) }
        for name in named where !here.contains(name) && !arrival.missing.contains(name) { arrival.missing.append(name) }
        return arrival
    }

    /// Whether two skills would be written the same.
    static func isSame(_ one: PlaybookSkill, _ other: PlaybookSkill) -> Bool {
        one.skillText == other.skillText && one.files.sorted { $0.path < $1.path } == other.files.sorted { $0.path < $1.path }
    }

    /// Takes back what an import did to the Playbook's skills: the ones it added go, and the ones it
    /// replaced are as they were in `before`. Skills changed or added since are left as they are.
    static func undo(_ outcome: Outcome, before: [PlaybookSkill], in skills: [PlaybookSkill]) -> [PlaybookSkill] {
        let brought = Dictionary(outcome.playbook.skills.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let old = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let touched = Set(outcome.added + outcome.replaced)
        return skills.compactMap { skill in
            guard let imported = brought[skill.id], touched.contains(imported.name), skill == imported else { return skill }
            return old[skill.id]
        }
    }

    /// What importing a workflow did, in words.
    static func importSummary(_ outcome: Outcome) -> String {
        func count(_ names: [String]) -> String { names.count == 1 ? "1 skill" : "\(names.count) skills" }
        var parts: [String] = []
        if !outcome.added.isEmpty { parts.append("added \(count(outcome.added)) to the Playbook") }
        if !outcome.replaced.isEmpty { parts.append("replaced \(count(outcome.replaced))") }
        return "Imported the workflow" + (parts.isEmpty ? "." : ", " + parts.joined(separator: " and ") + ".")
    }

    /// Where the workflow uses a skill, in words, such as "at Shape and Build", or nil when it doesn't.
    static func uses(of name: String, in workflow: Workflow) -> String? {
        var places: [String] = []
        if workflow.always.contains(name) { places.append("for all work") }
        let stations = workflow.stations.filter { $0.skills.contains(name) }.map(\.name)
        if !stations.isEmpty {
            places.append("at " + (stations.count <= 1 ? stations.joined() : stations.dropLast().joined(separator: ", ") + " and " + stations[stations.count - 1]))
        }
        if workflow.team.leadSkill == name { places.append("for the lead") }
        return places.isEmpty ? nil : places.joined(separator: ", ")
    }
}
