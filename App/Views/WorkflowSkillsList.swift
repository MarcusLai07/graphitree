import SwiftUI

/// Workflow › Skills: every skill at the place that uses it, to read, change, add and remove. Like
/// any other change to the workflow, these wait for a review before a repo gets them.
struct WorkflowSkillsList: View {
    @Environment(AppModel.self) private var model
    /// Holds the workflow and the skills on screen, with the changes that wait.
    let book: Playbook
    let edit: ((inout Playbook) -> Void) -> Void

    @State private var expanded: UUID?
    /// One that was just added. It's at the top until it's closed, so it's seen, and stays put
    /// while its name is typed.
    @State private var added: UUID?
    @State private var found: [Seeds.FoundSkill] = []
    @State private var includesShared = false

    private var workflow: Workflow { book.workflow ?? .standard }

    var body: some View {
        let groups = SkillGroups.of(workflow, skills: book.skills)
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(summary).font(.headline)
                    Text("Every repo you serve gets the skills for all work, and a station's when its own leave that station empty. New repos can get them with their starter. A change waits for your review, then reaches every repo the skill is served to.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("New Skill", systemImage: "plus") {
                    let skill = PlaybookSkill(name: "")
                    edit { $0.skills.append(skill) }
                    expanded = skill.id
                    added = skill.id
                }
                .buttonStyle(SoftButtonStyle())
            }
            if let skill = book.skills.first(where: { $0.id == added }) {
                row(.init(skill: skill)).cardSurface()
            }
            // Without any, a list of bare stations says nothing.
            if !book.skills.isEmpty || groups.contains(where: { !$0.names.isEmpty }) {
                ForEach(groups) { group($0) }
            }
            foundSection
        }
        .task { found = await model.foundSkills() }
        // GraphitreeShots opens a skill with this.
        .onChange(of: book.skills.isEmpty, initial: true) {
            guard expanded == nil, let name = UserDefaults.standard.string(forKey: "workflowSkillOpen") else { return }
            expanded = book.skills.first { $0.name == name }?.id
        }
    }

    private var summary: String {
        guard !book.skills.isEmpty else { return "No skills yet" }
        let waiting = book.skills.count { !$0.isReady }
        return "\(book.skills.count) skill\(book.skills.count == 1 ? "" : "s")" + (waiting == 0 ? "" : ", \(waiting) not ready to serve")
    }

    // MARK: A place

    private func group(_ group: SkillGroups.Group) -> some View {
        let entries = group.skills.filter { $0.id != added }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(group.title).font(.subheadline.weight(.semibold))
                if let detail = detail(group) { Text(detail).font(.caption).foregroundStyle(.secondary) }
                Spacer(minLength: 8)
                if group.place != .none {
                    AddSkillMenu(skills: book.skills, taken: group.names, place: group.title) { name in
                        editNames(at: group.place) { $0.append(name) }
                        // It's listed there from now on, still open.
                        if book.skills.first(where: { $0.id == added })?.name == name { added = nil }
                    }
                }
            }
            if !entries.isEmpty || !group.again.isEmpty || !group.missing.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        if entry.id != entries.first?.id { Rectangle().fill(Palette.hairline).frame(height: 1) }
                        row(entry, in: group)
                    }
                    if !group.again.isEmpty || !group.missing.isEmpty {
                        if !entries.isEmpty { Rectangle().fill(Palette.hairline).frame(height: 1) }
                        HStack(alignment: .top, spacing: 10) {
                            Text("Also here").font(.callout).foregroundStyle(.secondary).frame(height: 26)
                            WorkflowSkillChips(names: group.again + group.missing, skills: book.skills, workflow: workflow, place: group.title, saysWhere: false) { name in
                                editNames(at: group.place) { $0.removeAll { $0 == name } }
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                    }
                }
                .cardSurface()
            }
        }
    }

    private func detail(_ group: SkillGroups.Group) -> String? {
        switch group.place {
        case .station: return nil
        case .always: return "They hold at every station, such as house rules."
        case .none:
            // Only the lead's skill has another place and is still on no station.
            let isLeads = { (entry: SkillGroups.Entry) in !entry.also.isEmpty }
            guard group.skills.contains(where: isLeads) else { return "Not served. Only a new repo's starter can have them." }
            return "The lead's goes to the repos you serve." + (group.skills.allSatisfy(isLeads) ? "" : " The others aren't served: only a new repo's starter can have them.")
        }
    }

    private func editNames(at place: SkillGroups.Place, _ change: @escaping (inout [String]) -> Void) {
        edit { book in
            guard var workflow = book.workflow else { return }
            switch place {
            case .station(let id): if let at = workflow.index(of: id) { change(&workflow.stations[at].skills) }
            case .always: change(&workflow.always)
            case .none: break
            }
            book.workflow = workflow
        }
    }

    // MARK: A skill

    /// Without a group for one that was just added.
    private func row(_ entry: SkillGroups.Entry, in group: SkillGroups.Group? = nil) -> some View {
        let skill = entry.skill, isOpen = expanded == skill.id, name = skill.name.isEmpty ? "Untitled skill" : skill.name
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        expanded = isOpen ? nil : skill.id
                        // Closed, or another one opened, so the new one goes to its place.
                        added = nil
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right").font(.caption).foregroundStyle(.secondary).frame(width: 10).accessibilityHidden(true)
                        Text(name).font(.body.weight(.semibold).monospaced())
                        if skill.drafted { mark("draft") }
                        if skill.claudeOnly { mark("Claude Code only") }
                        if skill.reach != .everywhere { mark(skill.reach == .personal ? "personal only" : "named repos") }
                        if !skill.problems.isEmpty { mark("not ready") }
                        if !entry.also.isEmpty { Text("also \(entry.also.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary) }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(isOpen ? "Closes it" : "Opens it to read or change")
                if let group, group.place != .none {
                    Button("Take \(name) off \(group.title)", systemImage: "xmark") {
                        editNames(at: group.place) { $0.removeAll { $0 == skill.name } }
                    }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .help("Take it off here. The skill itself stays.")
                }
            }
            if !isOpen, !skill.description.isEmpty {
                Text(skill.description).font(.caption).foregroundStyle(.secondary).lineLimit(2).padding(.leading, 18)
            }
            if isOpen { editor(skill).padding(.leading, 18) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func mark(_ text: String) -> some View {
        Text(text).font(.caption2.weight(.medium)).padding(.horizontal, 6).padding(.vertical, 2)
            .background(Color.white.opacity(0.08), in: Capsule()).foregroundStyle(Palette.gold)
    }

    @ViewBuilder
    private func editor(_ skill: PlaybookSkill) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            labelled("Name", detail: "Also its folder: lowercase letters, digits and hyphens.") {
                SkillNameField(name: skill.name, isTaken: { book.isNameTaken($0, except: skill.id) }) { typed, before in
                    edit { $0.renameSkill(skill.id, typed: typed, before: before) }
                }
            }
            labelled("Description", detail: "What it does and when to use it. Tools read this to decide whether to load it.") {
                TextField("Writes release notes from the commits since the last tag. Use when preparing a release.", text: binding(skill.id, \.description), axis: .vertical)
                    .textFieldStyle(.roundedBorder).lineLimit(2...5)
            }
            labelled("Instructions", detail: "The rest of SKILL.md, in markdown.") {
                TextEditor(text: binding(skill.id, \.body))
                    .accessibilityLabel("Instructions")
                    .font(.callout.monospaced())
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 140, maxHeight: 320)
                    .padding(6)
                    .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 12) {
                Picker("Goes to", selection: binding(skill.id, \.reach)) {
                    ForEach(PlaybookSkill.Reach.allCases) { Text($0.title).tag($0) }
                }
                .frame(width: 260)
                Toggle("Claude Code only", isOn: binding(skill.id, \.claudeOnly))
                    .help("Written for Claude Code alone, so it goes in .claude/skills/ where other tools don't look")
            }
            if skill.reach == .repos {
                TextField("Projects, such as personal/kiln, personal/ledger", text: Binding(
                    get: { skill.repos.joined(separator: ", ") },
                    set: { value in update(skill.id) { $0.repos = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } } }
                ))
                .textFieldStyle(.roundedBorder)
            }
            filesEditor(skill)
            if !skill.source.isEmpty {
                Text("Adopted from \(skill.source).").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(skill.problems + (!skill.name.isEmpty && book.isNameTaken(skill.name, except: skill.id) ? ["Another skill has this name, and repos get the first in your list."] : []), id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(Palette.gold)
            }
            HStack {
                if skill.drafted {
                    Text("Written by AI or copied from a repo. Check that it fits any repo, then mark it checked: drafts don't go into repos.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Mark Checked") { update(skill.id) { $0.drafted = false } }.disabled(!skill.problems.isEmpty)
                }
                Spacer()
                Button("Remove", systemImage: "trash", role: .destructive) {
                    edit { $0.removeSkill(skill.id) }
                }
            }
        }
    }

    private func filesEditor(_ skill: PlaybookSkill) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Other files").font(.caption.weight(.semibold))
                Text("Scripts or references the instructions point to.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Add File") { update(skill.id) { $0.files.append(SkillFile(path: "", text: "")) } }.controlSize(.small)
            }
            ForEach(Array(skill.files.enumerated()), id: \.offset) { index, _ in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        TextField("scripts/check.sh", text: Binding(
                            get: { book.skills.first { $0.id == skill.id }?.files[safe: index]?.path ?? "" },
                            set: { value in update(skill.id) { if $0.files.indices.contains(index) { $0.files[index].path = value } } }
                        ))
                        .textFieldStyle(.roundedBorder).font(.caption.monospaced())
                        Button("Remove File", systemImage: "minus.circle") { update(skill.id) { if $0.files.indices.contains(index) { $0.files.remove(at: index) } } }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                    TextEditor(text: Binding(
                        get: { book.skills.first { $0.id == skill.id }?.files[safe: index]?.text ?? "" },
                        set: { value in update(skill.id) { if $0.files.indices.contains(index) { $0.files[index].text = value } } }
                    ))
                    .font(.caption.monospaced())
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 60, maxHeight: 160)
                    .padding(4)
                    .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    private func labelled(_ title: String, detail: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.caption.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            content()
        }
    }

    private func binding<Value>(_ id: UUID, _ path: WritableKeyPath<PlaybookSkill, Value>) -> Binding<Value> {
        Binding(
            get: { book.skills.first { $0.id == id }?[keyPath: path] ?? PlaybookSkill(name: "")[keyPath: path] },
            set: { value in update(id) { $0[keyPath: path] = value } }
        )
    }

    private func update(_ id: UUID, _ change: @escaping (inout PlaybookSkill) -> Void) {
        edit { book in
            guard let index = book.skills.firstIndex(where: { $0.id == id }) else { return }
            change(&book.skills[index])
        }
    }

    // MARK: Found in the repos

    @ViewBuilder
    private var foundSection: some View {
        let known = Set(book.skills.map(\.name))
        let own = found.filter { !$0.isShared }
        let shared = found.filter(\.isShared)
        if !found.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("In your repos")
                    .font(.caption.weight(.semibold)).tracking(0.8).textCase(.uppercase).foregroundStyle(Palette.gold.opacity(0.85))
                Text("Skills your repos wrote for themselves. Adopting one adds a draft to check before it goes anywhere.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(own) { foundRow($0, isKnown: known.contains($0.name)) }
                if !shared.isEmpty {
                    Toggle("Include \(shared.count) from shared repos, for a review of the whole graph", isOn: $includesShared)
                        .font(.caption)
                    if includesShared {
                        Text("Only the name comes over: write a generic version before it can go into a repo.")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(shared) { foundRow($0, isKnown: known.contains($0.name)) }
                    }
                }
            }
            .modifier(RowCard())
        }
    }

    private func foundRow(_ skill: Seeds.FoundSkill, isKnown: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(skill.name).font(.callout.monospaced())
                    Text(skill.project).font(.caption).foregroundStyle(.secondary)
                    if skill.isShared { mark("shared repo") }
                }
                if !skill.description.isEmpty, !skill.isShared {
                    Text(skill.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            Button(isKnown ? "You Have It" : "Adopt") {
                let draft = Seeds.adopt(skill)
                edit { $0.skills.append(draft) }
                // On no station, so it opens just above this list.
                expanded = draft.id
            }
            .disabled(isKnown)
            .controlSize(.small)
        }
    }
}

