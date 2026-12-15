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

/// How a team works: how many workers, where it may split, what runs them, and how it's led.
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
            if hasLanes {
                row("Lane workers run in", note: team.leadSkill == nil && (team.host == .herdr || team.host == .sessions)
                    ? "Graphitree's short instructions use subagents. \(team.host.title) need a skill that knows how to run them: pick one below."
                    : nil) {
                    Picker("Lane workers run in", selection: Binding(get: { team.host }, set: { host in edit { $0.team.host = host } })) {
                        ForEach(WorkflowTeam.Host.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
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
