import Foundation

/// Everything the Notes page shows, read from the disk in one go. Only reads.
struct NotesLook: Sendable {
    var rows: [NotesRow] = []
    /// The kept notes by place, the last changed first.
    var notes: [String: [Note]] = [:]
    /// The projects someone can pick for notes from a folder that moved.
    var projects: [String] = []
    /// Projects whose settings no longer lead to their notes. An empty one is the general notes.
    var brokenLines: [String] = []
    var unavailable: String?
    /// Why a project without notes can't have its new ones here, by its path. Only asked before serving.
    var settingsProblems: [String: String] = [:]
    /// Projects whose notes are another's, as a worktree's are.
    var withoutOwn: Set<String> = []
    /// Folders of notes that the record doesn't know, such as one a session saved in after Put Back.
    var strays: [String] = []
    /// Your own rules: with Claude, or kept in Graphitree.
    var ownRules: OwnRules.State = .none
    /// What to know before moving them, or nil.
    var rulesToKnow: String?

    static func read(_ mover: NotesMover, isForServing: Bool = false) -> NotesLook {
        let data = mover.data, root = mover.root, map = FolderFile.load(from: data), places = NotesPlaces.current(in: data, root: root)
        let broken = mover.brokenLines().compactMap { places.places[$0]?.project }
        /// Why a project's settings file can't have the line, or nil. A broken line is said once, with a way to correct it.
        func problem(_ project: String) -> String? {
            guard !broken.contains(project) else { return nil }
            let name = places.folder(of: project) ?? places.newFolder(for: project, root: root), place = places.place(name, for: project, root: root)
            return place.settingsFolders.lazy.compactMap { NotesSetting.problem(in: place.path(of: $0, root: root, home: mover.home), for: NotesPlaces.folder(name, in: data)) }.first
        }
        let folders = ClaudeNotes.folders(root: root, home: mover.home, map: map, moves: FolderMoves.load(from: data))
        let all = NotesPlaces.projects(in: data), projects = NotesPlaces.withOwnNotes(all, root: root).sorted(), unavailable = NotesMover.unavailable(data)
        let rows = NotesPage.rows(places: places, folders: folders, data: data, holders: places.holders(in: data, root: root), projects: projects, now: mover.now(), problem: problem)
        // What a row suggests for notes from a folder that's gone was asked about nothing.
        let asked = Set(rows.flatMap { row in
            switch row.state {
            case .kept, .withClaude: [NotesPage.project(of: row)].compactMap { $0 } + row.holders
            case .moved, .unclaimed, .outside: row.holders
            }
        })
        let others = isForServing && unavailable == nil ? projects.filter { !asked.contains($0) } : []
        // Each asks git, and a hundred in a row would keep the Serve sheet waiting for a second.
        var found: [String: String] = [:]
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: others.count) { index in
            guard let why = problem(others[index]) else { return }
            lock.withLock { found[others[index]] = why }
        }
        let ownRules = (try? OwnRules.state(data: data, home: mover.home)) ?? OwnRules.State.none
        return NotesLook(
            rows: rows,
            notes: Dictionary(uniqueKeysWithValues: places.places.keys.map { ($0, Note.all(in: NotesPlaces.folder($0, in: data))) }),
            projects: projects,
            brokenLines: broken,
            unavailable: unavailable,
            settingsProblems: found,
            withoutOwn: Set(all).subtracting(projects),
            strays: unavailable == nil ? strays(places, data) : [],
            ownRules: ownRules,
            rulesToKnow: ownRules.canMove ? OwnRules.toKnow(home: mover.home) : nil
        )
    }

    private static func strays(_ places: NotesPlaces, _ data: URL) -> [String] {
        let known = Set(places.places.keys.map { $0.lowercased() }), folder = NotesPlaces.folder(in: data)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { name in
            !name.hasPrefix(".") && !name.hasSuffix(NotesPlaces.partial) && !known.contains(name.lowercased()) && !ClaudeNotes.files(in: folder.appendingPathComponent(name)).isEmpty
        }.sorted()
    }
}

extension NotesMover {
    /// Why notes can't be kept in a folder of Graphitree's, or nil.
    static func unavailable(_ data: URL) -> String? {
        guard DataFolder.isOne(data) else { return "Notes can be kept here once Graphitree's files have moved to its own folder. Do that first." }
        guard GraphSource(outDirectory: data).scheme.singleRepoName == nil else { return "This is one repo, and notes are kept by project. Open the folder your projects are in to keep them." }
        return NotesPlaces.problem(in: data)
    }
}

// MARK: - Add to Playbook

extension NotesPage {
    private static func rule(_ line: String) -> String {
        let line = oneLine(line)
        return ["- ", "* ", "• "].contains { line.hasPrefix($0) } ? String(line.dropFirst(2)) : line
    }

    /// The Playbook with a line under one part of How You Work, once.
    static func adding(_ line: String, to part: String, in playbook: Playbook) -> Playbook {
        let line = oneLine(line), text = (playbook.habits[part] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
        guard !line.isEmpty, !lines.map(rule).contains(rule(line)) else { return playbook }
        lines.append((lines.last?.hasPrefix("- ") == true ? "- " : "") + rule(line))
        var playbook = playbook
        playbook.habits[part] = lines.joined(separator: "\n")
        return playbook
    }

    /// Whether a note's line is in it already, under any part.
    static func isIn(_ playbook: Playbook, _ note: Note) -> Bool {
        playbook.habits.values.contains { $0.components(separatedBy: "\n").map(rule).contains(rule(playbookLine(note))) }
    }
}
