import Foundation

// Bringing finished skills into the Playbook, each on the station that uses it. The skills prompts
// run in the person's AI tool and leave skills in a folder; Workflow's Add Skills from a Folder…
// reads them here, the person checks each one and picks its station, and only then are they added.
// From the Playbook they're served to every repo that follows the workflow.

enum WorkflowSkillImport {
    /// Bigger files aren't skills' text, so they stay behind.
    static let maxFileSize = 256 * 1024

    struct Found: Identifiable, Equatable, Sendable {
        var skill: PlaybookSkill
        /// Where it is, relative to the folder picked, or "." for the folder itself.
        var path: String
        /// Files in its folder that weren't read: not text, too big, or with a path a skill can't have.
        var leftOut: [String] = []
        var id: String { skill.name }
    }

    /// The skills in `folder`: the folder itself when it holds a SKILL.md, the folders in it that do,
    /// the skills folders AI tools use inside it, such as `.agents/skills`, and the way plugins keep
    /// them: `skills/`, `<plugin>/skills/` and `plugins/<plugin>/skills/`. A skill in two places
    /// counts once. Links into `store`, Graphitree's served skills, are the Playbook's already and
    /// are skipped.
    static func find(in folder: String, source: String, store: URL? = nil) -> [Found] {
        let manager = FileManager.default
        let storePath = store.map { WorkflowServing.realPath($0.path) }
        var found: [Found] = []
        var names = Set<String>()
        func consider(_ path: String, relative: String) {
            let resolved = WorkflowServing.realPath(path)
            if let storePath, resolved == storePath || resolved.hasPrefix(storePath + "/") { return }
            guard manager.fileExists(atPath: (path as NSString).appendingPathComponent(PlaybookSkill.fileName)),
                  var item = read(path, source: source) else { return }
            guard !names.contains(item.skill.name) else { return }
            names.insert(item.skill.name)
            item.path = relative
            found.append(item)
        }
        consider(folder, relative: ".")
        if !found.isEmpty { return found }
        for entry in ((try? manager.contentsOfDirectory(atPath: folder)) ?? []).sorted() where !entry.hasPrefix(".") {
            consider((folder as NSString).appendingPathComponent(entry), relative: entry)
        }
        func children(_ path: String) -> [String] {
            ((try? manager.contentsOfDirectory(atPath: (folder as NSString).appendingPathComponent(path))) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
        let plugins = children("plugins").map { "plugins/\($0)/skills" } + children(".").map { "\($0)/skills" }
        for base in Seeds.foundSkillFolders + ["skills"] + plugins {
            let skills = (folder as NSString).appendingPathComponent(base)
            for entry in ((try? manager.contentsOfDirectory(atPath: skills)) ?? []).sorted() where !entry.hasPrefix(".") {
                consider((skills as NSString).appendingPathComponent(entry), relative: base + "/" + entry)
            }
        }
        return found
    }

    /// One skill's folder as a Playbook skill: SKILL.md's name, description and text, and its other
    /// text files.
    static func read(_ folder: String, source: String) -> Found? {
        guard let text = try? String(contentsOfFile: (folder as NSString).appendingPathComponent(PlaybookSkill.fileName), encoding: .utf8) else { return nil }
        let parsed = Seeds.parseSkill(text)
        let folderName = (WorkflowServing.realPath(folder) as NSString).lastPathComponent
        let name = [parsed.name, folderName].first(where: PlaybookSkill.isValidName) ?? PlaybookSkill.suggestedName(parsed.name.isEmpty ? folderName : parsed.name)
        var skill = PlaybookSkill(name: name, description: parsed.description, body: parsed.body)
        skill.source = source
        var leftOut: [String] = []
        let root = URL(fileURLWithPath: folder).resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
        var files: [SkillFile] = []
        while let url = walker?.nextObject() as? URL {
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            let relative = String(url.resolvingSymlinksInPath().path.dropFirst(root.path.count + 1))
            guard relative != PlaybookSkill.fileName else { continue }
            guard PlaybookSkill.isValidFilePath(relative), (values?.fileSize ?? 0) <= maxFileSize,
                  let data = try? Data(contentsOf: url), !data.contains(0), let content = String(data: data, encoding: .utf8) else {
                leftOut.append(relative)
                continue
            }
            files.append(SkillFile(path: relative, text: content))
        }
        skill.files = files.sorted { $0.path < $1.path }
        return Found(skill: skill, path: ".", leftOut: leftOut.sorted())
    }

    struct Outcome: Equatable, Sendable {
        var playbook: Playbook
        var workflow: Workflow
        var added: [String] = []
        var replaced: [String] = []
        /// Already in the Playbook and not replaced.
        var kept: [String] = []
    }

    /// Adds the chosen skills to the playbook and names each on its station. A skill with the name
    /// of one already there replaces it only when `replacing` says so; otherwise the Playbook's stays,
    /// though it still goes on the station picked.
    static func add(_ chosen: [Found], stations: [String: String], replacing: Set<String>, to playbook: Playbook, workflow: Workflow) -> Outcome {
        var outcome = Outcome(playbook: playbook, workflow: workflow)
        for item in chosen {
            let name = item.skill.name
            if let index = outcome.playbook.skills.firstIndex(where: { $0.name == name }) {
                if replacing.contains(name) {
                    var skill = item.skill
                    skill.id = outcome.playbook.skills[index].id
                    skill.reach = outcome.playbook.skills[index].reach
                    skill.repos = outcome.playbook.skills[index].repos
                    skill.claudeOnly = outcome.playbook.skills[index].claudeOnly
                    outcome.playbook.skills[index] = skill
                    outcome.replaced.append(name)
                } else {
                    outcome.kept.append(name)
                }
            } else {
                outcome.playbook.skills.append(item.skill)
                outcome.added.append(name)
            }
            if let station = stations[name], let index = outcome.workflow.index(of: station), !outcome.workflow.stations[index].skills.contains(name) {
                outcome.workflow.stations[index].skills.append(name)
            }
        }
        return outcome
    }

    /// What happened, in words.
    static func summary(_ outcome: Outcome, stations: [String: String]) -> String {
        func list(_ names: [String]) -> String {
            names.count <= 1 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
        var parts: [String] = []
        if !outcome.added.isEmpty { parts.append("Added \(list(outcome.added)) to the Playbook") }
        if !outcome.replaced.isEmpty { parts.append("replaced \(list(outcome.replaced))") }
        if !outcome.kept.isEmpty { parts.append("kept the Playbook's \(list(outcome.kept))") }
        var text = parts.joined(separator: ", ")
        if let first = text.first { text = first.uppercased() + text.dropFirst() } else { text = "Nothing changed" }
        let placed = (outcome.added + outcome.replaced + outcome.kept).filter { stations[$0] != nil }
        if placed.isEmpty {
            text += ". None is on a station, so they go only into new repos' starters."
        } else {
            let names = placed.map { name in "\(name) at \(outcome.workflow.name(of: stations[name] ?? ""))" }
            text += ". On stations now: " + list(names) + "."
        }
        return text
    }
}
