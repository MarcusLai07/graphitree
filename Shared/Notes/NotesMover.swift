import Foundation

/// Moves Claude's notes into Graphitree's folder, brings over what Claude saved at the old place
/// since, and puts them back. It may be someone's only copy, so nothing is deleted: what goes away
/// goes to the Trash, and every copy is compared before anything relies on it.
struct NotesMover {
    var data: URL, root: String, home: String, copies: URL, locks: URL
    var trash: (URL) throws -> Void
    var now: () -> Date
    private var manager: FileManager { .default }

    /// The one for Graphitree's folder on this Mac.
    static func live(_ data: URL, home: String = FileManager.default.homeDirectoryForCurrentUser.path) -> NotesMover {
        NotesMover(data: data, root: GraphSource(outDirectory: data).rootPath, home: home,
                   copies: AppSupport.root.appendingPathComponent(AppSupport.folderName + "/Settings Copies", isDirectory: true), locks: AppSupport.locks,
                   trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }, now: { .now })
    }

    /// How many notes moved. An empty project means the general notes.
    func move(_ folders: [ClaudeNotes.Folder], to project: String) throws -> Int {
        let time = now()
        return try locked {
            var places = try record()
            let known = places.folder(of: project), name = known ?? places.newFolder(for: project)
            let target = NotesPlaces.folder(name, in: data)
            var place = places.places[name] ?? .init(project: project)
            for folder in place.settingsFolders {
                if let problem = NotesSetting.problem(in: path(place, folder), for: target) { throw PlaybookError(message: problem) }
            }
            if known != nil {
                // What's late has to come first, because `movedAt` is about to pass it by.
                _ = try bring(name, &places)
                place = places.places[name]!
            } else if manager.fileExists(atPath: target.path) {
                throw PlaybookError(message: "There's already a folder called \(name) in Graphitree's notes that it has no record of. Move it away first.")
            }

            let partial = NotesPlaces.folder(name + NotesPlaces.partial, in: data)
            let old = NotesPlaces.folder(name + ".old" + NotesPlaces.partial, in: data)
            var undo: [() throws -> Void] = []
            do {
                try NotesPlaces.makeFolder(in: data)
                if manager.fileExists(atPath: partial.path) { try trash(partial) }
                if known != nil { try manager.copyItem(at: target, to: partial) } else { try manager.createDirectory(at: partial, withIntermediateDirectories: false) }
                undo.append { if manager.fileExists(atPath: partial.path) { try trash(partial) } }
                var moved = 0
                for folder in folders { moved += try join(folder.folder, into: partial) }

                if known != nil {
                    try manager.moveItem(at: target, to: old)
                    undo.append { try manager.moveItem(at: old, to: target) }
                }
                try manager.moveItem(at: partial, to: target)
                undo.append { try trash(target) }

                let record = NotesPlaces.url(data), before = manager.contents(atPath: record.path)
                place.cameFrom += folders.map(\.name).filter { !place.cameFrom.contains($0) }
                place.movedAt = time
                // What was new in a place that was here still is.
                if known == nil { place.seenAt = time }
                places.places[name] = place
                try places.save(to: data)
                undo.append { if let before { try before.write(to: record, options: .atomic) } else { try trash(record) } }

                for folder in place.settingsFolders {
                    let settings = path(place, folder), had = NotesSetting.notesFolder(in: settings) != nil
                    let added = try NotesSetting.add(target, to: settings, copies: copies, now: now())
                    if !had { undo.append { try NotesSetting.remove(from: settings, madeFile: added.madeFile, excluded: added.excluded, copies: copies, now: now()) } }
                    note(added, for: folder, in: &place)
                }
                places.places[name] = place
                try places.save(to: data)
                if known != nil { try? trash(old) }
                return moved
            } catch {
                for step in undo.reversed() { try? step() }
                throw error
            }
        }
    }

    /// Starts a place for a project that has no notes anywhere, once some are kept here, and says
    /// whether it did. Claude's own folder is known, for a session that's running now.
    func startEmpty(_ project: String) throws -> Bool {
        let places = NotesPlaces.load(from: data)
        guard !places.places.isEmpty, places.folder(of: project) == nil else { return false }
        let folders = ClaudeNotes.folders(root: root, home: home, map: FolderFile.load(from: data), moves: FolderMoves.load(from: data))
        guard !folders.contains(where: { $0.place == .project(project) }) else { return false }
        let own = root + "/" + project
        let names = Set([FolderMoves.realPath(own), own].map(ClaudeNotes.folderName)).sorted()
        _ = try move(names.map { ClaudeNotes.Folder(name: $0, folder: claude($0), place: .project(project), files: []) }, to: project)
        return true
    }

    /// Copies over what Claude saved at the old places since the notes last came from there.
    func bringLateNotes() -> (brought: Int, problems: [String]) {
        do {
            return try locked {
                var places = try record(), brought = 0, problems: [String] = []
                for name in places.places.keys.sorted() {
                    do {
                        brought += try bring(name, &places)
                    } catch {
                        problems.append(error.localizedDescription)
                    }
                }
                return (brought, problems)
            }
        } catch {
            return (0, [error.localizedDescription])
        }
    }

    /// Trashes Claude's copies of a place's notes. Only `memory`: its parent holds the session logs.
    func removeOldCopies(_ place: String) throws {
        try locked {
            var places = try record()
            _ = try bring(place, &places)
            for old in (places.places[place]?.cameFrom ?? []).map(claude) where manager.fileExists(atPath: old.path) { try trash(old) }
        }
    }

    func putBack(_ name: String) throws {
        try locked {
            var places = try record()
            _ = try bring(name, &places)
            guard let place = places.places[name] else { return }
            let kept = NotesPlaces.folder(name, in: data)

            for folder in place.settingsFolders {
                // Claude goes by the true path. A folder the notes came from may spell it the other way.
                let settings = path(place, folder), real = ClaudeNotes.folderName(for: FolderMoves.realPath(settings))
                let there = claude(place.cameFrom.first { $0 == real || $0 == ClaudeNotes.folderName(for: settings) } ?? real)
                let partial = there.appendingPathExtension("partial")
                if manager.fileExists(atPath: partial.path) { try trash(partial) }
                try manager.createDirectory(at: partial, withIntermediateDirectories: true)
                for file in ClaudeNotes.files(in: kept) { try copy(kept.appendingPathComponent(file), to: partial.appendingPathComponent(file)) }
                if manager.fileExists(atPath: there.path) { try trash(there) }
                try manager.moveItem(at: partial, to: there)
            }

            var undo: [() throws -> Void] = []
            do {
                for folder in place.settingsFolders {
                    let settings = path(place, folder), line = NotesSetting.notesFolder(in: settings)
                    // A line that names another folder isn't ours to take out.
                    if let line, !NotesSetting.isSame(line, kept), manager.fileExists(atPath: line) { continue }
                    try NotesSetting.remove(from: settings, madeFile: place.madeSettings.contains(folder), excluded: place.excluded.contains(folder), copies: copies, now: now())
                    if line != nil { undo.append { _ = try NotesSetting.add(kept, to: settings, copies: copies, now: now()) } }
                }
                places.places[name] = nil
                try places.save(to: data)
            } catch {
                for step in undo.reversed() { try? step() }
                throw error
            }
            try trash(kept)
        }
    }

    /// Puts every place back, for uninstalling. One that can't be doesn't stop the rest.
    func putBackAll() -> [String] {
        if let problem = NotesPlaces.problem(in: data) { return [problem] }
        return NotesPlaces.load(from: data).places.keys.sorted().compactMap { name in
            do { try putBack(name) } catch { return error.localizedDescription }
            return nil
        }
    }

    /// The places that are there, with a folder whose settings don't lead to them.
    func brokenLines() -> [String] {
        let places = NotesPlaces.load(from: data).places
        return places.keys.sorted().filter { name in
            let target = NotesPlaces.folder(name, in: data)
            return manager.fileExists(atPath: target.path) && places[name]!.settingsFolders.contains { isBroken(path(places[name]!, $0), target) }
        }
    }

    func fixLines() -> [String] {
        do {
            return try locked {
                var places = try record(), problems: [String] = []
                let broken = brokenLines()
                for name in broken {
                    let target = NotesPlaces.folder(name, in: data)
                    var place = places.places[name]!
                    for folder in place.settingsFolders where isBroken(path(place, folder), target) {
                        let settings = path(place, folder)
                        do {
                            // A line that names a folder that's gone, as after Graphitree's folder moved, is replaced.
                            if let line = NotesSetting.notesFolder(in: settings), !manager.fileExists(atPath: line) {
                                try NotesSetting.remove(from: settings, madeFile: false, excluded: false, copies: copies, now: now())
                            }
                            note(try NotesSetting.add(target, to: settings, copies: copies, now: now()), for: folder, in: &place)
                        } catch {
                            problems.append(error.localizedDescription)
                        }
                    }
                    places.places[name] = place
                }
                if !broken.isEmpty { try places.save(to: data) }
                return problems
            }
        } catch {
            return [error.localizedDescription]
        }
    }

    // MARK: -

    func locked<T>(_ work: () throws -> T) throws -> T {
        guard let done = try FileLock.with(locks.appendingPathComponent("notes.lock"), until: Date.now.addingTimeInterval(10), work) else {
            throw PlaybookError(message: "Graphitree is busy changing notes somewhere else. Try again in a moment.")
        }
        return done
    }

    /// The record. A repo that was moved outside Graphitree is found again by the line it took along,
    /// unless two have it.
    func record() throws -> NotesPlaces {
        try NotesPlaces.stopIfUnreadable(in: data)
        var places = NotesPlaces.load(from: data)
        let lost = places.places.filter { !manager.fileExists(atPath: path($0.value, NotesPlaces.Place.own)) }.keys
        guard !lost.isEmpty else { return places }
        let others = ProjectPlaces.every(root: root, map: FolderFile.load(from: data)).filter { project in
            places.folder(of: project) == nil && WorkflowServing.mainCheckout(of: root + "/" + project) == nil
        }
        var isFound = false
        for name in lost {
            let here = others.filter { NotesSetting.notesFolder(in: root + "/" + $0).map { NotesSetting.isSame($0, NotesPlaces.folder(name, in: data)) } ?? false }
            guard here.count == 1 else { continue }
            places.places[name]!.project = here[0]
            isFound = true
        }
        if isFound { try places.save(to: data) }
        return places
    }

    private func path(_ place: NotesPlaces.Place, _ folder: String) -> String { place.path(of: folder, root: root, home: home) }

    private func claude(_ name: String) -> URL { ClaudeNotes.projectsFolder(home: home).appendingPathComponent(name).appendingPathComponent("memory", isDirectory: true) }

    private func isBroken(_ settings: String, _ target: URL) -> Bool {
        manager.fileExists(atPath: settings) && !(NotesSetting.notesFolder(in: settings).map { NotesSetting.isSame($0, target) } ?? false)
    }

    private func note(_ added: (madeFile: Bool, excluded: Bool), for folder: String, in place: inout NotesPlaces.Place) {
        if added.madeFile && !place.madeSettings.contains(folder) { place.madeSettings.append(folder) }
        if added.excluded && !place.excluded.contains(folder) { place.excluded.append(folder) }
    }

    /// Copies a file with its date, and makes sure the copy is the same.
    private func copy(_ source: URL, to destination: URL) throws {
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try manager.copyItem(at: source.resolvingSymlinksInPath(), to: destination)
        guard let bytes = manager.contents(atPath: source.path), bytes == manager.contents(atPath: destination.path) else {
            throw PlaybookError(message: "The copy of \(AgentGuide.abbreviate(source.path)) isn't the same as the file, so nothing was moved.")
        }
    }

    /// The files in a folder by their name in small letters, because the disk takes `A.md` for `a.md`.
    private func names(in folder: URL) -> [String: String] {
        Dictionary(ClaudeNotes.files(in: folder).map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// `deploy-2.md` for a second `deploy.md`, then 3.
    private func free(_ file: String, _ taken: [String: String]) -> String {
        let name = file as NSString, end = name.pathExtension.isEmpty ? "" : "." + name.pathExtension
        return (2...).lazy.map { "\(name.deletingPathExtension)-\($0)\(end)" }.first { taken[$0.lowercased()] == nil }!
    }

    /// Adds one of Claude's folders to what's being filled, and says how many notes that added.
    private func join(_ source: URL, into folder: URL) throws -> Int {
        var renamed: [String: String] = [:], added = 0
        for file in ClaudeNotes.files(in: source) where file != NotesIndex.fileName {
            let taken = names(in: folder)
            let from = source.appendingPathComponent(file).resolvingSymlinksInPath()
            var name = file
            if let there = taken[file.lowercased()] {
                if manager.contentsEqual(atPath: from.path, andPath: folder.appendingPathComponent(there).path) {
                    renamed[file] = there
                    continue
                }
                name = free(file, taken)
            }
            try copy(from, to: folder.appendingPathComponent(name))
            renamed[file] = name
            if Note.isNote(file) { added += 1 }
        }
        let from = source.appendingPathComponent(NotesIndex.fileName), to = folder.appendingPathComponent(NotesIndex.fileName)
        guard manager.fileExists(atPath: from.path) else { return added }
        // The first index is taken as it is, headings and all.
        if !manager.fileExists(atPath: to.path) && renamed.allSatisfy({ $0.key == $0.value }) {
            try copy(from, to: to)
        } else {
            var index = NotesIndex.read(in: folder)
            index.join(NotesIndex.read(in: source), renamed: renamed)
            try Data(index.text.utf8).write(to: to, options: .atomic)
        }
        return added
    }

    /// A note is late when it changed after `movedAt` and nothing kept has its bytes. What was
    /// deleted in Graphitree is older than that, so it never comes back.
    private func bring(_ name: String, _ places: inout NotesPlaces) throws -> Int {
        guard var place = places.places[name] else { return 0 }
        let kept = NotesPlaces.folder(name, in: data)
        guard manager.fileExists(atPath: kept.path) else { throw PlaybookError(message: "The notes in \(AgentGuide.abbreviate(kept.path)) aren't there.") }
        let time = now()
        func isLate(_ file: URL) -> Bool { ((try? manager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date).map { $0 > place.movedAt } ?? false }
        var count = 0, sawLate = false
        for source in place.cameFrom.map(claude) where manager.fileExists(atPath: source.path) {
            var renamed: [String: String] = [:], replaced: Set<String> = []
            for file in ClaudeNotes.files(in: source) where file != NotesIndex.fileName {
                let from = source.appendingPathComponent(file).resolvingSymlinksInPath(), taken = names(in: kept)
                guard isLate(from) else { continue }
                sawLate = true
                guard !taken.values.contains(where: { manager.contentsEqual(atPath: from.path, andPath: kept.appendingPathComponent($0).path) }) else { continue }
                var into = taken[file.lowercased()] ?? file
                if taken[file.lowercased()] != nil && isLate(kept.appendingPathComponent(into)) {
                    into = free(file, taken)
                } else if taken[file.lowercased()] != nil {
                    replaced.insert(into)
                }
                let to = kept.appendingPathComponent(into), partial = to.appendingPathExtension("partial")
                if manager.fileExists(atPath: partial.path) { try trash(partial) }
                try copy(from, to: partial)
                if manager.fileExists(atPath: to.path) { try trash(to) }
                try manager.moveItem(at: partial, to: to)
                renamed[file] = into
                if Note.isNote(file) { count += 1 }
            }

            let theirs = source.appendingPathComponent(NotesIndex.fileName), isIndexLate = isLate(theirs)
            sawLate = sawLate || isIndexLate
            guard !renamed.isEmpty || isIndexLate else { continue }
            var index = NotesIndex.read(in: kept)
            var late = NotesIndex.read(in: source)
            late.lines = late.lines.filter { line in NotesIndex.note(on: line).map { renamed[$0] != nil } ?? isIndexLate }
            // A note that replaced the kept one brings its line along.
            index.lines = index.lines.map { line in
                guard let file = NotesIndex.note(on: line), replaced.contains(file) else { return line }
                return late.lines.first { NotesIndex.note(on: $0) == file } ?? line
            }
            index.join(late, renamed: renamed)
            for file in renamed.values.sorted() where Note.isNote(file) { index.add(Note.read(kept.appendingPathComponent(file))) }
            if index != NotesIndex.read(in: kept) { try Data(index.text.utf8).write(to: kept.appendingPathComponent(NotesIndex.fileName), options: .atomic) }
        }
        // Only then, because an edit made here is told by being later than this.
        guard sawLate else { return count }
        place.movedAt = time
        places.places[name] = place
        try places.save(to: data)
        return count
    }
}
