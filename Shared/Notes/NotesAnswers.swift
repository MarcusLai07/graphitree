import Foundation

/// What an AI tool is told about notes, by the command line and over MCP.
extension GraphitreeTools {
    /// The notes on the project this runs in: a list of them, or the best three for some words in full.
    /// `all` adds other projects' that the owner lets it see, by name and what they're about.
    func notes(_ words: String?, all: Bool) throws -> String {
        let words = words.flatMap { GraphIndex.words(of: $0).isEmpty ? nil : $0 }, home = mover(source.outDirectory).home
        if let problem = NotesMover.unavailable(source.outDirectory) { throw PlaybookError(message: problem) }
        let reading = try NotesReading(source: source, home: home)
        guard let own = reading.own(at: cwd) else { return noProject }
        let mine = reading.record.folder(of: own), others = reading.visible(at: cwd, all: all).filter { $0 != mine }
        var parts: [String] = [], count = 0
        if let mine {
            let found = words.map { reading.find($0, in: [mine]) }
            count = found?.count ?? reading.notes(in: mine).count
            parts.append(text(found, words, whose: own, in: mine, reading))
        } else {
            parts.append(Self.notKept(own, isWaiting: reading.record.isWaiting(for: own, root: source.rootPath, data: source.outDirectory)))
        }
        if let words, !others.isEmpty {
            let found = reading.find(words, in: others)
            count += found.count
            parts.append(found.isEmpty ? "No note in the other projects has those words." : "In other projects, where you'd read them in full:\n" + found.map { Self.line($0) }.joined(separator: "\n"))
        } else if !others.isEmpty {
            let counts = others.map { "\(reading.record.places[$0]!.project) (\(reading.notes(in: $0).count))" }
            parts.append("Other projects with notes: \(counts.joined(separator: ", ")). Add some words to look in them.")
        }
        log("notes", words ?? "", found: count)
        return parts.joined(separator: "\n\n")
    }

    /// Saves a note to the project this runs in, once its notes are kept in Graphitree. Until then
    /// there would be a second set beside Claude's.
    func saveNote(name: String, about: String, kind: String, by: String?, text: String, replacing: Bool) throws -> String {
        if let problem = NotesMover.unavailable(source.outDirectory) { throw PlaybookError(message: problem) }
        let mover = mover(source.outDirectory), reading = try NotesReading(source: source, home: mover.home)
        guard let own = reading.own(at: cwd) else { throw PlaybookError(message: noProject) }
        let file = try mover.save(NoteDraft(name: name, about: about, kind: kind, by: by, text: text), for: own, replacing: replacing)
        log("save-note", name, found: 1)
        return "Saved to \(own.isEmpty ? "the general notes" : "the notes on \(own)"), as \(AgentGuide.abbreviate(file.path)). Every AI tool that starts there from now on is told about it."
    }

    /// Sets the date of the last clean-up of the notes on the project this runs in.
    func notesCleaned() throws -> String {
        if let problem = NotesMover.unavailable(source.outDirectory) { throw PlaybookError(message: problem) }
        let mover = mover(source.outDirectory), reading = try NotesReading(source: source, home: mover.home)
        guard let own = reading.own(at: cwd) else { throw PlaybookError(message: noProject) }
        guard let place = reading.record.folder(of: own) else {
            throw PlaybookError(message: Self.notKept(own, isWaiting: reading.record.isWaiting(for: own, root: source.rootPath, data: source.outDirectory)))
        }
        try mover.markCleaned(place)
        return "\(own.isEmpty ? "The general notes" : "The notes on \(own)") are marked as cleaned up. The next clean-up is due after \(CleanUpDue.notes) new or changed notes, or after \(CleanUpDue.days) days with at least one."
    }

    private var noProject: String {
        "Notes are kept for each project, and this folder isn't one. Run this inside a project, or in \(AgentGuide.abbreviate(source.rootPath)) for the general notes."
    }

    static func notKept(_ project: String, isWaiting: Bool) -> String {
        isWaiting ? "The notes that \(project)'s settings lead to were another project's. The owner can say whose they are on Graphitree's Notes page."
            : "\(project.isEmpty ? "The general notes" : "The notes on \(project)") aren't kept in Graphitree. The owner can move them there on its Notes page."
    }

    private func text(_ found: [NotesReading.Found]?, _ words: String?, whose own: String, in place: String, _ reading: NotesReading) -> String {
        let folder = NotesPlaces.folder(place, in: source.outDirectory), whose = own.isEmpty ? "General notes" : "Notes on \(own)"
        guard let found, let words else {
            var index = NotesIndex.read(in: folder)
            for note in reading.notes(in: place).sorted(by: { $0.file.path < $1.file.path }) { index.add(note) }
            guard !index.text.allSatisfy(\.isWhitespace) else { return "\(whose): there are none yet." }
            return "\(whose), in \(AgentGuide.abbreviate(folder.path)). Open the ones that fit the task:\n\n" + index.text.trimmingCharacters(in: .newlines)
        }
        guard !found.isEmpty else { return "\(whose): none has the words “\(words)”. Without words, this lists them all." }
        return "\(whose) with those words, best first:\n\n" + found.map { found in
            let note = found.note
            let facts = [AgentGuide.abbreviate(note.file.path), note.savedBy.map { "saved by \($0)" }].compactMap { $0 }.joined(separator: ", ")
            return "## \(note.name)\n" + ([note.about, "(\(facts))"].filter { !$0.isEmpty } + ["", note.text]).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    private static func line(_ found: NotesReading.Found, namesProject: Bool = true) -> String {
        "- \(NotesPage.oneLine(found.note.name))" + (namesProject ? " (\(found.project))" : "") + (found.note.about.isEmpty ? "" : ": \(NotesPage.oneLine(found.note.about))")
    }

    /// Up to three notes to name under an answer about code, from the projects it's about. Nothing
    /// when there are none or they can't be read: a note never stops an answer.
    func notesThatMayHelp(_ question: String, _ options: AskOptions) -> String {
        guard NotesMover.unavailable(source.outDirectory) == nil, !NotesPlaces.load(from: source.outDirectory).places.isEmpty,
              let reading = try? NotesReading(source: source, home: mover(source.outDirectory).home),
              let scope = try? ProjectPlaces(source: source, leftOut: LeftOut.now(for: source)).scope(from: cwd, options) else { return "" }
        let own = reading.own(at: cwd), asked = switch scope {
        case .one(let project, _, _): [project]
        case .many(let projects): projects
        }
        let places = reading.visible(at: cwd, all: true).filter { asked.contains(reading.record.places[$0]?.project ?? "") }
        let found = reading.find(question, in: places).filter(\.isLikely)
        guard !found.isEmpty else { return "" }
        return "\n\nNotes that may help, which `graphitree notes <words>` shows in full:\n" + found.map { Self.line($0, namesProject: $0.project != own) }.joined(separator: "\n")
    }
}
