import Foundation

/// Small changes to notes that are kept in Graphitree, each inside the lock the moves use.
extension NotesMover {
    /// Trashes one note and takes its line out of the index.
    func delete(_ file: URL, from place: String) throws {
        try locked {
            let folder = NotesPlaces.folder(place, in: data)
            guard let name = ClaudeNotes.files(in: folder).filter(Note.isNote).first(where: { folder.appendingPathComponent($0).standardizedFileURL == file.standardizedFileURL }) else {
                throw PlaybookError(message: "\(file.lastPathComponent) isn't one of the notes kept here.")
            }
            try trash(folder.appendingPathComponent(name))
            var index = NotesIndex.read(in: folder)
            index.remove(name)
            try write(index, in: folder)
        }
    }

    /// Writes a note the way Claude does, and gives it a line in the index. A name that's used is
    /// refused unless it's being replaced, and then the old note goes to the Trash.
    func save(_ draft: NoteDraft, for project: String, replacing: Bool) throws -> URL {
        try locked {
            let places = try record()
            guard let place = places.folder(of: project) else {
                throw PlaybookError(message: GraphitreeTools.notKept(project, isWaiting: places.isWaiting(for: project, root: root, data: data)))
            }
            let folder = NotesPlaces.folder(place, in: data), name = draft.name + ".md"
            let old = ClaudeNotes.files(in: folder).first { $0.lowercased() == name.lowercased() }.map { folder.appendingPathComponent($0) }
            if let old, !replacing { throw PlaybookError(message: "There's already a note called \(draft.name). Pick another name, or add --replace to put this one in its place. It says:\n\n\(Note.read(old).text)") }
            let file = old ?? folder.appendingPathComponent(name), partial = folder.appendingPathComponent(name + NotesPlaces.partial)
            try Data(draft.file.utf8).write(to: partial)
            do {
                if let old { try trash(old) }
                try FileManager.default.moveItem(at: partial, to: file)
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
            // Read again only now, because Claude writes it too and knows of no lock.
            var index = NotesIndex.read(in: folder)
            let line = index.lines.firstIndex { NotesIndex.note(on: $0) == file.lastPathComponent }
            index.remove(file.lastPathComponent)
            index.add(Note.read(file))
            if let line { index.lines.insert(index.lines.removeLast(), at: line) }
            for note in Note.all(in: folder).sorted(by: { $0.file.path < $1.file.path }) { index.add(note) }
            try write(index, in: folder)
            return file
        }
    }

    /// Gives every note the index doesn't list a line, so that Claude knows of it.
    func addMissingLines(_ place: String) throws {
        try locked {
            let folder = NotesPlaces.folder(place, in: data)
            var index = NotesIndex.read(in: folder)
            for note in Note.all(in: folder).sorted(by: { $0.file.path < $1.file.path }) { index.add(note) }
            try write(index, in: folder)
        }
    }

    /// The owner has looked at a project's notes, so none of them are new.
    func markSeen(_ place: String) throws {
        try locked {
            var places = try record()
            guard places.places[place] != nil else { return }
            places.places[place]!.seenAt = now()
            try places.save(to: data)
        }
    }

    /// A clean-up of a place's notes is done, so the next one counts from now.
    func markCleaned(_ place: String) throws {
        try locked {
            var places = try record()
            guard places.places[place] != nil else { throw PlaybookError(message: "These notes aren't kept in Graphitree any more. Read the page again.") }
            places.places[place]!.cleanedAt = now()
            try places.save(to: data)
        }
    }

    private func write(_ index: NotesIndex, in folder: URL) throws {
        guard index != NotesIndex.read(in: folder) else { return }
        try Data(index.text.utf8).write(to: folder.appendingPathComponent(NotesIndex.fileName), options: .atomic)
    }
}

/// A note another tool wants to save. It's checked first, because every later session loads its line.
struct NoteDraft {
    static let kinds = ["project", "feedback", "reference", "user"]
    static let longestName = 80, longestLine = 300, longestText = 20_000

    let name: String, about: String, kind: String, by: String, text: String

    init(name: String, about: String, kind: String, by: String?, text: String) throws {
        func refuse(_ why: String) -> PlaybookError { PlaybookError(message: why + " Nothing was saved.") }
        let name = name.hasSuffix(".md") ? String(name.dropLast(3)) : name
        let about = NotesPage.oneLine(about), text = text.trimmingCharacters(in: .whitespacesAndNewlines), by = NotesPage.oneLine(by ?? "")
        guard name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_-]*/) != nil, name.count <= Self.longestName, name.lowercased() != "memory" else {
            throw refuse("Give the note a short name in letters, digits and dashes, such as round-once.")
        }
        guard !about.isEmpty, about.count <= Self.longestLine else { throw refuse("Say in one line what the note is about, in at most \(Self.longestLine) characters.") }
        guard Self.kinds.contains(kind) else { throw refuse("The kind is project, feedback, reference or user.") }
        guard !text.isEmpty else { throw refuse("The note has no text. Give it on standard input.") }
        guard text.count <= Self.longestText else { throw refuse("A note is at most \(Self.longestText.formatted()) characters. Save what a later session needs, and leave out the rest.") }
        for part in [name, about, by, text] where SessionDigest.hasSecret(part) {
            throw refuse("The note has something that looks like a key or password. Any long code counts as one, so leave it out or shorten it.")
        }
        (self.name, self.about, self.kind, self.by, self.text) = (name, about, kind, by.isEmpty ? "another tool" : String(by.prefix(40)), text)
    }

    /// As Claude writes one, with who saved it.
    var file: String {
        func quoted(_ line: String) -> String { "\"" + line.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        return "---\nname: \(name)\ndescription: \(quoted(about))\nmetadata:\n  type: \(kind)\n  savedBy: \(quoted(by))\n---\n\n\(text)\n"
    }
}
