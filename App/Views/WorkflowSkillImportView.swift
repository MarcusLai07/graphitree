import SwiftUI

/// A folder picked to add skills from.
struct PickedFolder: Identifiable {
    let url: URL
    var id: String { url.path }
}

/// Adding finished skills from a folder to the Playbook. The person reads each one, picks the
/// station that uses it, and only then is it added. From there it's served to every repo that
/// follows the workflow. Importing a workflow is the same, with the folder's `workflow.json`
/// shown first: it replaces the workflow, and its stations say where its skills go.
struct WorkflowSkillImportSheet: View {
    @Environment(AppModel.self) private var model
    let folder: URL
    let workflow: Workflow
    /// The Playbook's skills now, so a name that's taken shows as such.
    let playbookSkills: [PlaybookSkill]
    /// Import: the folder's workflow comes in with its skills.
    var importsWorkflow = false
    /// Set by GraphitreeShots, to show a long list whole.
    var height: CGFloat?
    /// Adds the chosen skills, the station for each by name, the names that replace the
    /// Playbook's, and the workflow to use, when one comes in. Returns what to tell the person.
    let add: ([WorkflowSkillImport.Found], [String: String], Set<String>, Workflow?) -> String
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
    /// The folder's workflow, when it has one.
    @State private var incoming: Workflow?
    @State private var fileError: String?
    @State private var hooks: [String] = []
    /// How the incoming workflow's skills compare with the Playbook's.
    @State private var arrival = WorkflowSkillImport.Arrival()
    /// Add Skills picked a folder that has a workflow too.
    @State private var hasWorkflowToo = false

    /// Whether a workflow comes in. A folder with only skills adds those, whichever button opened it.
    private var bringsWorkflow: Bool { importsWorkflow && !(isLoaded && incoming == nil && fileError == nil && !found.isEmpty) }
    /// The workflow the skills will be on.
    private var line: Workflow { incoming ?? workflow }
    /// An import leaves the skills the Playbook has word for word off the list.
    private var listed: [WorkflowSkillImport.Found] { found.filter { !arrival.unchanged.contains($0.skill.name) } }
    private var servedCount: Int { WorkflowServing.load(from: model.outDirectory).repos.keys.filter(WorkflowServing.isThere).count }
    private var canFinish: Bool { bringsWorkflow ? incoming != nil : !chosen.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(bringsWorkflow ? "Import a Workflow" : "Add Skills to the Playbook").font(.headline)
                Text(AgentGuide.abbreviate(folder.path)).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !isLoaded {
                        ProgressView().controlSize(.small)
                    } else if bringsWorkflow {
                        importSection
                        if incoming != nil {
                            if !arrival.unchanged.isEmpty {
                                Text("In the Playbook already, word for word: \(arrival.unchanged.joined(separator: ", ")).")
                                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            if !listed.isEmpty {
                                intro
                                ForEach(listed) { item in row(item) }
                            }
                        }
                    } else if found.isEmpty {
                        Text("No skills here. A skill is a folder with a SKILL.md in it. Pick that folder, the folder that holds several, or a repo with .agents/skills or .claude/skills.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        if importsWorkflow || hasWorkflowToo {
                            Text(importsWorkflow
                                 ? "This folder has no \(WorkflowFile.fileName), so your workflow stays and only the skills are added to it."
                                 : "This folder has a workflow too. To bring it in with these skills, use Import… at the top of Workflow instead.")
                                .font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
                        }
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
                Button(finishTitle) { addChosen() }
                    .buttonStyle(GoldButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canFinish)
            }
            .padding(14)
        }
        .frame(width: importsWorkflow ? 760 : 640, height: height ?? (importsWorkflow ? 760 : 660))
        .background(Palette.panel)
        .task { await load() }
        .onDisappear { stopSuggesting() }
    }

    private var finishTitle: String {
        guard bringsWorkflow else { return chosen.count == 1 ? "Add 1 Skill" : "Add \(chosen.count) Skills" }
        return chosen.isEmpty ? "Import" : chosen.count == 1 ? "Import with 1 Skill" : "Import with \(chosen.count) Skills"
    }

