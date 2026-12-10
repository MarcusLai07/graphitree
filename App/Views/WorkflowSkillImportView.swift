import SwiftUI

/// A folder picked to add skills from.
struct PickedFolder: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// Adding finished skills from a folder to the Playbook. The person reads each one, picks the
/// station that uses it, and only then is it added. From there it's served to every repo that
/// follows the workflow.
struct WorkflowSkillImportSheet: View {
    @Environment(AppModel.self) private var model
    let folder: URL
    let workflow: Workflow
    /// The Playbook's skills now, so a name that's taken shows as such.
    let playbookSkills: [PlaybookSkill]
    /// Adds the chosen skills, the station for each by name, and the names that replace the
    /// Playbook's. Returns what to tell the person.
    let add: ([WorkflowSkillImport.Found], [String: String], Set<String>) -> String
    /// Called when the sheet closes, with what to tell the person, or nil after Cancel.
    let done: (String?) -> Void

    @State private var found: [WorkflowSkillImport.Found] = []
    @State private var chosen: Set<String> = []
    @State private var stations: [String: String] = [:]
    @State private var replacing: Set<String> = []
    @State private var shown: Set<String> = []
    @State private var isLoaded = false
    @State private var isSuggesting = false
    @State private var suggestTask: Task<Void, Never>?
    @State private var suggestProcess: ChatProcess?
    @State private var suggestNote: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Add Skills to the Playbook").font(.headline)
                Text(AgentGuide.abbreviate(folder.path)).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !isLoaded {
                        ProgressView().controlSize(.small)
                    } else if found.isEmpty {
                        Text("No skills here. A skill is a folder with a SKILL.md in it. Pick that folder, the folder that holds several, or a repo with .agents/skills or .claude/skills.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        intro
                        ForEach(found) { item in row(item) }
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            HStack {
                Text(footnote).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { close(nil) }
                    .buttonStyle(SoftButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(chosen.count == 1 ? "Add 1 Skill" : "Add \(chosen.count) Skills") { addChosen() }
                    .buttonStyle(GoldButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty)
            }
            .padding(14)
        }
        .frame(width: 640, height: 660)
        .background(Palette.panel)
        .task { await load() }
        .onDisappear { stopSuggesting() }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text("Read each one before you add it. A skill on a station goes to every repo that follows this workflow, as a link that changes when you change the skill. One with no station stays in the Playbook, for new repos' starters.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if isSuggesting {
                    ProgressView().controlSize(.small)
                    Button("Stop") { stopSuggesting() }.buttonStyle(SoftButtonStyle())
                } else {
                    Button("Suggest Stations") { suggest() }
                        .buttonStyle(SoftButtonStyle())
                        .help("Ask your AI model which station uses each skill, for you to check")
                }
            }
            if let suggestNote {
                Text(suggestNote).font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func row(_ item: WorkflowSkillImport.Found) -> some View {
        let name = item.skill.name
        let existing = playbookSkills.first { $0.name == name }
        let isSame = existing.map { Self.isSame($0, item.skill) } ?? false
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Toggle(isOn: Binding(get: { chosen.contains(name) }, set: { if $0 { chosen.insert(name) } else { chosen.remove(name) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.body.weight(.medium))
                        Text(item.skill.description.isEmpty ? "No description" : item.skill.description)
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox)
                Spacer(minLength: 8)
                Picker("Station", selection: Binding(get: { stations[name] ?? "" }, set: { stations[name] = $0.isEmpty ? nil : $0 })) {
                    Text("No station").tag("")
                    ForEach(workflow.stations) { station in Text(station.name).tag(station.id) }
                }
                .labelsHidden()
                .frame(width: 150)
                .disabled(!chosen.contains(name))
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(notes(item, existing: existing, isSame: isSame), id: \.self) { note in
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let existing, !isSame {
                    Toggle("Replace the Playbook's \(existing.name) with this one", isOn: Binding(get: { replacing.contains(name) }, set: { if $0 { replacing.insert(name) } else { replacing.remove(name) } }))
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .disabled(!chosen.contains(name))
                }
                let problems = item.skill.problems
                if !problems.isEmpty {
                    Text("Not served until it's fixed in Playbook › Skills: " + problems.joined(separator: " "))
                        .font(.caption).foregroundStyle(Palette.coral).fixedSize(horizontal: false, vertical: true)
                }
                Button(shown.contains(name) ? "Hide Text" : "Read It") {
                    if shown.contains(name) { shown.remove(name) } else { shown.insert(name) }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            .padding(.leading, 22)
            if shown.contains(name) {
                ScrollView {
                    Text(Self.text(of: item.skill))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: 200)
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .modifier(RowCard(padding: 14))
    }

    private func notes(_ item: WorkflowSkillImport.Found, existing: PlaybookSkill?, isSame: Bool) -> [String] {
        var notes: [String] = []
        if item.path != ".", item.path != item.skill.name { notes.append("From \(item.path)") }
        if !item.skill.files.isEmpty {
            notes.append(item.skill.files.count == 1 ? "With 1 more file: \(item.skill.files[0].path)" : "With \(item.skill.files.count) more files")
        }
        if !item.leftOut.isEmpty {
            notes.append("Left behind, as not text or too big: " + item.leftOut.prefix(4).joined(separator: ", ") + (item.leftOut.count > 4 ? " and \(item.leftOut.count - 4) more" : ""))
        }
        if isSame {
            notes.append("Already in the Playbook, word for word. Adding it only puts it on the station picked.")
        } else if existing != nil {
            notes.append("The Playbook has a different \(item.skill.name). It stays unless you replace it.")
        }
        let using = workflow.stations.filter { $0.skills.contains(item.skill.name) }.map(\.name)
        if !using.isEmpty, existing == nil { notes.append("Named on \(using.joined(separator: " and ")) already, waiting for this skill.") }
        return notes
    }

    private var footnote: String {
        let onStations = chosen.filter { stations[$0] != nil }.count
        guard !chosen.isEmpty else { return "Nothing chosen" }
        return onStations == 0 ? "None on a station yet" : "\(onStations) on a station"
    }

    /// SKILL.md as it will be written, then the other files' names.
    static func text(of skill: PlaybookSkill) -> String {
        var text = skill.skillText
        if !skill.files.isEmpty {
            text += "\n---\nOther files:\n" + skill.files.map { "  \($0.path)" }.joined(separator: "\n")
        }
        return text
    }

    static func isSame(_ one: PlaybookSkill, _ other: PlaybookSkill) -> Bool {
        one.skillText == other.skillText && one.files == other.files
    }

    private func load() async {
        let path = folder.path
        let store = WorkflowServing.storeURL(model.outDirectory)
        let root = model.graphRoot
        let source = path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : AgentGuide.abbreviate(path)
        let items = await Task.detached(priority: .userInitiated) {
            WorkflowSkillImport.find(in: path, source: source, store: store)
        }.value
        found = items
        // A name the Playbook has already is left for the person to tick, and to say whether it replaces.
        let taken = Set(playbookSkills.map(\.name))
        chosen = Set(items.map(\.skill.name).filter { !taken.contains($0) })
        for item in items {
            if let station = workflow.stations.first(where: { $0.skills.contains(item.skill.name) }) { stations[item.skill.name] = station.id }
        }
        isLoaded = true
    }

    private func suggest() {
        guard case .success(let engine) = model.chatEngine() else {
            suggestNote = "Pick a model in AI Models first, or set each station by hand."
            return
        }
        let skills = found.map { WorkflowServing.OwnSkill(name: $0.skill.name, description: $0.skill.description, path: $0.path) }
        let workflow = workflow
        let process = ChatProcess()
        suggestProcess = process
        isSuggesting = true
        suggestNote = nil
        suggestTask = Task {
            do {
                let picked = try await WorkflowChat.suggestCoverage(skills, workflow: workflow, forPlaybook: true, engine: engine) { process.started($0) }
                guard !Task.isCancelled else { return }
                for item in found { stations[item.skill.name] = picked[item.skill.name] }
                suggestNote = picked.isEmpty
                    ? "\(engine.name) found no skill here that does a station's job."
                    : "Suggested by \(engine.name). Check each one before you add them."
            } catch {
                if !Task.isCancelled { suggestNote = error.localizedDescription }
            }
            isSuggesting = false
            suggestProcess = nil
        }
    }

    private func stopSuggesting() {
        suggestTask?.cancel()
        suggestTask = nil
        suggestProcess?.stop()
        suggestProcess = nil
        isSuggesting = false
    }

    private func addChosen() {
        stopSuggesting()
        let picked = found.filter { chosen.contains($0.skill.name) }
        close(add(picked, stations.filter { chosen.contains($0.key) }, replacing.intersection(chosen)))
    }

    private func close(_ message: String?) {
        stopSuggesting()
        done(message)
    }
}