/// A skill's name as it's typed. The skill has it as soon as it can, and a line says when it can't.
private struct SkillNameField: View {
    let name: String
    let isTaken: (String) -> Bool
    /// What's typed, and the name the skill had when the typing started.
    let rename: (String, String) -> Void

    @State private var text: String
    @State private var before: String
    @FocusState private var isFocused: Bool

    init(name: String, isTaken: @escaping (String) -> Bool, rename: @escaping (String, String) -> Void) {
        (self.name, self.isTaken, self.rename) = (name, isTaken, rename)
        _text = State(initialValue: name)
        _before = State(initialValue: name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("release-notes", text: $text)
                .textFieldStyle(.roundedBorder).font(.body.monospaced())
                .focused($isFocused)
                .onChange(of: text) { if text != name { rename(text, before) } }
                .onChange(of: isFocused) {
                    if isFocused { before = name } else if PlaybookSkill.suggestedName(text) == name { text = name }
                }
                // Renamed in another window, or discarded.
                .onChange(of: name) { if !isFocused { text = name } }
            if let note { Text(note).font(.caption).foregroundStyle(Palette.gold) }
        }
    }

    private var note: String? {
        let typed = PlaybookSkill.suggestedName(text), still = name.isEmpty ? "this one has none yet" : "this one is still \(name)"
        guard text != name, typed != name else { return nil }
        return typed.isEmpty ? "A skill needs a name, so \(still)." : isTaken(typed) ? "Another skill is called \(typed), so \(still)." : nil
    }
}

