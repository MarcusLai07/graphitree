import SwiftUI

/// The switch between one session and a team. Team and Repos both show it.
struct WorkflowModePicker: View {
    let workflow: Workflow
    let edit: ((inout Workflow) -> Void) -> Void

    var body: some View {
        Picker("Work mode", selection: Binding(get: { workflow.team.isOn }, set: { on in edit { $0.team.isOn = on } })) {
            Text("One session").tag(false)
            Text("Team").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    /// What a repo that isn't set apart runs as.
    static func defaultTitle(_ workflow: Workflow) -> String { workflow.team.isOn ? "Default (Team)" : "Default (One session)" }
}

/// One session or a team, and what that means.
struct WorkflowModeRow: View {
    let workflow: Workflow
    let edit: ((inout Workflow) -> Void) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            WorkflowModePicker(workflow: workflow, edit: edit)
            Text(workflow.team.isOn
                 ? "The session you open leads. It splits a station's work between workers when that pays, and joins what they bring back."
                 : "One session does all the work, station by station.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

/// How a team works: how many workers, where it may split, where they open, what each role runs on,
/// and how it's led.
struct WorkflowTeamSettings: View {
    let workflow: Workflow
    let playbookSkills: [PlaybookSkill]
    /// Where the connected AIs keep their settings.
    let home: String
    let edit: ((inout Workflow) -> Void) -> Void

    /// What this Mac can offer, read when the tab opens and each time the person comes back to it.
    @State private var choices: WorkflowChoices?
    /// Who ran on what before Use Suggested, to go back to while the suggested table is untouched.
    @State private var before: WorkflowTeam?

    private var team: WorkflowTeam { workflow.team }
    /// Until it's read, every place and Claude's models, so nothing set looks missing.
    private var offered: WorkflowChoices { choices ?? WorkflowChoices(models: [], hasHerdr: true, hasClaudeApp: true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            row("Most workers at once") {
                Stepper(value: Binding(get: { team.workers }, set: { count in edit { $0.team.workers = count } }), in: WorkflowTeam.workerRange) {
                    Text("\(team.workers)").monospacedDigit().frame(minWidth: 14, alignment: .trailing)
                }
                .fixedSize()
            }
            row("Where it may split", note: workflow.splitStations.isEmpty
                ? "No station may split, so the work stays in one session."
                : "Read-only workers look things up and report. Lane workers each build their part in a worktree of their own.") {
                FlowLayout(spacing: 6) {
                    ForEach(workflow.splitStations) { station in splitMenu(station) }
                    let others = workflow.stations.filter { $0.split == .never }
                    if !others.isEmpty {
                        Menu {
                            ForEach(others) { station in
                                Menu(station.name) {
                                    Button(WorkflowSplit.read.title) { set(.read, station.id) }
                                    Button(WorkflowSplit.lanes.title) { set(.lanes, station.id) }
                                }
                            }
                        } label: {
                            Label("Add Station", systemImage: "plus")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .frame(height: 24)
                    }
                }
            }
            row("Where workers open", note: team.host.about) {
                Picker("Where workers open", selection: Binding(get: { team.host }, set: { host in edit { $0.team.host = host } })) {
                    ForEach(offered.hosts(keeping: team.host)) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            row("Who runs on what") {
                rolesTable
                if team.isSuggested(claudeApp: offered.hasClaudeApp) {
                    if let before {
                        Button("Undo Suggested") {
                            edit { workflow in WorkflowRole.allCases.forEach { workflow.team.set($0, to: before.runsOn($0)) } }
                            self.before = nil
                        }
                        .buttonStyle(SoftButtonStyle())
                        .help("Puts back who ran on what before Use Suggested")
                        .padding(.top, 4)
                    }
                } else if offered.models.contains(where: { $0.ai == .claude }) {
                    Button("Use Suggested") {
                        before = team
                        edit { $0.team.useSuggested(claudeApp: offered.hasClaudeApp) }
                    }
                    .buttonStyle(SoftButtonStyle())
                    .help("Fills in a starting point from small tests: Opus where a miss costs most, Sonnet for building\(offered.hasClaudeApp ? ", and Designers in the Claude app" : ""). You can change any of it.")
                    .padding(.top, 4)
                }
                ForEach(choices?.notes(for: workflow) ?? [], id: \.self) { note in
                    Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            row("How to lead", note: leadNote) {
                Picker("How to lead", selection: Binding(get: { team.leadSkill }, set: { skill in edit { $0.team.leadSkill = skill } })) {
                    Text("Graphitree's short instructions").tag(String?.none)
                    let names = playbookSkills.filter { PlaybookSkill.isValidName($0.name) }.map(\.name)
                    ForEach(names, id: \.self) { Text($0).tag(String?.some($0)) }
                    if let skill = team.leadSkill, !names.contains(skill) { Text("\(skill) (not in the Playbook)").tag(String?.some(skill)) }
                }
                .labelsHidden()
                .fixedSize()
            }
            Label("A team costs more. In tests, a read-only split used about three times the tokens of one session, and a two-lane build one and a half to two times, in about the same time.", systemImage: "gauge.with.dots.needle.67percent")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .task { await look() }
        // A tool is installed, connected or run for the first time outside this window.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await look() } }
    }

    private func look() async {
        let home = home
        choices = await Task.detached { WorkflowChoices.read(home: home) }.value
    }

    /// The roles this team can have, each with where it opens, its model and its effort.
    private var rolesTable: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 7) {
            GridRow {
                Text("Role")
                Text("Opens in")
                Text("Model")
                Text("Effort")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ForEach(workflow.teamRoles) { role in
                GridRow {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(role.title)
                        Text(job(role)).font(.caption).foregroundStyle(.secondary)
                    }
                    placeCell(role)
                    modelMenu(role)
                    effortMenu(role)
                }
            }
        }
    }

    private func job(_ role: WorkflowRole) -> String {
        switch role {
        case .lead: return "Decides, checks and joins"
        case .scout: return "Looks things up"
        case .builder: return "Builds a lane"
        case .designer: return "Builds what people see"
        case .reviewer: return "Checks a change"
        }
    }

    @ViewBuilder private func placeCell(_ role: WorkflowRole) -> some View {
        let places = offered.places(for: role, in: team)
        if role == .lead {
            Text("Where you open it").font(.callout).foregroundStyle(.secondary)
        } else if places.isEmpty {
            Text(team.host(of: role).title).font(.callout).foregroundStyle(.secondary)
                .help("\(role.title) is on a different AI from the lead, and only Herdr can run it.")
        } else {
            Picker("\(role.title) opens in", selection: Binding(get: { offered.place(of: role, in: team) }, set: { host in change(role) { $0.host = host } })) {
                ForEach(places, id: \.host) { place in
                    Text(place.title).tag(place.host)
                    if place.host == nil { Divider() }
                }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    /// The connected AIs' models, under each AI's name.
    private func modelMenu(_ role: WorkflowRole) -> some View {
        let model = team.runsOn(role).model
        let connected = offered.models(for: role, in: team)
        return Picker("\(role.title)'s model", selection: Binding(get: { model }, set: { model in edit { $0.team.setModel(model, for: role, choices: offered) } })) {
            Text(unset(role)).tag(WorkflowModel?.none)
            ForEach(connected, id: \.ai) { connected in
                Section(connected.ai.title) {
                    ForEach(connected.options, id: \.model) { Text($0.model.title).tag(WorkflowModel?.some($0.model)) }
                }
            }
            // One that's set and can't be picked here still shows.
            if let model, !connected.contains(where: { $0.options.contains { $0.model == model } }) {
                Text(choices == nil ? model.title : "\(model.title) (\(offered.option(model) == nil ? "not here" : "needs Herdr"))").tag(WorkflowModel?.some(model))
            }
        }
        .labelsHidden()
        .fixedSize()
    }

    /// The efforts of the model the role runs on.
    private func effortMenu(_ role: WorkflowRole) -> some View {
        let effort = team.runsOn(role).effort
        let efforts = offered.efforts(for: role, in: team)
        return Picker("\(role.title)'s effort", selection: Binding(get: { effort }, set: { effort in change(role) { $0.effort = effort } })) {
            Text(unset(role)).tag(WorkflowRunsOn.Effort?.none)
            Divider()
            ForEach(efforts) { Text($0.title).tag(WorkflowRunsOn.Effort?.some($0)) }
            if let effort, !efforts.contains(effort) { Text("\(effort.title) (not here)").tag(WorkflowRunsOn.Effort?.some(effort)) }
        }
        .labelsHidden()
        .fixedSize()
    }

    private func unset(_ role: WorkflowRole) -> String { role == .lead ? "Not set" : "Same as lead" }

    private func change(_ role: WorkflowRole, _ change: @escaping (inout WorkflowRunsOn) -> Void) {
        edit { workflow in
            var set = workflow.team.runsOn(role)
            change(&set)
            workflow.team.set(role, to: set)
        }
    }

    private var leadNote: String? {
        guard let name = team.leadSkill else { return nil }
        guard let skill = playbookSkills.first(where: { $0.name == name }) else {
            return "\(name) isn't in the Playbook, so sessions get Graphitree's short instructions."
        }
        return skill.isReady ? "Linked into every served repo it's for." : "\(name) isn't ready yet, so sessions get Graphitree's short instructions. Check it in Playbook › Skills."
    }

    private func splitMenu(_ station: WorkflowStation) -> some View {
        Menu {
            Picker(station.name, selection: Binding(get: { station.split }, set: { set($0, station.id) })) {
                ForEach(WorkflowSplit.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text("\(station.name): \(station.split.short)")
        }
        .fixedSize()
        .help("How a team may split \(station.name)")
    }

    private func set(_ split: WorkflowSplit, _ id: String) {
        edit { book in
            if let index = book.index(of: id) { book.stations[index].split = split }
        }
    }

    private func row(_ title: String, note: String? = nil, @ViewBuilder content: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title).font(.callout.weight(.semibold)).frame(width: 150, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                content()
                if let note {
                    Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }
}
