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

    private func write(_ index: NotesIndex, in folder: URL) throws {
        guard index != NotesIndex.read(in: folder) else { return }
        try Data(index.text.utf8).write(to: folder.appendingPathComponent(NotesIndex.fileName), options: .atomic)
    }
}
