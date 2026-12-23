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

/// How a team works: how many workers, where it may split, what each role runs on, and how it's led.
struct WorkflowTeamSettings: View {
    let workflow: Workflow
    let playbookSkills: [PlaybookSkill]
    let edit: ((inout Workflow) -> Void) -> Void

    private var team: WorkflowTeam { workflow.team }
    private var hasLanes: Bool { workflow.splitStations.contains { $0.split == .lanes } }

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
            row("Who runs on what") {
                rolesTable
                if !team.isSuggested {
                    Button("Use Suggested") { edit { $0.team.useSuggested() } }
                        .buttonStyle(SoftButtonStyle())
                        .help("Fills in a starting point from small tests: Opus where a miss costs most, Sonnet for building. You can change any of it.")
                        .padding(.top, 4)
                }
                ForEach(team.placeNotes(hasLanes: hasLanes), id: \.self) { note in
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
    }

    /// The roles this team can have, each with where it runs, its model and its effort.
    private var rolesTable: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 7) {
            GridRow {
                Text("Role")
                Text("Runs in")
                Text("Model")
                Text("Effort")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ForEach(WorkflowRole.allCases.filter(canHave)) { role in
                GridRow {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(role.title)
                        Text(job(role)).font(.caption).foregroundStyle(.secondary)
                    }
                    placeCell(role)
                    level("\(role.title)'s model", unset: role == .lead ? "Not set" : "Same as lead", value: team.runsOn(role).model, title: \.title) { model in
                        edit { $0.team.set(role, to: WorkflowRunsOn(model: model, effort: $0.team.runsOn(role).effort)) }
                    }
                    level("\(role.title)'s effort", unset: role == .lead ? "Not set" : "Same as lead", value: team.runsOn(role).effort, title: \.title) { effort in
                        edit { $0.team.set(role, to: WorkflowRunsOn(model: $0.team.runsOn(role).model, effort: effort)) }
                    }
                }
            }
        }
    }

    private func canHave(_ role: WorkflowRole) -> Bool {
        switch role {
        case .lead: return true
        case .scout, .reviewer: return workflow.splitStations.contains { $0.split == .read }
        case .builder, .designer: return hasLanes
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
        switch role {
        case .lead: Text("Where you open it").font(.callout).foregroundStyle(.secondary)
        case .scout, .reviewer: Text(WorkflowTeam.Host.subagents.title).font(.callout).foregroundStyle(.secondary)
        case .builder:
            Picker("Builder runs in", selection: Binding(get: { team.host }, set: { host in edit { $0.team.host = host } })) {
                ForEach(WorkflowTeam.Host.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        case .designer:
            Picker("Designer runs in", selection: Binding(get: { team.designerHost }, set: { host in edit { $0.team.designerHost = host } })) {
                Text("Same as Builder").tag(WorkflowTeam.Host?.none)
                ForEach(WorkflowTeam.Host.allCases) { Text($0.title).tag(WorkflowTeam.Host?.some($0)) }
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    private func level<Level: CaseIterable & Identifiable & Hashable>(_ label: String, unset: String, value: Level?, title: @escaping (Level) -> String, set: @escaping (Level?) -> Void) -> some View {
        Picker(label, selection: Binding(get: { value }, set: set)) {
            Text(unset).tag(Level?.none)
            ForEach(Array(Level.allCases)) { Text(title($0)).tag(Level?.some($0)) }
        }
        .labelsHidden()
        .fixedSize()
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
