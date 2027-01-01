import SwiftUI

/// The Notes page's state. What it does on the disk is `NotesMover`'s, off the main thread, and the
/// page is read again after each change.
@MainActor @Observable
final class NotesModel {
    private(set) var look = NotesLook()
    private(set) var problems: [String] = []
    private(set) var isWorking = false
    @ObservationIgnored var isOpen = false
    /// The folder `look` is from.
    @ObservationIgnored private var readFrom: URL?
    /// The folder that what the owner pressed is changing.
    @ObservationIgnored private var changing: URL?
    /// Only the last one started says what the page shows.
    @ObservationIgnored private var runs = 0

    /// Reads the page, after bringing over what Claude saved at the old places.
    func open(model: AppModel) async {
        // What the owner pressed is still running, and says how it went when it's done.
        if isWorking, changing == model.outDirectory { return }
        if readFrom != model.outDirectory { (look, problems) = (NotesLook(), []) }
        await run(model: model, isWorking: readFrom != model.outDirectory) { $0.bringLateNotes().problems }
    }

    /// Late notes come over each time the app comes to the front, whether or not the page is open.
    func appBecameActive(model: AppModel) {
        guard !isWorking else { return }
        if isOpen {
            Task { await run(model: model, isWorking: false) { $0.bringLateNotes().problems } }
        } else {
            let data = model.outDirectory, home = model.agentHome
            DispatchQueue.global(qos: .utility).async {
                guard NotesMover.unavailable(data) == nil, !NotesPlaces.load(from: data).places.isEmpty else { return }
                _ = NotesMover.live(data, home: home).bringLateNotes()
            }
        }
    }

    /// Something the owner pressed. The work gives back what went wrong.
    func change(model: AppModel, _ work: @escaping @Sendable (NotesMover) throws -> [String]) {
        guard !isWorking else { return }
        Task { await run(model: model, isWorking: true, work) }
    }

    private func run(model: AppModel, isWorking: Bool, _ work: @escaping @Sendable (NotesMover) throws -> [String]) async {
        runs += 1
        let run = runs, data = model.outDirectory, home = model.agentHome
        if isWorking { (self.isWorking, changing) = (true, data) }
        let (problems, look, cameOrWent) = await withCheckedContinuation { (continuation: CheckedContinuation<([String], NotesLook, Bool), Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let mover = NotesMover.live(data, home: home)
                let hadSome = NotesPlaces.hasSome(in: data)
                var problems: [String] = []
                if NotesMover.unavailable(data) == nil {
                    do { problems = try work(mover) } catch { problems = [error.localizedDescription] }
                    // A `CLAUDE.md` that can't be read would show as having nothing of yours.
                    do { _ = try OwnRules.state(data: data, home: home) } catch {
                        if !problems.contains(error.localizedDescription) { problems.append(error.localizedDescription) }
                    }
                }
                continuation.resume(returning: (problems, NotesLook.read(mover), NotesPlaces.hasSome(in: data) != hadSome))
            }
        }
        // The other AI tools are told whether there are notes, whichever screen this was pressed on.
        if cameOrWent, data == model.outDirectory { model.notesCameOrWent() }
        guard run == runs else { return }
        self.isWorking = false
        guard data == model.outDirectory else { return }
        (self.problems, self.look, readFrom) = (problems, look, data)
    }
}

/// The Notes page in the app.
struct NotesPanel: View {
    @Environment(AppModel.self) private var model
    @State private var cleaning: NotesCleanUpSheet.Item?

    var body: some View {
        NotesView(status: status, actions: actions)
            .task(id: model.outDirectory) { await model.notes.open(model: model) }
            .onAppear { model.notes.isOpen = true }
            .onDisappear { model.notes.isOpen = false }
            .sheet(item: $cleaning) { item in
                NotesCleanUpSheet(item: item, mark: { model.notes.change(model: model) { try $0.markCleaned(item.place); return [] } }, close: { cleaning = nil })
            }
    }

    private var status: NotesView.Status {
        _ = model.settingsRevision
        let notes = model.notes, look = notes.look, playbook = model.loadPlaybook()
        return NotesView.Status(
            rows: look.rows, notes: { look.notes[$0] ?? [] }, projects: look.projects, brokenLines: look.brokenLines, strays: look.strays, unavailable: look.unavailable,
            problems: notes.problems, isWorking: notes.isWorking, ownRules: look.ownRules, rulesToKnow: look.rulesToKnow,
            parts: PlaybookQuestions.habits.filter { !["build", "users"].contains($0.id) }.map { ($0.id, $0.title) },
            isInPlaybook: { NotesPage.isIn(playbook, $0) }
        )
    }

    private var actions: NotesView.Actions {
        let data = model.outDirectory, rows = model.notes.look.rows
        func change(_ work: @escaping @Sendable (NotesMover) throws -> Void) {
            model.notes.change(model: model) { try work($0); return [] }
        }
        return NotesView.Actions(
            move: { row, project in change { _ = try $0.move(row.sources, to: project) } },
            moveAll: {
                // One that can't move doesn't stop the rest.
                model.notes.change(model: model) { mover in
                    NotesPage.moveAll(rows).compactMap { row in
                        do { _ = try mover.move(row.sources, to: NotesPage.project(of: row) ?? row.title) } catch { return "\(row.title): \(error.localizedDescription)" }
                        return nil
                    }
                }
            },
            give: { place, project in change { try $0.give(place, to: project) } },
            takeLine: { project, place in change { try $0.takeLine(outOf: project, to: place) } },
            putBack: { place in change { try $0.putBack(place) } },
            removeOldCopies: { place in change { try $0.removeOldCopies(place) } },
            delete: { note, place in change { try $0.delete(note.file, from: place) } },
            open: { NSWorkspace.shared.open($0.file) },
            showInFinder: { NSWorkspace.shared.activateFileViewerSelecting([NotesPlaces.folder($0, in: data)]) },
            fixLines: { model.notes.change(model: model) { $0.fixLines() } },
            addMissingLines: { place in change { try $0.addMissingLines(place) } },
            cleanUp: { row, place in
                let project = NotesPage.project(of: row).flatMap { $0.isEmpty ? nil : $0 }
                cleaning = NotesCleanUpSheet.Item(
                    place: place, project: project, count: row.count, due: row.due, path: project.map { model.graphRoot + "/" + $0 } ?? model.graphRoot,
                    folder: NotesPlaces.folder(place, in: data), command: CommandLineTool.shellCommand(home: model.agentHome))
            },
            addToPlaybook: { line, part in
                // Saving would put a new Playbook in its place.
                if PlaybookFile.isUnreadable(in: data) || PlaybookFile.hasUnread(in: data) { return "playbook.json can't be read, so nothing was added. Open Playbook to see what's wrong." }
                return model.savePlaybook(NotesPage.adding(line, to: part, in: model.loadPlaybook()))
            },
            opened: { place in change { try $0.markSeen(place) } },
            moveOwnRules: { change { try $0.moveOwnRules() } },
            putBackOwnRules: { change { try $0.putBackOwnRules() } }
        )
    }
}
