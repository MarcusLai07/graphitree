import SwiftUI

/// The workflow: how work moves from idea to production, as one line of stations the person can
/// change by hand or by asking their AI model. It's saved in playbook.json, so it's backed up with
/// the playbook and stays with this graph.
struct WorkflowView: View {
    @Environment(AppModel.self) private var model
    let openModels: () -> Void

    init(openModels: @escaping () -> Void) {
        self.openModels = openModels
        let defaults = UserDefaults.standard
        // `-workflowTab repos` opens a tab, for screenshots. A station or a sample preview is on the line.
        let showsLine = defaults.string(forKey: "workflowStation") != nil || defaults.bool(forKey: "workflowSample")
        let launchTab = showsLine ? .line : defaults.string(forKey: "workflowTab").flatMap(WorkflowTab.init(rawValue:))
        let lastTab = defaults.string(forKey: Self.lastTabKey).flatMap(WorkflowTab.init(rawValue:))
        _tab = State(initialValue: launchTab ?? lastTab ?? .line)
    }

    private static let lastTabKey = "workflowLastTab"

    @State private var tab: WorkflowTab
    /// Kept here, so a tab has what it had when you come back to it.
    @State private var repos = WorkflowRepos()
    @State private var skillsDraft = WorkflowSkillsView.Draft()
    /// The way in that's open for editing, on Routes.
    @State private var openEntry: String?

    @State private var workflow = Workflow.standard
    /// False while the workflow is Graphitree's default, which isn't written to playbook.json.
    @State private var isCustom = false
    /// The graph folder the workflow came from. Saves go back there.
    @State private var loadedFrom: URL?
    @State private var isLoaded = false
    /// False when playbook.json can't be read: saving would set it aside, so nothing is saved.
    @State private var canSave = true
    @State private var message: String?
    @State private var saveTask: Task<Void, Never>?
    @State private var isDirty = false
    @State private var backup = PlaybookBackupSettings()
    /// The Playbook's skills, which stations can name.
    @State private var playbookSkills: [PlaybookSkill] = []
    /// Goes up after each save, which also brings served repos up to date.
    @State private var saves = 0

    @State private var selected: String?
    @State private var pendingRemoval: String?
    @State private var isConfirmingReset = false

    // Changing it by prompt
    @State private var request = ""
    @FocusState private var isTyping: Bool
    @State private var isAsking = false
    @State private var askStarted: Date?
    @State private var askTask: Task<Void, Never>?
    @State private var askProcess: ChatProcess?
    @State private var askError: String?
    @State private var proposal: WorkflowProposal?
    /// The workflow the proposal was made from, to tell when it changed while the model answered.
    @State private var proposalBase: Workflow?
    @State private var undo: UndoPoint?

    private struct UndoPoint {
        let workflow: Workflow
        let wasCustom: Bool
        /// What was done, shown beside Undo.
        var done = "Applied."
        /// Set after an import: what it did to the Playbook's skills, and how they were before.
        var imported: (outcome: WorkflowSkillImport.Outcome, before: [PlaybookSkill])?
    }

