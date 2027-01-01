import SwiftUI

/// Notes: what AI tools have learned about each project, wherever it's kept. Anything that changes
/// a file asks first, where it was pressed.
struct NotesView: View {
    /// What it shows, as plain values, so a picture can show any state.
    struct Status {
        var rows: [NotesRow]
        /// A kept folder's notes, the last changed first.
        var notes: (_ place: String) -> [Note]
        /// The projects someone can pick for notes from a folder that moved.
        var projects: [String]
        /// Projects whose settings no longer lead to their notes, so Claude can't find them.
        var brokenLines: [String]
        /// Folders of notes that nothing is known about.
        var strays: [String]
        /// Why notes can't be kept here yet, or nil.
        var unavailable: String?
        /// What went wrong last.
        var problems: [String]
        var isWorking: Bool
        var ownRules: OwnRules.State = .none
        var rulesToKnow: String?
        /// The Playbook's How You Work parts, as (id, title).
        var parts: [(id: String, title: String)]
        /// Whether a note's line is in the Playbook already.
        var isInPlaybook: (Note) -> Bool
    }

    struct Actions {
        /// The project is the row's own, or the one picked for notes from a folder that moved.
        var move: (NotesRow, _ project: String) -> Void
        var moveAll: () -> Void
        /// Says whose a place's notes are that were nobody's.
        var give: (_ place: String, _ project: String) -> Void
        /// Takes the line out of a copy of a project's repo.
        var takeLine: (_ project: String, _ place: String) -> Void
        var putBack: (_ place: String) -> Void
        var removeOldCopies: (_ place: String) -> Void
        var delete: (Note, _ place: String) -> Void
        var open: (Note) -> Void
        var showInFinder: (_ place: String) -> Void
        var fixLines: () -> Void
        var addMissingLines: (_ place: String) -> Void
        /// Shows what a clean-up does, and the ways to start it.
        var cleanUp: (NotesRow, _ place: String) -> Void
        /// Gives back what went wrong, or nil.
        var addToPlaybook: (_ line: String, _ part: String) -> String?
        /// The owner opened a project's notes, so they aren't new any more.
        var opened: (_ place: String) -> Void
        var moveOwnRules: () -> Void
        var putBackOwnRules: () -> Void
    }

    let status: Status
    let actions: Actions

    /// The button that's waiting for a yes.
    private enum Question: Equatable {
        case move(String), moveAll, putBack(String), takeLine(String), removeCopies, delete(URL), moveRules, putBackRules
    }

    private struct Adding {
        var file: URL
        var line: String
        var part: String?
        var problem: String?
    }

    @State private var openPlace: String?
    /// How many were new when it was opened, so their marks stay while it's open.
    @State private var newWhenOpened = 0
    @State private var question: Question?
    @State private var adding: Adding?
    /// The project picked for each folder that moved, by its row.
    @State private var picks: [String: String] = [:]
    @State private var showsStaying = false

