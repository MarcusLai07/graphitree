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
                place.edited = changedHere(name, place)
            } else if manager.fileExists(atPath: target.path) {
                throw PlaybookError(message: "There's already a folder called \(name) in Graphitree's notes that it has no record of. Move it away first.")
            }

            let partial = NotesPlaces.folder(name + NotesPlaces.partial, in: data)
            let old = aside(name)
            // Left over from one that was stopped.
            if manager.fileExists(atPath: old.path) { try trash(old) }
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

    /// Puts back the notes from a backup, and says how many came, how many repos aren't here yet and
    /// what went wrong. What's here stays as it is. What Claude has of its own for a project comes along,
    /// because Claude no longer looks there once the project has its line.
    func restore(_ saved: [NotesBackup.Saved]) throws -> (added: Int, waiting: Int, problems: [String]) {
        try locked {
            var places = try record(), added = 0, waiting = 0, problems: [String] = []
            for notes in saved {
                do {
                    guard canHaveLine(notes.project) else { throw PlaybookError(message: "That isn't a project here, so its notes weren't added.") }
                    let known = places.folder(of: notes.project), name = known ?? places.newFolder(for: notes.project)
                    added += try fill(name, with: notes, isNew: known == nil)
                    guard known == nil else { continue }
                    var place = NotesPlaces.Place(project: notes.project, seenAt: now(), waitsForRepo: true)
                    place.cameFrom = Set(place.settingsFolders.map { path(place, $0) }.flatMap { [FolderMoves.realPath($0), $0] }.map(ClaudeNotes.folderName)).sorted()
                    places.places[name] = place
                    try places.save(to: data)
                    // Nothing came from there yet, so all of it is late, until the repo has its line.
                    _ = try bring(name, &places)
                    if try !addLines(name, &places) { waiting += 1 }
                } catch {
                    problems.append("\(notes.project.isEmpty ? "The general notes" : notes.project): \(error.localizedDescription)")
                }
            }
            return (added, waiting, problems)
        }
    }

    /// Writes a backup's files that aren't here, with their lines in the index, and says how many notes
    /// those were.
    private func fill(_ name: String, with saved: NotesBackup.Saved, isNew: Bool) throws -> Int {
        let target = NotesPlaces.folder(name, in: data)
        guard !isNew || !manager.fileExists(atPath: target.path) else {
            throw PlaybookError(message: "There's already a folder called \(name) in Graphitree's notes that it has no record of. Move it away first.")
        }
        try NotesPlaces.makeFolder(in: data)
        let folder = isNew ? NotesPlaces.folder(name + NotesPlaces.partial, in: data) : target
        if isNew, manager.fileExists(atPath: folder.path) { try trash(folder) }
        let here = names(in: folder), missing = saved.files.filter { $0.key != NotesIndex.fileName && here[$0.key.lowercased()] == nil }
        for (file, bytes) in missing {
            let to = folder.appendingPathComponent(file)
            try manager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: to, options: .atomic)
        }
        if let theirs = saved.files[NotesIndex.fileName] {
            let to = folder.appendingPathComponent(NotesIndex.fileName)
            if isNew {
                try manager.createDirectory(at: folder, withIntermediateDirectories: true)
                try theirs.write(to: to, options: .atomic)
            } else {
                var index = NotesIndex.read(in: folder), lines = NotesIndex(text: String(decoding: theirs, as: UTF8.self))
                lines.lines = lines.lines.filter { NotesIndex.note(on: $0).map { missing[$0] != nil } ?? false }
                let before = index
                index.join(lines, renamed: [:])
                if index != before { try Data(index.text.utf8).write(to: to, options: .atomic) }
            }
        }
        if isNew { try manager.moveItem(at: folder, to: target) }
        return missing.keys.filter(Note.isNote).count
    }

    /// Adds the lines for a place that came from a backup, unless its repo isn't here yet. It's tried
    /// once: after that, a line that's missing is the owner's to add.
    private func addLines(_ name: String, _ places: inout NotesPlaces) throws -> Bool {
        var place = places.places[name]!
        guard manager.fileExists(atPath: path(place, NotesPlaces.Place.own)), canHaveLine(place.project) else { return false }
        place.edited = changedHere(name, place)
        (place.waitsForRepo, place.movedAt) = (nil, now())
        defer { places.places[name] = place }
        var failed: Error?
        for folder in place.settingsFolders {
            do {
                note(try NotesSetting.add(NotesPlaces.folder(name, in: data), to: path(place, folder), copies: copies, now: now()), for: folder, in: &place)
            } catch { failed = failed ?? error }
        }
        places.places[name] = place
        try places.save(to: data)
        if let failed { throw failed }
        return true
    }

    /// Whether a line can go in a project's folder, as far as anyone can tell before it's here. A backup's
    /// record can name any folder.
    private func canHaveLine(_ project: String) -> Bool {
        project.isEmpty || !manager.fileExists(atPath: root + "/" + project) || ProjectPlaces.every(root: root, map: FolderFile.load(from: data)).contains(project)
    }

    /// Copies over what Claude saved at the old places since the notes last came from there. A repo that
    /// wasn't here when its notes came from a backup gets its line once it is.
    func bringLateNotes() -> (brought: Int, problems: [String]) {
        do {
            return try locked {
                var places = try record(), brought = 0, problems: [String] = []
                for name in places.places.keys.sorted() {
                    do {
                        brought += try bring(name, &places)
                        if places.places[name]?.waitsForRepo == true { _ = try addLines(name, &places) }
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
            for old in places.places[place].map(sources) ?? [] { try trash(old) }
        }
    }

    func putBack(_ name: String) throws {
        try locked {
            var places = try record()
            try recover(name)
            let kept = NotesPlaces.folder(name, in: data), isHere = manager.fileExists(atPath: kept.path)
            // Deleted by hand, there's nothing to put back, and the line still has to go.
            if isHere { _ = try bring(name, &places) }
            guard var place = places.places[name] else { return }
            // Claude looks where the repo is now, whoever's the notes are.
            place.project = elsewhere(places)[name] ?? place.project

            for folder in place.settingsFolders where isHere {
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
            if isHere { try trash(kept) }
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
                            // A line that names a folder that's gone, as after Graphitree's folder moved, is
                            // replaced. A session that ran since has made that folder again.
                            if let line = NotesSetting.notesFolder(in: settings), !manager.fileExists(atPath: line) || isLeftBehind(line, name) {
                                if manager.fileExists(atPath: line) { _ = try join(URL(fileURLWithPath: line), into: target) }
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

    /// Whether a path is where Graphitree's folder had these notes before it moved: named the same, with
    /// nothing else of Graphitree's there.
    private func isLeftBehind(_ path: String, _ name: String) -> Bool {
        let folder = URL(fileURLWithPath: path), before = folder.deletingLastPathComponent().deletingLastPathComponent()
        return folder.lastPathComponent == name && NotesPlaces.folder(name, in: before).path == folder.path && before.lastPathComponent == data.lastPathComponent && !DataFolder.isOne(before)
    }

    // MARK: Whose

    /// The places whose repo isn't where it was, with the project that has their line now: the repo was
    /// moved outside Graphitree, or it's gone and that's a copy of it. Another main folder can be someone
    /// else's, so only the owner can say that the notes are that project's.
    func elsewhere() -> [String: String] { elsewhere(NotesPlaces.load(from: data)) }

    private func elsewhere(_ places: NotesPlaces) -> [String: String] {
        let lost = places.places.filter { !manager.fileExists(atPath: path($0.value, NotesPlaces.Place.own)) }.keys
        guard !lost.isEmpty else { return [:] }
        let others = ProjectPlaces.every(root: root, map: FolderFile.load(from: data)).filter { project in
            places.folder(of: project) == nil && WorkflowServing.mainCheckout(of: root + "/" + project) == nil
        }
        let lines = others.compactMap { project in NotesSetting.notesFolder(in: root + "/" + project).map { (project: project, line: $0) } }
        return lost.reduce(into: [:]) { found, name in
            let here = lines.filter { NotesSetting.isSame($0.line, NotesPlaces.folder(name, in: data)) }
            if here.count == 1 { found[name] = here[0].project }
        }
    }

    /// The owner says that a place's notes are the project's that has their line now.
    func give(_ name: String, to project: String) throws {
        try locked {
            var places = try record()
            guard elsewhere(places)[name] == project else { throw PlaybookError(message: "\(project) doesn't have the line for these notes, so they weren't given to it.") }
            places.places[name]!.project = project
            try places.save(to: data)
        }
    }

    /// Claude's folders that a place's notes came from and that are there, less any that's another
    /// project's now: a new repo can start where one that moved away was.
    private func sources(of place: NotesPlaces.Place) -> [URL] {
        let there = place.cameFrom.filter { manager.fileExists(atPath: claude($0).path) }
        let own = Set(place.settingsFolders.map { path(place, $0) }.flatMap { [FolderMoves.realPath($0), $0] }.map(ClaudeNotes.folderName))
        guard !own.isSuperset(of: there) else { return there.map(claude) }
        let folders = ClaudeNotes.folders(root: root, home: home, map: FolderFile.load(from: data), moves: FolderMoves.load(from: data))
        return there.filter { name in own.contains(name) || !folders.contains { $0.name == name && $0.isAnothers(than: place.project) } }.map(claude)
    }

    // MARK: -

    /// Where the notes wait while others join them.
    private func aside(_ name: String) -> URL { NotesPlaces.folder(name + ".old" + NotesPlaces.partial, in: data) }

    /// Puts back notes that were set aside when it was stopped right then.
    private func recover(_ name: String) throws {
        let kept = NotesPlaces.folder(name, in: data)
        if !manager.fileExists(atPath: kept.path), manager.fileExists(atPath: aside(name).path) { try manager.moveItem(at: aside(name), to: kept) }
    }

    /// The notes changed here since they came, with the ones known from before.
    private func changedHere(_ name: String, _ place: NotesPlaces.Place) -> [String]? {
        let kept = NotesPlaces.folder(name, in: data)
        let changed = ClaudeNotes.files(in: kept).filter { $0 != NotesIndex.fileName && isLater(kept.appendingPathComponent($0), than: place.movedAt) }
        let all = Set(place.edited ?? []).union(changed)
        return all.isEmpty ? nil : all.sorted()
    }

    private func isLater(_ file: URL, than date: Date) -> Bool {
        ((try? manager.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date).map { $0 > date } ?? false
    }

    func locked<T>(_ work: () throws -> T) throws -> T {
        guard let done = try FileLock.with(locks.appendingPathComponent("notes.lock"), until: Date.now.addingTimeInterval(10), work) else {
            throw PlaybookError(message: "Graphitree is busy changing notes somewhere else. Try again in a moment.")
        }
        return done
    }

    /// The record. A repo that was renamed outside Graphitree is found again by the line it took along,
    /// unless two have it. In another main folder, or put somewhere else in Arrange, it's asked about.
    func record() throws -> NotesPlaces {
        try NotesPlaces.stopIfUnreadable(in: data)
        var places = NotesPlaces.load(from: data)
        let found = elsewhere(places)
        guard !found.isEmpty else { return places }
        let placed = FolderFile.load(from: data)?.placement ?? [:]
        let same = found.filter { name, project in
            let old = places.places[name]!.project
            return ProjectPlaces.mainFolder(of: old) == ProjectPlaces.mainFolder(of: project) && placed[old] == placed[project]
        }
        for (name, project) in same { places.places[name]!.project = project }
        if !same.isEmpty { try places.save(to: data) }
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
        try recover(name)
        guard manager.fileExists(atPath: kept.path) else { throw PlaybookError(message: "The notes in \(AgentGuide.abbreviate(kept.path)) aren't there.") }
        let time = now()
        let since = place.movedAt, edited = changedHere(name, place)
        func isLate(_ file: URL) -> Bool { isLater(file, than: since) }
        var count = 0, sawLate = false
        for source in sources(of: place) {
            var renamed: [String: String] = [:], replaced: Set<String> = []
            for file in ClaudeNotes.files(in: source) where file != NotesIndex.fileName {
                let from = source.appendingPathComponent(file).resolvingSymlinksInPath(), taken = names(in: kept)
                guard isLate(from) else { continue }
                sawLate = true
                guard !taken.values.contains(where: { manager.contentsEqual(atPath: from.path, andPath: kept.appendingPathComponent($0).path) }) else { continue }
                var into = taken[file.lowercased()] ?? file
                if taken[file.lowercased()] != nil && (edited?.contains(into) == true || isLate(kept.appendingPathComponent(into))) {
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
            for file in renamed.values.sorted() where Note.isNote(file) { index.add(Note.read(kept.appendingPathComponent(file), path: file)) }
            if index != NotesIndex.read(in: kept) { try Data(index.text.utf8).write(to: kept.appendingPathComponent(NotesIndex.fileName), options: .atomic) }
        }
        // Only then, because an edit made here is told by being later than this.
        guard sawLate else { return count }
        (place.movedAt, place.edited) = (time, edited)
        places.places[name] = place
        try places.save(to: data)
        return count
    }
}