/// A menu of the skills a place doesn't have yet.
struct AddSkillMenu: View {
    let skills: [PlaybookSkill]
    let taken: Set<String>
    let place: String
    let add: (String) -> Void

    var body: some View {
        let addable = skills.filter { !taken.contains($0.name) && PlaybookSkill.isValidName($0.name) }
        if !addable.isEmpty {
            Menu {
                ForEach(addable) { skill in
                    Button(skill.drafted ? "\(skill.name) (draft)" : skill.name) { add(skill.name) }
                }
            } label: {
                // On the label: a menu leaves out a name that's put on itself.
                Label("Add Skill", systemImage: "plus").accessibilityLabel("Add a skill to \(place)")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }
}

/// Skill names, each opening its details, with an × to take it off, and a menu to add one.
struct WorkflowSkillChips: View {
    let names: [String]
    let skills: [PlaybookSkill]
    let workflow: Workflow
    let place: String
    var saysWhere = true
    /// Nil leaves the menu out.
    var add: ((String) -> Void)?
    let remove: (String) -> Void

    /// The one whose details are open.
    @State private var open: String?

    var body: some View {
        let byName = Dictionary(skills.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        FlowLayout(spacing: 6) {
            ForEach(names, id: \.self) { name in chip(name, skill: byName[name]) }
            // As tall as the chips beside it.
            if let add { AddSkillMenu(skills: skills, taken: Set(names), place: place, add: add).frame(height: 26) }
        }
    }

    private func chip(_ name: String, skill: PlaybookSkill?) -> some View {
        let note = skill == nil ? "no such skill" : skill?.drafted == true ? "draft" : skill?.isReady == false ? "not ready" : nil
        return HStack(spacing: 0) {
            Button { open = name } label: {
                HStack(spacing: 5) {
                    Text(name)
                    if let note { Text(note).foregroundStyle(Palette.coral) }
                }
                .padding(.leading, 10)
                .padding(.trailing, 4)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .help(skill == nil ? "You have no skill with this name, so it isn't served." : note == nil ? "See what \(name) does" : "See what \(name) does. It isn't served while it's \(note == "draft" ? "a draft" : "not ready").")
            Button { remove(name) } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
                    .padding(.trailing, 10)
                    .frame(height: 26)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Take \(name) off \(place)")
            .help("Take \(name) off \(place)")
        }
        .buttonStyle(.plain)
        .background(Color.white.opacity(0.07), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08)))
        .popover(isPresented: Binding(get: { open == name }, set: { if !$0, open == name { open = nil } }), arrowEdge: .bottom) {
            WorkflowSkillCard(name: name, skill: skill, workflow: workflow, saysWhere: saysWhere)
        }
    }
}