    /// The workflow coming in: drawn, what changes, and what stays behind.
    private var importSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let fileError {
                Text(fileError).font(.callout).foregroundStyle(Palette.coral).fixedSize(horizontal: false, vertical: true)
            } else if let incoming {
                Text("Its workflow replaces yours as soon as you import it\(servedCount == 0 ? "" : servedCount == 1 ? ", also in the repo it's served to" : ", also in the \(servedCount) repos it's served to"). Until you save another change or close Workflow, Undo… brings yours back, with the Playbook's skills as they were.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                WorkflowLineView(workflow: incoming, marked: Set(incoming.stations.map(\.id)).subtracting(workflow.stations.map(\.id)))
                    .padding(.vertical, 8)
                    .cardSurface()
                let changes = WorkflowDiff.changes(from: workflow, to: incoming)
                VStack(alignment: .leading, spacing: 3) {
                    Text("What changes").font(.subheadline.weight(.semibold))
                    if changes.isEmpty { Text("Nothing: it's the workflow you have.").font(.callout).foregroundStyle(.secondary) }
                    ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
                        Text("• " + change).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !arrival.missing.isEmpty {
                    Text("Named in it, but not in this folder or the Playbook: \(arrival.missing.joined(separator: ", ")). The workflow keeps the names, and they're served once you add the skills.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Nothing to import here. Pick a folder with a \(WorkflowFile.fileName) at its top, such as one Export… made, or a folder of skills.")
                    .font(.callout).foregroundStyle(Palette.coral).fixedSize(horizontal: false, vertical: true)
            }
            if !hooks.isEmpty {
                Text("Its hooks are left out (\(hooks.joined(separator: ", "))). Hooks run code on your Mac, so Graphitree never installs them. Add them by hand if you want them.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                Text("Read each one before you add it. A skill on a station goes to every repo that follows this workflow, as a link that changes when you change the skill. One with no station stays in the Playbook, for new repos' starters.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if !arrival.changed.isEmpty {
                    Button("Replace All Changed") {
                        chosen.formUnion(arrival.changed)
                        replacing.formUnion(arrival.changed)
                    }
                    .buttonStyle(SoftButtonStyle())
                    .help("Tick every skill the Playbook has a different version of, so this one replaces it")
                }
                if isSuggesting {
                    ProgressView().controlSize(.small)
                    Button("Stop") { stopSuggesting() }.buttonStyle(SoftButtonStyle())
                } else if incoming == nil || listed.contains(where: { WorkflowSkillImport.uses(of: $0.skill.name, in: line) == nil }) {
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
        let isSame = existing.map { WorkflowSkillImport.isSame($0, item.skill) } ?? false
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Toggle(isOn: Binding(get: { chosen.contains(name) }, set: { choose(name, $0) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.body.weight(.medium))
                        Text(item.skill.description.isEmpty ? "No description" : item.skill.description)
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox)
                Spacer(minLength: 8)
                if incoming != nil, let used = WorkflowSkillImport.uses(of: name, in: line) {
                    Text("Used " + used).font(.callout).foregroundStyle(.secondary).frame(width: 190, alignment: .trailing)
                } else {
                    Picker("Station", selection: Binding(get: { stations[name] ?? "" }, set: { stations[name] = $0.isEmpty ? nil : $0 })) {
                        Text("No station").tag("")
                        ForEach(line.stations) { station in Text(station.name).tag(station.id) }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                    .disabled(!chosen.contains(name))
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(notes(item, existing: existing, isSame: isSame), id: \.self) { note in
                    Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let existing, !isSame, incoming == nil {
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
            notes.append("The Playbook has a different \(item.skill.name). It stays unless you \(incoming == nil ? "replace it" : "tick this one, which replaces it").")
        }
        let using = line.stations.filter { $0.skills.contains(item.skill.name) }.map(\.name)
        if incoming == nil, !using.isEmpty, existing == nil { notes.append("Named on \(using.joined(separator: " and ")) already, waiting for this skill.") }
        return notes
    }

    private var footnote: String {
        if bringsWorkflow { return chosen.isEmpty ? "No skills chosen" : "\(chosen.count) of \(listed.count) chosen" }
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

    /// With a workflow coming in, a skill's place is already set, so ticking one the Playbook has
    /// can only mean replacing it.
    private func choose(_ name: String, _ isChosen: Bool) {
        if isChosen { chosen.insert(name) } else { chosen.remove(name) }
        guard arrival.changed.contains(name) else { return }
        if isChosen { replacing.insert(name) } else { replacing.remove(name) }
    }

    private func load() async {
        let path = folder.path
        let store = WorkflowServing.storeURL(model.outDirectory)
        let root = model.graphRoot
        let source = path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : AgentGuide.abbreviate(path)
        let items = await Task.detached(priority: .userInitiated) {
            WorkflowSkillImport.find(in: path, source: source, store: store)
        }.value
        if importsWorkflow {
            do {
                incoming = try WorkflowFile.read(in: path)
            } catch {
                fileError = error.localizedDescription
            }
            hooks = WorkflowFile.hooks(in: path)
            if let incoming { arrival = WorkflowSkillImport.arrival(of: incoming, skills: items, playbook: playbookSkills) }
        } else {
            hasWorkflowToo = ((try? WorkflowFile.read(in: path)) ?? nil) != nil
        }
        found = items
        // A name the Playbook has already is left for the person to tick, and to say whether it replaces.
        let taken = Set(playbookSkills.map(\.name))
        chosen = Set(items.map(\.skill.name).filter { !taken.contains($0) })
        for item in items {
            if let station = line.stations.first(where: { $0.skills.contains(item.skill.name) }) { stations[item.skill.name] = station.id }
        }
        isLoaded = true
    }

    private func suggest() {
        guard case .success(let engine) = model.chatEngine() else {
            suggestNote = "Pick a model in AI Models first, or set each station by hand."
            return
        }
        let skills = listed.map { WorkflowServing.OwnSkill(name: $0.skill.name, description: $0.skill.description, path: $0.path) }
        let workflow = line
        let process = ChatProcess()
        suggestProcess = process
        isSuggesting = true
        suggestNote = nil
        suggestTask = Task {
            do {
                let picked = try await WorkflowChat.suggestCoverage(skills, workflow: workflow, forPlaybook: true, engine: engine) { process.started($0) }
                guard !Task.isCancelled else { return }
                for item in listed where incoming == nil || WorkflowSkillImport.uses(of: item.skill.name, in: workflow) == nil {
                    stations[item.skill.name] = picked[item.skill.name]
                }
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
        // A skill the incoming workflow names is already on its stations.
        let placed = stations.filter { chosen.contains($0.key) && !(incoming != nil && WorkflowSkillImport.uses(of: $0.key, in: line) != nil) }
        close(add(picked, placed, replacing.intersection(chosen), incoming))
    }

    private func close(_ message: String?) {
        stopSuggesting()
        done(message)
    }
}