    private var canChange: Bool { status.unavailable == nil }

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Notes", subtitle: NotesPage.subtitle) {
                if canChange, !NotesPage.moveAll(status.rows).isEmpty {
                    Button("Move All…") { question = .moveAll }
                        .buttonStyle(SoftButtonStyle())
                        .disabled(status.isWorking)
                }
            }
            hairline
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    notices
                    if question == .moveAll {
                        confirmation(NotesPage.askMoveAll(status.rows), confirm: "Move All", action: actions.moveAll)
                    }
                    // With no list of projects to be above General in, it has a card of its own.
                    if NotesPage.groups(status.rows).projects.isEmpty, status.ownRules != .none { rulesRow.modifier(RowCard(padding: 0)) }
                    if !status.rows.isEmpty { lists } else if !status.isWorking { emptyCard }
                }
                .disabled(status.isWorking)
                .padding(18)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear(perform: launchOptions)
    }

    private var hairline: some View { Rectangle().fill(Palette.hairline).frame(height: 1) }

    // MARK: - At the top

    @ViewBuilder
    private var notices: some View {
        if status.isWorking {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Working…").font(.callout).foregroundStyle(.secondary)
            }
        }
        if let why = status.unavailable {
            warning(why, color: Palette.gold)
        }
        if let broken = NotesPage.broken(status.brokenLines) {
            HStack(spacing: 12) {
                warning(broken)
                Spacer(minLength: 0)
                Button("Fix", action: actions.fixLines).buttonStyle(GoldButtonStyle())
            }
            .modifier(RowCard())
        }
        if let words = status.ownRules.warning { warning(words, color: rulesColor) }
        ForEach(status.strays, id: \.self) { folder in
            HStack(spacing: 12) {
                warning(NotesPage.stray(folder), color: Palette.gold)
                Spacer(minLength: 0)
                Button("Show in Finder") { actions.showInFinder(folder) }.buttonStyle(SoftButtonStyle())
            }
            .modifier(RowCard())
        }
        ForEach(status.problems, id: \.self) { warning($0) }
    }

    private func warning(_ words: String, color: Color = Palette.coral) -> some View {
        Label(words, systemImage: "exclamationmark.triangle")
            .font(.callout)
            .foregroundStyle(color)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var emptyCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("No notes yet").font(.title3.weight(.semibold))
            ForEach(NotesPage.empty, id: \.self) {
                Text($0).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(RowCard(padding: 16))
    }

    // MARK: - The lists

    @ViewBuilder
    private var lists: some View {
        let groups = NotesPage.groups(status.rows)
        if !groups.projects.isEmpty {
            // "changed today" stays true while the panel is open.
            TimelineView(.everyMinute) { context in
                // Your own rules sit above General, or at the end when there's no General.
                let general = groups.projects.first { NotesPage.project(of: $0) == "" }?.id
                card(groups.projects) { row in
                    if row.id == general, status.ownRules != .none {
                        rulesRow
                        hairline
                    }
                    projectRow(row, now: context.date)
                    if general == nil, row.id == groups.projects.last?.id, status.ownRules != .none {
                        hairline
                        rulesRow
                    }
                }
            }
        }
        if !groups.moved.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("From folders that moved").font(.headline).accessibilityAddTraits(.isHeader)
                Text("Choose which project each of these belongs to.").font(.caption).foregroundStyle(.secondary)
                card(groups.moved) { movedRow($0) }
            }
        }
        if !groups.staying.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Button { showsStaying.toggle() } label: {
                    HStack(spacing: 8) {
                        chevron(isOpen: showsStaying)
                        Text(NotesPage.staying(groups.staying.count)).font(.callout.weight(.medium))
                    }
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showsStaying { card(groups.staying) { stayingRow($0) } }
            }
        }
    }

    private func card<Row: View>(_ rows: [NotesRow], @ViewBuilder row: @escaping (NotesRow) -> Row) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { item in
                row(item)
                if item.id != rows.last?.id { hairline }
            }
        }
        .modifier(RowCard(padding: 0))
    }

    private func chevron(isOpen: Bool) -> some View {
        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .frame(width: 12)
            .accessibilityHidden(true)
    }

    // MARK: - Your own rules

    /// What's wrong with where Claude looks for them. Gold is for after a restore, where nothing broke.
    private var rulesColor: Color { if case .notTold = status.ownRules { Palette.gold } else { Palette.coral } }

    private var rulesRow: some View {
        let state = status.ownRules
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Color.clear.frame(width: 12, height: 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(OwnRules.title).font(.callout.weight(.medium))
                    Text(state.sentence).font(.caption).foregroundStyle(state.warning == nil ? .secondary : rulesColor).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if canChange {
                    if state.canMove {
                        Button("Move…") { question = .moveRules }
                            .buttonStyle(SoftButtonStyle())
                            .accessibilityLabel("Move your own rules")
                    }
                    if state.canPutBack {
                        Button("Put Back…") { question = .putBackRules }
                            .buttonStyle(SoftButtonStyle())
                            .accessibilityLabel("Put your own rules back")
                    }
                }
            }
            if question == .moveRules { confirmation([state.askMove, status.rulesToKnow].compactMap { $0 }.joined(separator: " "), confirm: "Move", action: actions.moveOwnRules) }
            if question == .putBackRules { confirmation(state.askPutBack, confirm: "Put Back", action: actions.putBackOwnRules) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - A project

    /// The folder a kept row's notes are in.
    private func keptPlace(_ row: NotesRow) -> String? {
        if case .kept(let place) = row.state { return place }
        return nil
    }

    @ViewBuilder
    private func projectRow(_ row: NotesRow, now: Date) -> some View {
        let name = NotesPage.name(row), place = keptPlace(row)
        let isOpen = place != nil && place == openPlace
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button { toggle(row) } label: {
                    HStack(spacing: 10) {
                        if place != nil { chevron(isOpen: isOpen) } else { Color.clear.frame(width: 12, height: 1) }
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(name.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                                if let folder = name.folder { Text(folder).font(.caption).foregroundStyle(.tertiary) }
                            }
                            rowDetail(row)
                        }
                        Spacer(minLength: 8)
                        Group {
                            Text(NotesPage.count(row.count)).monospacedDigit().frame(width: 64, alignment: .leading)
                            Text(NotesPage.changed(row.changed, now: now) ?? "").frame(width: 156, alignment: .leading)
                            Text(NotesPage.place(row.state))
                                .foregroundStyle(place != nil ? Palette.jade : .secondary)
                                .frame(width: 78, alignment: .leading)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(place != nil)
                .accessibilityRemoveTraits(place == nil ? .isButton : [])
                .accessibilityHint(place == nil ? "" : isOpen ? "Hides its notes" : "Shows its notes")
                // Keeps its width with no button in it, so the columns line up.
                ZStack(alignment: .trailing) {
                    Color.clear.frame(height: 1)
                    if canChange, NotesPage.canMove(row) {
                        Button("Move") { question = .move(row.id) }
                            .buttonStyle(SoftButtonStyle())
                            .accessibilityLabel("Move the notes of \(name.name)")
                    }
                }
                .frame(width: 56, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            // Across the whole row: a reason can be a long path.
            if let problem = row.problem {
                Text(problem).font(.caption).foregroundStyle(Palette.coral).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 34)
                    .padding([.trailing, .bottom], 12)
            }
            if let place {
                ForEach(row.holders, id: \.self) { copy in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(NotesPage.copy(copy)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if canChange { Button("Take Settings Out…") { question = .takeLine(copy) }.buttonStyle(SoftButtonStyle()) }
                        }
                        if question == .takeLine(copy) {
                            confirmation(NotesPage.askTakeLine(copy), confirm: "Take Settings Out") { actions.takeLine(copy, place) }
                        }
                    }
                    .padding(.leading, 34)
                    .padding([.trailing, .bottom], 12)
                }
            }
            if question == .move(row.id), let project = NotesPage.project(of: row) {
                confirmation(NotesPage.askMove(row, to: project), confirm: "Move") { actions.move(row, project) }
                    .padding([.horizontal, .bottom], 12)
            }
            if isOpen, let place { opened(row, place: place) }
        }
    }

    @ViewBuilder
    private func rowDetail(_ row: NotesRow) -> some View {
        if NotesPage.project(of: row) == "" {
            Text(NotesPage.generalMeans).font(.caption).foregroundStyle(.secondary)
        }
        let news = [NotesPage.new(row.new), NotesPage.waiting(row)].compactMap { $0 }
        if !news.isEmpty {
            Text(news.joined(separator: " · ")).font(.caption).foregroundStyle(Palette.gold)
        }
        if let why = row.due.words { Text(why).font(.caption).foregroundStyle(Palette.gold) }
    }

    // MARK: - A project that's open

    private func opened(_ row: NotesRow, place: String) -> some View {
        let notes = status.notes(place)
        return VStack(alignment: .leading, spacing: 10) {
            hairline
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(NotesPage.index(lines: row.indexLines)).monospacedDigit()
                        .foregroundStyle(row.isIndexNearLimit ? Palette.gold : .secondary)
                    if let near = NotesPage.indexWarning(row) { Text(near).foregroundStyle(Palette.gold) }
                }
                .font(.caption)
                Spacer(minLength: 8)
                Button("Show in Finder") { actions.showInFinder(place) }.buttonStyle(SoftButtonStyle())
                if canChange {
                    if row.hasOldCopies {
                        Button("Remove Old Copies…") { question = .removeCopies }.buttonStyle(SoftButtonStyle())
                    }
                    if row.canCleanUp { Button("Clean Up…") { actions.cleanUp(row, place) }.buttonStyle(SoftButtonStyle()) }
                    Button("Put Back…") { question = .putBack(place) }.buttonStyle(SoftButtonStyle())
                }
            }
            if question == .putBack(place) {
                confirmation(NotesPage.askPutBack(row), confirm: "Put Back") { actions.putBack(place) }
            }
            if question == .removeCopies {
                confirmation(NotesPage.askRemoveCopies(row), confirm: "Move to Trash") { actions.removeOldCopies(place) }
            }
            if row.unlisted > 0 {
                HStack(spacing: 8) {
                    warning(NotesPage.unlisted(row.unlisted), color: Palette.gold)
                    Spacer(minLength: 0)
                    Button("Add Lines") { actions.addMissingLines(place) }.buttonStyle(SoftButtonStyle())
                }
            }
            FoldedRows(items: Array(notes.enumerated()), id: \.element.file, limit: 12) { index, note in
                noteRow(note, place: place, isNew: index < newWhenOpened)
            }
            .background(Color.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding([.horizontal, .bottom], 12)
    }

    private func noteRow(_ note: Note, place: String, isNew: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Button(note.name) { actions.open(note) }
                            .buttonStyle(.plain)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help("Open in your editor")
                        ForEach(NotesPage.marks(note, isNew: isNew), id: \.self) { mark in
                            Text(mark)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(mark == "New" ? Palette.gold : .secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(0.07), in: Capsule())
                                .fixedSize()
                        }
                    }
                    if !note.about.isEmpty {
                        Text(note.about).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(note.about)
                    }
                }
                Spacer(minLength: 8)
                if note.isAboutYou {
                    if status.isInPlaybook(note) {
                        Label("In your Playbook", systemImage: "checkmark").font(.caption).foregroundStyle(Palette.jade).padding(.top, 7)
                    } else if adding?.file != note.file {
                        Button("Add to Playbook") { adding = Adding(file: note.file, line: NotesPage.playbookLine(note)) }
                            .buttonStyle(SoftButtonStyle())
                    }
                }
                Button("Delete \(note.name)", systemImage: "trash") { question = .delete(note.file) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(ChromeButtonStyle())
                    .help("Move to the Trash")
            }
            if question == .delete(note.file) {
                confirmation(NotesPage.askDelete(note), confirm: "Move to Trash") { actions.delete(note, place) }
            }
            if adding?.file == note.file, !status.isInPlaybook(note) { addForm }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private var addForm: some View {
        let line = Binding(get: { adding?.line ?? "" }, set: { adding?.line = $0 })
        let part = status.parts.first { $0.id == adding?.part }
        let typed = NotesPage.oneLine(line.wrappedValue)
        return VStack(alignment: .leading, spacing: 8) {
            TextField("The line for your Playbook", text: line, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .font(.callout)
            HStack(spacing: 8) {
                Menu {
                    ForEach(status.parts, id: \.id) { choice in
                        Button(choice.title) { adding?.part = choice.id }
                    }
                } label: {
                    Text(NotesPage.goesIn(part?.title))
                }
                .fixedSize()
                Spacer(minLength: 8)
                Button("Cancel") { adding = nil }.buttonStyle(SoftButtonStyle())
                Button("Add") {
                    guard let part else { return }
                    if let problem = actions.addToPlaybook(typed, part.id) { adding?.problem = problem } else { adding = nil }
                }
                .buttonStyle(GoldButtonStyle())
                .disabled(part == nil || typed.isEmpty)
            }
            if let problem = adding?.problem { warning(problem) }
        }
    }

    // MARK: - Folders that moved, and those that stay

    private func movedRow(_ row: NotesRow) -> some View {
        let project = NotesPage.project(of: row, picked: picks[row.id])
        // Kept here already, so only whose they are is missing.
        let place: String? = if case .unclaimed(let place, _) = row.state { place } else { nil }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Text([NotesPage.count(row.count), NotesPage.changed(row.changed, now: .now)].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Menu {
                    ForEach(status.projects, id: \.self) { choice in
                        Button(choice) {
                            picks[row.id] = choice
                            question = nil
                        }
                    }
                } label: {
                    Text(NotesPage.goesTo(project))
                }
                .fixedSize()
                Button(place == nil ? "Move" : "Give") { question = .move(row.id) }
                    .buttonStyle(SoftButtonStyle())
                    .disabled(project == nil || !canChange || (place == nil && !NotesPage.canMove(row)))
                    .accessibilityLabel(place == nil ? "Move the notes from \(row.title)" : "Give the notes of \(row.title) to that project")
            }
            if let place {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(NotesPage.whyUnclaimed(row)).font(.caption).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Show in Finder") { actions.showInFinder(place) }.buttonStyle(SoftButtonStyle())
                    if canChange { Button("Put Back…") { question = .putBack(place) }.buttonStyle(SoftButtonStyle()) }
                }
                if question == .putBack(place) {
                    confirmation(NotesPage.askPutBack(row), confirm: "Put Back") { actions.putBack(place) }
                }
            }
            if question == .move(row.id), let project {
                if let place {
                    confirmation(NotesPage.askGive(row, to: project, among: status.rows), confirm: "Give") { actions.give(place, project) }
                } else {
                    confirmation(NotesPage.askMove(row, to: project), confirm: "Move") { actions.move(row, project) }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func stayingRow(_ row: NotesRow) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.callout).lineLimit(1).truncationMode(.middle)
                Text(NotesPage.why(row.title)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(NotesPage.count(row.count)).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Asking first

    private func confirmation(_ words: String, confirm: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(words).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { question = nil }.buttonStyle(SoftButtonStyle())
                Button(confirm) {
                    question = nil
                    action()
                }
                .buttonStyle(GoldButtonStyle())
            }
        }
        .padding(12)
        .background(Palette.gold.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.gold.opacity(0.25)))
    }

    private func toggle(_ row: NotesRow) {
        guard let place = keptPlace(row) else { return }
        question = nil
        adding = nil
        if openPlace == place {
            openPlace = nil
        } else {
            openPlace = place
            newWhenOpened = row.new
            actions.opened(place)
        }
    }

    /// For screenshots: `-notesOpen shop` opens a kept project, `-notesAsk move`, `give`, `moveAll`, `putBack`,
    /// `delete`, `moveRules` or `putBackRules` shows what that button asks first, `-notesAdd <note>` its line
    /// for the Playbook, and `-notesStaying YES` unfolds the ones that stay.
    private func launchOptions() {
        let defaults = UserDefaults.standard
        showsStaying = defaults.bool(forKey: "notesStaying")
        let place = defaults.string(forKey: "notesOpen")
        if let row = status.rows.first(where: { $0.state == .kept(place ?? "") }), openPlace == nil { toggle(row) }
        let notes = place.map(status.notes) ?? []
        switch defaults.string(forKey: "notesAsk") {
        case "move": question = status.rows.first(where: NotesPage.canMove).map { .move($0.id) }
        case "give": question = status.rows.first { if case .unclaimed = $0.state { true } else { false } }.map { .move($0.id) }
        case "moveAll": question = .moveAll
        case "moveRules": question = .moveRules
        case "putBackRules": question = .putBackRules
        case "putBack": question = .putBack(place ?? "")
        case "delete": question = notes.first.map { .delete($0.file) }
        default: break
        }
        if let note = notes.first(where: { $0.name == defaults.string(forKey: "notesAdd") }) {
            adding = Adding(file: note.file, line: NotesPage.playbookLine(note))
        }
    }
}