    /// What a folder is being picked for.
    private enum FolderUse { case importing, exporting }
    /// Kept apart from whether the picker shows: SwiftUI says it closed before it gives the folder.
    @State private var folderUse = FolderUse.importing
    @State private var isChoosingFolder = false
    @State private var importing: PickedFolder?

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Workflow", subtitle: "How work moves from idea to production") {
                Menu {
                    Button("Import…") { chooseFolder(for: .importing) }
                        .disabled(!canSave || !isLoaded)
                    Button("Export…") { chooseFolder(for: .exporting) }
                        .disabled(!isLoaded)
                    Divider()
                    Button("Reset…") { isConfirmingReset = true }
                        .disabled(!canSave || !isCustom)
                } label: {
                    HStack(spacing: 5) {
                        Text("Import, Export")
                        Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                }
                .menuStyle(.button)
                .buttonStyle(SoftButtonStyle())
                .fixedSize()
                .help("Bring in a workflow and its skills from a folder, write yours to one, or put Graphitree's default back")
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            VStack(alignment: .leading, spacing: 10) {
                Picker("Section", selection: $tab) {
                    ForEach(WorkflowTab.allCases) { tab in
                        Text(tab == .repos && !repos.rows.isEmpty ? "\(tab.title) (\(repos.rows.count))" : tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                if let message {
                    Text(message).font(.callout).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
                }
                if let undo, proposal == nil { undoRow(undo) }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch tab {
                    case .line: lineTab
                    case .routes:
                        Group {
                            entriesSection
                            routesSection
                            returnsSection
                        }
                        .disabled(!canSave)
                    case .team: teamTab.disabled(!canSave)
                    case .skills:
                        Group {
                            alwaysSection
                            stationSkillsSection
                        }
                        .disabled(!canSave)
                        WorkflowSkillsView(workflow: workflow, playbookSkills: playbookSkills, canAdd: canSave && isLoaded, draft: $skillsDraft, add: addSkills)
                    case .repos: WorkflowServeView(repos: repos, workflow: workflow, canServe: canSave, edit: edit, saveNow: saveNow)
                    }
                }
                .disabled(!isLoaded)
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 18)
                .frame(maxWidth: 1080, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Each tab starts at its top.
            .id(tab)
        }
        .onChange(of: tab) { UserDefaults.standard.set(tab.rawValue, forKey: Self.lastTabKey) }
        .onChange(of: saves) { repos.recompute(workflow, model: model) }
        .task {
            await load()
            // Only once the workflow is here: each repo is held against it.
            await repos.load(model: model) { workflow }
        }
        .onDisappear { finishEditing() }
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            guard case .success(let folder) = result else { return }
            switch folderUse {
            case .importing: importing = PickedFolder(url: folder)
            case .exporting: export(into: folder)
            }
        }
        .fileDialogConfirmationLabel(folderUse == .exporting ? "Export Here" : "Choose")
        .sheet(item: $importing) { picked in
            WorkflowSkillImportSheet(folder: picked.url, workflow: workflow, playbookSkills: playbookSkills, importsWorkflow: true, add: addSkills) { done in
                importing = nil
                // An import's outcome shows beside its Undo instead.
                if let done, done != undo?.done { message = done }
            }
        }
        .confirmationDialog("Put Graphitree's default workflow back?", isPresented: $isConfirmingReset) {
            Button("Reset Workflow", role: .destructive) { reset() }
        } message: {
            Text("Your stations, ways in, paths back, routes and team settings are replaced by the default, which runs as one session. Undo brings yours back until you close Workflow.")
        }
        .confirmationDialog(removalTitle, isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })) {
            Button("Remove", role: .destructive) {
                if let id = pendingRemoval { remove(id) }
            }
        } message: {
            Text(removalMessage)
        }
    }

    // MARK: - Tabs

    @ViewBuilder
    private var lineTab: some View {
        Text(isCustom
             ? "Your workflow. Click a station to change it, or ask your AI model to change it for you."
             : "Graphitree's default workflow, with no skills in it. Make it yours: click a station to change it, or ask your AI model to change it for you.")
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        WorkflowLineView(workflow: workflow, selected: selected) { id in
            withAnimation(.easeOut(duration: 0.15)) { selected = selected == id ? nil : id }
        }
        .padding(.vertical, 14)
        .cardSurface()
        if let id = selected, workflow.station(id) != nil {
            stationEditor(id).disabled(!canSave)
        }
        changeBox
    }

    private var teamTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            WorkflowModeRow(workflow: workflow, edit: edit)
            if workflow.team.isOn {
                Rectangle().fill(Palette.hairline).frame(height: 1)
                WorkflowTeamSettings(workflow: workflow, playbookSkills: playbookSkills, edit: edit)
            }
            Text("Every served repo follows this, unless you set it apart in Repos.").font(.callout).foregroundStyle(.secondary)
        }
        .modifier(RowCard(padding: 16))
    }

    private func undoRow(_ undo: UndoPoint) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.jade)
            Text(undo.done).font(.callout).fixedSize(horizontal: false, vertical: true)
            Button("Undo") { undoLast(undo) }.buttonStyle(SoftButtonStyle())
        }
    }

    // MARK: - A station

    private func stationEditor(_ id: String) -> some View {
        let index = workflow.index(of: id) ?? 0
        let station = workflow.stations[index]
        let entries = workflow.entries(at: id)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Station \(index + 1) of \(workflow.stations.count)").font(.headline)
                Spacer(minLength: 8)
                Button("Move Left", systemImage: "arrow.left") { edit { $0.moveStation(id, by: -1) } }
                    .labelStyle(.iconOnly)
                    .disabled(index == 0)
                    .help("Move Left")
                Button("Move Right", systemImage: "arrow.right") { edit { $0.moveStation(id, by: 1) } }
                    .labelStyle(.iconOnly)
                    .disabled(index == workflow.stations.count - 1)
                    .help("Move Right")
                Button("Add Before") { addStation(at: index) }
                Button("Add After") { addStation(at: index + 1) }
                Button("Remove…") { pendingRemoval = id }
                    .disabled(workflow.stations.count == 1)
                    .help(workflow.stations.count == 1 ? "A workflow needs one station" : "Remove this station")
                Button("Close", systemImage: "xmark") { selected = nil }
                    .labelStyle(.iconOnly)
                    .help("Close")
            }
            .buttonStyle(SoftButtonStyle())
            field("Name", text: stationBinding(id, \.name), prompt: "Design, Review…")
            field("Job", text: stationBinding(id, \.job), prompt: "What this station is for, in one line")
            field("Leaves when", text: stationBinding(id, \.gate), prompt: "the slice's test and the whole suite pass.")
            VStack(alignment: .leading, spacing: 8) {
                Text("Steps, in order").font(.subheadline.weight(.semibold))
                if station.steps.isEmpty {
                    Text("No steps. A station can list its steps when the order matters.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(Array(station.steps.enumerated()), id: \.element.id) { number, step in
                    stepRow(station: id, step: step, number: number, count: station.steps.count)
                }
                Button("Add Step", systemImage: "plus") {
                    edit { book in
                        if let at = book.index(of: id) { book.stations[at].steps.append(WorkflowStep(name: "")) }
                    }
                }
                .buttonStyle(SoftButtonStyle())
            }
            stationSkills(station)
            if workflow.team.isOn {
                HStack(spacing: 10) {
                    Text("In a team").font(.subheadline.weight(.semibold))
                    Picker("In a team", selection: Binding(get: { station.split }, set: { split in
                        edit { book in
                            if let at = book.index(of: id) { book.stations[at].split = split }
                        }
                    })) {
                        ForEach(WorkflowSplit.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            if !entries.isEmpty {
                Text("Ways in here: " + entries.map(\.name).joined(separator: ", ") + ". Change them in Routes.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .modifier(RowCard(padding: 16))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.gold.opacity(0.3)))
    }

    /// The Playbook skills to use at a station, which repos it's served to get.
    private func stationSkills(_ station: WorkflowStation) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Skills").font(.subheadline.weight(.semibold))
            Text(playbookSkills.isEmpty
                 ? "Skills come from Playbook › Skills. Add one there, then pick it here."
                 : "Playbook skills to use here. A repo you serve the workflow to gets them when its own skills leave this station empty.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            skillChips(station.skills, place: station.name) { change in
                edit { book in
                    if let at = book.index(of: station.id) { change(&book.stations[at].skills) }
                }
            }
        }
    }

    /// Skills that belong to no single station.
    private var alwaysSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("For all work").font(.headline)
                Text("Skills that hold at every station, such as house rules. Every repo you serve the workflow to gets them.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if playbookSkills.isEmpty && workflow.always.isEmpty {
                Text("No skills in the Playbook yet.").font(.callout).foregroundStyle(.secondary)
            } else {
                skillChips(workflow.always, place: "this list") { change in edit { change(&$0.always) } }
            }
        }
    }

    /// Every station's skills in one list: the same setting as in each station's editor.
    private var stationSkillsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("By station", detail: playbookSkills.isEmpty
                         ? "Skills come from Playbook › Skills. Add one there, then pick it here."
                         : "A repo you serve the workflow to gets a station's skills when its own leave that station empty.")
            VStack(alignment: .leading, spacing: 0) {
                ForEach(workflow.stations) { station in
                    if station.id != workflow.stations.first?.id { Rectangle().fill(Palette.hairline).frame(height: 1) }
                    HStack(alignment: .top, spacing: 12) {
                        Text(station.name.isEmpty ? "Untitled" : station.name).font(.callout.weight(.semibold)).frame(width: 110, height: 26, alignment: .leading)
                        skillChips(station.skills, place: station.name) { change in
                            edit { book in
                                if let at = book.index(of: station.id) { change(&book.stations[at].skills) }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
            }
            .cardSurface()
        }
    }

    /// Skill names that can be taken off, and a menu to add one. `change` is handed the list to edit.
    private func skillChips(_ names: [String], place: String, change: @escaping ((inout [String]) -> Void) -> Void) -> some View {
        let byName = Dictionary(playbookSkills.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let addable = playbookSkills.filter { !names.contains($0.name) && PlaybookSkill.isValidName($0.name) }
        return FlowLayout(spacing: 6) {
            ForEach(names, id: \.self) { name in
                let skill = byName[name]
                let note = skill == nil ? "not in the Playbook" : skill?.drafted == true ? "draft" : skill?.isReady == false ? "not ready" : nil
                Button {
                    change { $0.removeAll { $0 == name } }
                } label: {
                    HStack(spacing: 5) {
                        Text(name)
                        if let note { Text(note).foregroundStyle(Palette.coral) }
                        Image(systemName: "xmark").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(ChipStyle(isOn: false))
                .help(note.map { "\(name) isn't served while it's \($0 == "draft" ? "a draft" : $0). Click to take it off \(place)." } ?? "Take \(name) off \(place)")
            }
            if !addable.isEmpty {
                Menu {
                    ForEach(addable) { skill in
                        Button(skill.drafted ? "\(skill.name) (draft)" : skill.name) {
                            change { $0.append(skill.name) }
                        }
                    }
                } label: {
                    Label("Add Skill", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                // As tall as the chips beside it.
                .frame(height: 26)
            }
        }
    }

    private func stepRow(station: String, step: WorkflowStep, number: Int, count: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number + 1)")
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 18, alignment: .trailing)
                .padding(.top, 7)
            VStack(alignment: .leading, spacing: 6) {
                TextField("Step name", text: stepBinding(station, step.id, \.name))
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.weight(.medium))
                TextField("What happens", text: stepBinding(station, step.id, \.what), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                    .lineLimit(1...4)
            }
            VStack(spacing: 4) {
                Button("Move Up", systemImage: "chevron.up") { moveStep(station, step.id, by: -1) }
                    .disabled(number == 0)
                Button("Move Down", systemImage: "chevron.down") { moveStep(station, step.id, by: 1) }
                    .disabled(number == count - 1)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            Button("Remove Step", systemImage: "trash") {
                edit { book in
                    if let at = book.index(of: station) { book.stations[at].steps.removeAll { $0.id == step.id } }
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(.top, 5)
            .help("Remove Step")
        }
    }

    // MARK: - Changing it by prompt

    private var changeBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Change the workflow", detail: engineDetail)
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Add a Design station between Shape and Plan…", text: $request, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .lineLimit(1...5)
                    .focused($isTyping)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(isTyping ? 0.16 : 0.07)))
                    .onSubmit(ask)
                    .disabled(!canAsk || !canSave)
                Button("Send", systemImage: "arrow.up", action: ask)
                    .labelStyle(.iconOnly)
                    .buttonStyle(GoldButtonStyle())
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(isAsking || !canAsk || !canSave || request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Send (⌘↩)")
            }
            if !canAsk {
                HStack(spacing: 10) {
                    Text("Connect Claude Code, an API key or a model on this Mac to change the workflow by prompt.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Open AI Models", action: openModels).buttonStyle(SoftButtonStyle())
                }
            }
            if isAsking {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = Int(context.date.timeIntervalSince(askStarted ?? context.date))
                        Text("\(engineName) is working on it… \(seconds) s")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Button("Stop") { stopAsking() }.buttonStyle(SoftButtonStyle())
                }
            }
            if let askError {
                Text(askError).font(.callout).foregroundStyle(Palette.coral).fixedSize(horizontal: false, vertical: true)
            }
            if let proposal { proposalCard(proposal) }
        }
    }

    private func proposalCard(_ proposal: WorkflowProposal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if !proposal.reply.isEmpty {
                Text(proposal.reply).fixedSize(horizontal: false, vertical: true)
            }
            if let proposed = proposal.workflow {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What changes").font(.subheadline.weight(.semibold))
                    ForEach(Array(proposal.changes.enumerated()), id: \.offset) { _, change in
                        Label(change, systemImage: "circle.fill")
                            .labelStyle(BulletLabelStyle())
                            .font(.callout)
                    }
                }
                if !proposal.removed.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Left out, because they name a station that isn't on the line").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(Array(proposal.removed.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                WorkflowLineView(workflow: proposed, marked: Set(proposed.stations.map(\.id)).subtracting(workflow.stations.map(\.id)))
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                if let proposalBase, proposalBase != workflow {
                    Text("You changed the workflow while the model was answering. Applying replaces those changes.")
                        .font(.callout).foregroundStyle(Palette.gold)
                }
                HStack(spacing: 8) {
                    Button("Apply") { apply(proposed) }.buttonStyle(GoldButtonStyle())
                    Button("Discard") { self.proposal = nil }.buttonStyle(SoftButtonStyle())
                }
            } else {
                if !proposal.removed.isEmpty {
                    Text(proposal.removed.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary)
                }
                Button("Dismiss") { self.proposal = nil }.buttonStyle(SoftButtonStyle())
            }
        }
        .modifier(RowCard(padding: 14))
    }

    private var engineName: String {
        if case .success(let engine) = model.chatEngine() { return engine.name }
        return "The model"
    }

    private var canAsk: Bool {
        if case .success = model.chatEngine() { return true }
        return false
    }

    private var engineDetail: String {
        guard case .success(let engine) = model.chatEngine() else {
            return "Say what to change, and your AI model sends back the whole workflow with the change in it."
        }
        let billing: String
        switch engine.billing {
        case .plan: billing = "on your plan"
        case .apiAccount: billing = "billed to your API account"
        case .thisMac: billing = "on this Mac"
        }
        return "Say what to change, and \(engine.name) (\(billing)) sends back the whole workflow with the change in it. You see what changes before anything is saved."
    }

    private func ask() {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isAsking, canSave else { return }
        guard case .success(let engine) = model.chatEngine() else { return }
        let process = ChatProcess()
        let base = workflow
        askProcess = process
        isAsking = true
        askStarted = .now
        askError = nil
        proposal = nil
        undo = nil
        askTask = Task {
            do {
                let answer = try await WorkflowChat.send(text, workflow: base, engine: engine) { process.started($0) }
                proposal = answer
                proposalBase = base
                if answer.workflow != nil { request = "" }
                if answer.workflow == nil && answer.reply.isEmpty { askError = "No answer came back." }
            } catch {
                if !process.wasStopped && !Task.isCancelled { askError = error.localizedDescription }
            }
            isAsking = false
            askStarted = nil
            askProcess = nil
            askTask = nil
        }
    }

    private func stopAsking() {
        askProcess?.stop()
        askTask?.cancel()
    }

    private func apply(_ proposed: Workflow) {
        undo = UndoPoint(workflow: workflow, wasCustom: isCustom)
        edit { $0 = proposed }
        proposal = nil
        proposalBase = nil
        if let selected, workflow.station(selected) == nil { self.selected = nil }
    }

    private func undoLast(_ point: UndoPoint) {
        undo = nil
        if let imported = point.imported {
            undoImport(imported.outcome, before: imported.before, to: point)
        } else if point.wasCustom {
            edit { $0 = point.workflow }
        } else {
            workflow = point.workflow
            isCustom = false
            isDirty = true
            saveSoon()
        }
        if let selected, workflow.station(selected) == nil { self.selected = nil }
    }

    // MARK: - Ways in, paths back, routes

    private var entriesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Ways in", detail: "Where each kind of work gets on the line, and what to watch for. Click one to change it.")
            if !workflow.entries.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(workflow.entries) { entry in
                        if entry.id != workflow.entries.first?.id { Rectangle().fill(Palette.hairline).frame(height: 1) }
                        entryRow(entry)
                    }
                }
                .cardSurface()
            }
            Button("Add Way In", systemImage: "plus") {
                let entry = WorkflowEntry(name: "", station: workflow.stations.first?.id)
                edit { $0.entries.append(entry) }
                openEntry = entry.id
            }
            .buttonStyle(SoftButtonStyle())
        }
    }

    /// One line, which opens into the way in's fields.
    private func entryRow(_ entry: WorkflowEntry) -> some View {
        let isOpen = openEntry == entry.id
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { openEntry = isOpen ? nil : entry.id }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(entry.name.isEmpty ? "Untitled" : entry.name).font(.callout.weight(.semibold)).frame(width: 200, alignment: .leading)
                    Text(workflow.name(of: entry.station)).font(.callout).frame(width: 110, alignment: .leading)
                    Text(isOpen ? "" : entry.watch).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(entry.name.isEmpty ? "Untitled" : entry.name), \(isOpen ? "open" : "closed")")
            if isOpen {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            TextField("What arrives", text: entryBinding(entry.id, \.name))
                                .textFieldStyle(.roundedBorder)
                                .font(.callout.weight(.medium))
                            stationPicker("Gets on at", selection: entryStation(entry.id), allowsAny: true)
                                .frame(width: 210)
                        }
                        TextField("What to watch for", text: entryBinding(entry.id, \.watch), axis: .vertical)
                            .textFieldStyle(.roundedBorder)
                            .font(.callout)
                            .lineLimit(1...4)
                        if entry.station == nil {
                            Text("One that can arrive at any station shows only here, not on the line.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    removeButton("Remove Way In") { edit { $0.entries.removeAll { $0.id == entry.id } } }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var returnsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Paths back", detail: "Where work goes back to when a gate isn't met, drawn dashed under the line.")
            ForEach(workflow.returns) { path in
                HStack(spacing: 8) {
                    stationPicker("From", selection: returnStation(path.id, \.from), allowsAny: false).frame(width: 190)
                    Text("back to").foregroundStyle(.secondary)
                    stationPicker("To", selection: returnStation(path.id, \.to), allowsAny: false).frame(width: 190)
                    TextField("When, such as \"a check fails\"", text: returnBinding(path.id))
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                    if path.from == path.to {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.gold).help("A path back goes to another station")
                    }
                    removeButton("Remove Path Back") { edit { $0.returns.removeAll { $0.id == path.id } } }
                }
                .modifier(RowCard(padding: 10))
            }
            Button("Add Path Back", systemImage: "plus") {
                edit { book in
                    guard let last = book.stations.last?.id, let first = book.stations.first?.id else { return }
                    book.returns.append(WorkflowReturn(from: last, to: first))
                }
            }
            .buttonStyle(SoftButtonStyle())
            .disabled(workflow.stations.count < 2)
        }
    }

    private var routesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Routes by size", detail: "Which stations a task goes through, by how big it is. Click a station to add it to a route or take it out.")
            ForEach(workflow.routes) { route in
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            TextField("Size", text: routeBinding(route.id, \.name))
                                .textFieldStyle(.roundedBorder)
                                .font(.callout.weight(.medium))
                                .frame(width: 180)
                            TextField("When a task is this size", text: routeBinding(route.id, \.when))
                                .textFieldStyle(.roundedBorder)
                                .font(.callout)
                        }
                        FlowLayout(spacing: 6) {
                            ForEach(workflow.stations) { station in
                                let isOn = route.stations.contains(station.id)
                                Button(station.name.isEmpty ? "Untitled" : station.name) { toggle(station.id, in: route.id) }
                                    .buttonStyle(ChipStyle(isOn: isOn))
                                    .accessibilityAddTraits(isOn ? .isSelected : [])
                            }
                        }
                    }
                    removeButton("Remove Route") { edit { $0.routes.removeAll { $0.id == route.id } } }
                }
                .modifier(RowCard(padding: 10))
            }
            Button("Add Route", systemImage: "plus") {
                edit { $0.routes.append(WorkflowRoute(name: "", stations: $0.stations.map(\.id))) }
            }
            .buttonStyle(SoftButtonStyle())
        }
    }

    private func sectionTitle(_ title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            TextField(prompt, text: text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
        }
    }

    private func stationPicker(_ title: String, selection: Binding<String?>, allowsAny: Bool) -> some View {
        Picker(title, selection: selection) {
            if allowsAny { Text("Any station").tag(String?.none) }
            ForEach(workflow.stations) { station in
                Text(station.name.isEmpty ? "Untitled" : station.name).tag(Optional(station.id))
            }
        }
        .labelsHidden()
    }

    private func removeButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: "trash", action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(.top, 4)
            .help(title)
    }

    // MARK: - Bindings

    private func stationBinding(_ id: String, _ key: WritableKeyPath<WorkflowStation, String>) -> Binding<String> {
        Binding {
            workflow.station(id)?[keyPath: key] ?? ""
        } set: { value in
            edit { book in
                if let index = book.index(of: id) { book.stations[index][keyPath: key] = value }
            }
        }
    }

    private func stepBinding(_ station: String, _ step: String, _ key: WritableKeyPath<WorkflowStep, String>) -> Binding<String> {
        Binding {
            workflow.station(station)?.steps.first { $0.id == step }?[keyPath: key] ?? ""
        } set: { value in
            edit { book in
                guard let index = book.index(of: station), let at = book.stations[index].steps.firstIndex(where: { $0.id == step }) else { return }
                book.stations[index].steps[at][keyPath: key] = value
            }
        }
    }

    private func entryBinding(_ id: String, _ key: WritableKeyPath<WorkflowEntry, String>) -> Binding<String> {
        Binding {
            workflow.entries.first { $0.id == id }?[keyPath: key] ?? ""
        } set: { value in
            edit { book in
                if let index = book.entries.firstIndex(where: { $0.id == id }) { book.entries[index][keyPath: key] = value }
            }
        }
    }

    private func entryStation(_ id: String) -> Binding<String?> {
        Binding {
            workflow.entries.first { $0.id == id }?.station
        } set: { value in
            edit { book in
                if let index = book.entries.firstIndex(where: { $0.id == id }) { book.entries[index].station = value }
            }
        }
    }

    private func returnStation(_ id: String, _ key: WritableKeyPath<WorkflowReturn, String>) -> Binding<String?> {
        Binding {
            workflow.returns.first { $0.id == id }?[keyPath: key]
        } set: { value in
            guard let value else { return }
            edit { book in
                if let index = book.returns.firstIndex(where: { $0.id == id }) { book.returns[index][keyPath: key] = value }
            }
        }
    }

    private func returnBinding(_ id: String) -> Binding<String> {
        Binding {
            workflow.returns.first { $0.id == id }?.label ?? ""
        } set: { value in
            edit { book in
                if let index = book.returns.firstIndex(where: { $0.id == id }) { book.returns[index].label = value }
            }
        }
    }

    private func routeBinding(_ id: String, _ key: WritableKeyPath<WorkflowRoute, String>) -> Binding<String> {
        Binding {
            workflow.routes.first { $0.id == id }?[keyPath: key] ?? ""
        } set: { value in
            edit { book in
                if let index = book.routes.firstIndex(where: { $0.id == id }) { book.routes[index][keyPath: key] = value }
            }
        }
    }

    // MARK: - Edits

    private func addStation(at index: Int) {
        var id = ""
        edit { id = $0.insertStation(named: "New station", at: index) }
        selected = id
    }

    private func moveStep(_ station: String, _ step: String, by offset: Int) {
        edit { book in
            guard let index = book.index(of: station), let from = book.stations[index].steps.firstIndex(where: { $0.id == step }) else { return }
            let to = from + offset
            guard book.stations[index].steps.indices.contains(to) else { return }
            book.stations[index].steps.swapAt(from, to)
        }
    }

    private func toggle(_ station: String, in route: String) {
        edit { book in
            guard let index = book.routes.firstIndex(where: { $0.id == route }) else { return }
            if book.routes[index].stations.contains(station) {
                book.routes[index].stations.removeAll { $0 == station }
            } else {
                book.routes[index].stations.append(station)
                let order = Dictionary(uniqueKeysWithValues: book.stations.enumerated().map { ($0.element.id, $0.offset) })
                book.routes[index].stations.sort { (order[$0] ?? 0) < (order[$1] ?? 0) }
            }
        }
    }

    private var removalTitle: String {
        "Remove \(workflow.name(of: pendingRemoval))?"
    }

    private var removalMessage: String {
        guard let id = pendingRemoval else { return "" }
        let attached = workflow.attached(to: id)
        var parts: [String] = []
        if !attached.entries.isEmpty { parts.append("its ways in (" + attached.entries.map(\.name).joined(separator: ", ") + ")") }
        if !attached.returns.isEmpty { parts.append("the paths back to or from it (" + attached.returns.map { $0.label.isEmpty ? "unnamed" : $0.label }.joined(separator: ", ") + ")") }
        let routes = workflow.routes.filter { $0.stations.contains(id) }.map(\.name)
        if !routes.isEmpty { parts.append("its place in " + routes.joined(separator: ", ")) }
        return parts.isEmpty ? "Nothing else on the line uses it." : "This also removes " + parts.joined(separator: ", ") + "."
    }

    private func remove(_ id: String) {
        pendingRemoval = nil
        if selected == id { selected = nil }
        edit { $0.removeStation(id) }
    }

    private func reset() {
        undo = UndoPoint(workflow: workflow, wasCustom: isCustom, done: "Graphitree's default workflow is back.")
        workflow = .standard
        isCustom = false
        selected = nil
        proposal = nil
        isDirty = true
        saveSoon()
    }

    // MARK: - Loading and saving

    private func load() async {
        let directory = model.playbookDirectory
        loadedFrom = directory
        if PlaybookFile.isUnreadable(in: directory) {
            canSave = false
            message = "Graphitree can't read \(PlaybookFile.jsonName), so this shows the default workflow and changes aren't saved. Open the Playbook to see what happened."
        }
        let book = PlaybookFile.load(from: directory)
        workflow = book.workflow ?? .standard
        isCustom = book.workflow != nil
        playbookSkills = book.skills
        backup = PlaybookBackupStore.load(for: directory)
        isLoaded = true
        // GraphitreeShots opens a station, shows a team, or shows a sample preview, with these.
        if let id = UserDefaults.standard.string(forKey: "workflowStation"), workflow.station(id) != nil { selected = id }
        if UserDefaults.standard.bool(forKey: "workflowTeam") { workflow.team.isOn = true }
        if UserDefaults.standard.bool(forKey: "workflowSample") { showSample() }
    }

    /// A preview with a made-up change, so the preview can be checked without asking a model.
    private func showSample() {
        var proposed = workflow
        let id = proposed.insertStation(named: "Design", at: min(2, proposed.stations.count))
        if let index = proposed.index(of: id) {
            proposed.stations[index].job = "Mockups and the screens' contract, before the plan."
            proposed.stations[index].gate = "you approve the mockups."
        }
        if let route = proposed.routes.indices.last { proposed.routes[route].stations.append(id) }
        proposed = proposed.cleaned().workflow
        proposal = WorkflowProposal(
            reply: "Added a Design station between Shape and Plan, and put it in the project route.",
            workflow: proposed,
            changes: WorkflowDiff.changes(from: workflow, to: proposed)
        )
        proposalBase = workflow
        request = "Add a Design station between Shape and Plan"
    }

    /// Changes the workflow and saves shortly after, so typing doesn't write the file on every key.
    private func edit(_ change: (inout Workflow) -> Void) {
        guard canSave else { return }
        change(&workflow)
        isCustom = true
        isDirty = true
        saveSoon()
    }

    private func saveSoon() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            save()
            saveTask = nil
        }
    }

    /// Writes only the workflow: playbook.json is read again first, so nothing else in it changes.
    private func save() {
        guard canSave, let loadedFrom else { return }
        guard !PlaybookFile.isUnreadable(in: loadedFrom) else {
            canSave = false
            message = "Graphitree can't read \(PlaybookFile.jsonName) any more, so this change wasn't saved. Open the Playbook to see what happened."
            return
        }
        var book = PlaybookFile.load(from: loadedFrom)
        book.workflow = isCustom ? workflow : nil
        if let error = model.savePlaybook(book, in: loadedFrom) { message = "Couldn't save the workflow: \(error)" }
        saves += 1
    }

    /// Writes the workflow on screen and its skills into a new folder inside `parent`.
    private func export(into parent: URL) {
        saveNow()
        guard let loadedFrom, !PlaybookFile.isUnreadable(in: loadedFrom) else {
            message = "Nothing was exported: Graphitree can't read \(PlaybookFile.jsonName). Open the Playbook to see what happened."
            return
        }
        let export = WorkflowFile.export(workflow, playbook: PlaybookFile.load(from: loadedFrom))
        do {
            let folder = try WorkflowFile.write(export, into: parent)
            message = WorkflowFile.summary(export, folder: folder)
        } catch {
            message = "Couldn't export the workflow: \(error.localizedDescription)"
        }
    }

    private func chooseFolder(for use: FolderUse) {
        folderUse = use
        isChoosingFolder = true
    }

    /// Puts the workflow and the Playbook's skills back as they were before an import, in one save.
    private func undoImport(_ outcome: WorkflowSkillImport.Outcome, before: [PlaybookSkill], to point: UndoPoint) {
        guard canSave, let loadedFrom, !PlaybookFile.isUnreadable(in: loadedFrom) else {
            message = "Nothing was undone: Graphitree can't read \(PlaybookFile.jsonName). Open the Playbook to see what happened."
            return
        }
        saveTask?.cancel()
        saveTask = nil
        var book = PlaybookFile.load(from: loadedFrom)
        book.skills = WorkflowSkillImport.undo(outcome, before: before, in: book.skills)
        book.workflow = point.wasCustom ? point.workflow : nil
        if let error = model.savePlaybook(book, in: loadedFrom) {
            message = "Nothing was undone: \(error)"
            return
        }
        workflow = point.workflow
        isCustom = point.wasCustom
        playbookSkills = book.skills
        isDirty = true
        saves += 1
    }

    /// Adds skills to the Playbook and names each on its station, in one save, so served repos get
    /// them at once. With `incoming`, that workflow replaces this one in the same save.
    /// playbook.json is read again first, so nothing else in it changes.
    private func addSkills(_ chosen: [WorkflowSkillImport.Found], stations: [String: String], replacing: Set<String>, incoming: Workflow?) -> String {
        let nothing = incoming == nil ? "Nothing was added" : "Nothing was imported"
        guard canSave, let loadedFrom else { return "\(nothing): the workflow can't be saved right now." }
        saveNow()
        guard !PlaybookFile.isUnreadable(in: loadedFrom) else {
            canSave = false
            return "\(nothing): Graphitree can't read \(PlaybookFile.jsonName) any more. Open the Playbook to see what happened."
        }
        var book = PlaybookFile.load(from: loadedFrom)
        let before = UndoPoint(workflow: workflow, wasCustom: isCustom)
        let skillsBefore = book.skills
        let outcome = WorkflowSkillImport.add(chosen, stations: stations, replacing: replacing, to: book, workflow: incoming ?? workflow)
        let changesLine = outcome.workflow != workflow
        book.skills = outcome.playbook.skills
        book.workflow = changesLine || isCustom ? outcome.workflow : nil
        if let error = model.savePlaybook(book, in: loadedFrom) { return "\(nothing): \(error)" }
        if changesLine {
            workflow = outcome.workflow
            isCustom = true
            // Undoing an earlier change now would take these skills off their stations too.
            undo = nil
        }
        isDirty = true
        playbookSkills = book.skills
        saves += 1
        if incoming != nil {
            let done = WorkflowSkillImport.importSummary(outcome)
            undo = UndoPoint(workflow: before.workflow, wasCustom: before.wasCustom, done: done, imported: (outcome, skillsBefore))
            message = nil
            proposal = nil
            if let selected, workflow.station(selected) == nil { self.selected = nil }
            return done
        }
        return WorkflowSkillImport.summary(outcome, stations: stations)
    }

    /// Saves an edit that's waiting, so what's served matches what's on screen.
    private func saveNow() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        save()
    }

    /// Saves anything waiting, and backs the playbook up when it's set to and something changed.
    private func finishEditing() {
        stopAsking()
        guard isLoaded else { return }
        if saveTask != nil {
            saveTask?.cancel()
            saveTask = nil
            save()
        }
        guard isDirty, canSave, backup.github, !backup.remote.isEmpty, !backup.account.isEmpty, let loadedFrom else { return }
        let model = model
        let remote = backup.remote
        let account = backup.account
        // The outcome, a stop included, lands in the graph's backup settings for next time.
        Task { _ = await model.backUpPlaybook(remote: remote, createNamed: nil, account: account, from: loadedFrom) }
    }
}

/// The panel's tabs, each with one job.
enum WorkflowTab: String, CaseIterable, Identifiable {
    case line, routes, team, skills, repos

    var id: String { rawValue }
    var title: String {
        switch self {
        case .line: return "Line"
        case .routes: return "Routes"
        case .team: return "Team"
        case .skills: return "Skills"
        case .repos: return "Repos"
        }
    }
}

/// A small dot before the text, for a list of changes.
private struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.font(.system(size: 5)).foregroundStyle(.secondary)
            configuration.title.fixedSize(horizontal: false, vertical: true)
        }
    }
}
