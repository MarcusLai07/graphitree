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
            try stopIfLost()
            try followPast(places)
            return try add(to: project, &places, time, from: { places in folders.map { ($0.folder, new(in: $0, places)) } }) { place, _ in
                for folder in folders { place.cameFrom[folder.name] = time }
                // The owner has said that these are its.
                place.left = place.left.map { left in left.filter { name in !folders.contains { NotesPlaces.isSame($0.name, name) } } }
            }
        }
    }

    /// Adds files from some folders to a project's place, a new one when it has none, and the line where
    /// it's missing. `change` says in the record where they're from, by the names they were added under.
    /// How many notes that added. Whatever fails, it's all as it was.
    private func add(to project: String, _ places: inout NotesPlaces, _ time: Date, from sources: (NotesPlaces) -> [(folder: URL, files: [String])], change: (inout NotesPlaces.Place, _ added: Set<String>) -> Void) throws -> Int {
        let known = places.folder(of: project), name = known ?? places.newFolder(for: project, root: root)
        let target = NotesPlaces.folder(name, in: data)
        var place = places.place(name, for: project, root: root)
        if let theirs = try another(ledToBy: project, places) {
            throw PlaybookError(message: "\(project)'s settings lead to \(theirs.place.project)'s notes, as a copy's do. Take those settings out on the Notes page first.")
        }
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
        let old = aside(name), had = ClaudeNotes.files(in: target)
        // Left over from one that was stopped.
        if manager.fileExists(atPath: old.path) { try trash(old) }
        var undo: [() throws -> Void] = []
        do {
            let all = NotesPlaces.folder(in: data)
            // Left empty, it would look as if the record in it was lost. `rmdir` only takes an empty one.
            if !manager.fileExists(atPath: all.path) { undo.append { rmdir(all.path) } }
            try NotesPlaces.makeFolder(in: data)
            if manager.fileExists(atPath: partial.path) { try trash(partial) }
            if known != nil { try manager.copyItem(at: target, to: partial) } else { try manager.createDirectory(at: partial, withIntermediateDirectories: false) }
            undo.append { if manager.fileExists(atPath: partial.path) { try trash(partial) } }
            var moved = 0
            for source in sources(places) { moved += try join(source.files, of: source.folder, into: partial) }
            change(&place, Set(ClaudeNotes.files(in: partial)).subtracting(had))

            if known != nil {
                try manager.moveItem(at: target, to: old)
                undo.append { try manager.moveItem(at: old, to: target) }
            }
            try manager.moveItem(at: partial, to: target)
            undo.append { try trash(target) }
            if known != nil { try catchUp(target, with: old, had: had) }

            let record = NotesPlaces.url(data), before = manager.contents(atPath: record.path)
            place.movedAt = time
            // What was new in a place that was here still is.
            if known == nil { place.seenAt = time }
            places.places[name] = place
            try places.save(to: data)
            undo.append { if let before { try before.write(to: record, options: .atomic) } else { try trash(record) } }

            for folder in place.settingsFolders {
                let settings = path(place, folder), hadLine = NotesSetting.notesFolder(in: settings) != nil
                let added = try NotesSetting.add(target, to: settings, copies: copies, now: now())
                if !hadLine { undo.append { try takeOut(name, of: settings, madeFile: added.madeFile, excluded: added.excluded) } }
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

    /// Brings the notes of a project that's being served: moves what's surely its own, or starts an empty
    /// place. Does nothing where its notes are here already. How many notes moved.
    func moveForServing(_ project: String) throws -> Int {
        let time = now()
        return try locked {
            var places = try record()
            // A worktree's notes are its repo's. A line that leads to notes kept here is a copy's, and they stay
            // whoever's they are.
            guard !NotesPlaces.isAnothers(project, root: root, data: data) else { return 0 }
            guard places.folder(of: project) == nil, places.place(ledToBy: project, root: root, data: data) == nil else { return 0 }
            try stopIfLost()
            try followPast(places)
            let folders = ClaudeNotes.folders(root: root, home: home, map: FolderFile.load(from: data), moves: FolderMoves.load(from: data))
            let takes = NotesPage.servingTakes(NotesPage.rows(places: places, folders: folders, data: data), project: project)
            if let why = takes.why { throw PlaybookError(message: why) }
            // Claude's own folder is known even when it's empty, for a session that's running now.
            let sure = takes.sources, empty = surelyOwn(project, places).subtracting(sure.map(\.name)).sorted()
            let sources = sure + empty.map { ClaudeNotes.Folder(name: $0, folder: claude($0), place: .project(project), isHere: true, files: []) }
            return try add(to: project, &places, time, from: { places in sources.map { ($0.folder, new(in: $0, places)) } }) { place, _ in
                for folder in sources { place.cameFrom[folder.name] = time }
            }
        }
    }

    /// Puts back the notes from a backup, and says how many came, how many repos aren't here yet and
    /// what went wrong. What's here stays as it is. What Claude has of its own for a project comes along,
    /// because Claude no longer looks there once the project has its line.
    func restore(_ saved: [NotesBackup.Saved]) throws -> (added: Int, waiting: Int, problems: [String]) {
        try locked {
            var places = try record(), added = 0, waiting = 0, problems: [String] = []
            try followPast(places)
            for notes in saved {
                do {
                    guard canHaveLine(notes.project) else { throw PlaybookError(message: "That isn't a project here, so its notes weren't added.") }
                    let known = places.folder(of: notes.project), name = known ?? places.newFolder(for: notes.project, root: root)
                    added += try fill(name, with: notes, isNew: known == nil)
                    guard known == nil else { continue }
                    var place = places.place(name, for: notes.project, root: root)
                    (place.seenAt, place.waitsForRepo) = (now(), true)
                    // Nothing came from there yet, so all of it is late, until the repo has its line.
                    for folder in surelyOwn(place.project, places) where place.cameFrom[folder] == nil { place.cameFrom[folder] = place.movedAt }
                    places.places[name] = place
                    try places.save(to: data)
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
        project.isEmpty || !manager.fileExists(atPath: root + "/" + project) || NotesPlaces.withOwnNotes(NotesPlaces.projects(in: data), root: root).contains(project)
    }

    /// Copies over what Claude saved at the old places since the notes last came from there. A repo that
    /// wasn't here when its notes came from a backup gets its line once it is.
    func bringLateNotes() -> (brought: Int, problems: [String]) {
        do {
            return try locked {
                var places = try record(), brought = 0, problems: [String] = []
                do { try followPast(places) } catch { problems.append(error.localizedDescription) }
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

    /// Puts what a session saved in the folder of a place that's no more with the rest of its notes, where
    /// Claude has them now.
    private func followPast(_ places: NotesPlaces) throws {
        for (name, past) in places.gone.sorted(by: { $0.key < $1.key }) where !past.backIn.isEmpty {
            let left = NotesPlaces.folder(name, in: data), files = ClaudeNotes.files(in: left)
            guard !files.isEmpty else {
                // A session can have made the folder and saved nothing in it.
                if manager.fileExists(atPath: left.path) { try trash(left) }
                continue
            }
            for folder in past.backIn {
                let there = claude(folder), had = ClaudeNotes.files(in: there), index = NotesIndex.read(in: there)
                try manager.createDirectory(at: there, withIntermediateDirectories: true)
                _ = try join(files, of: left, into: there)
                // Notes that came here from there since are told by their date, and these are new.
                guard let last = places.lastCame(from: folder) else { continue }
                let isIndexNew = NotesIndex.read(in: there) != index
                for file in ClaudeNotes.files(in: there) where (!had.contains(file) || file == NotesIndex.fileName && isIndexNew) && !ClaudeNotes.isLater(there.appendingPathComponent(file), than: last) {
                    try manager.setAttributes([.modificationDate: now()], ofItemAtPath: there.appendingPathComponent(file).path)
                }
            }
            try trash(left)
        }
    }

    /// Trashes Claude's copies of a place's notes. Only `memory`: its parent holds the session logs.
    func removeOldCopies(_ place: String) throws {
        try locked {
            var places = try record()
            _ = try bring(place, &places)
            guard let kept = places.places[place] else { return }
            var isGone = false
            for name in kept.cameFrom.keys.sorted() where manager.fileExists(atPath: claude(name).path) {
                let old = ClaudeNotes.Folder(name: name, folder: claude(name), place: .general, files: ClaudeNotes.files(in: claude(name)))
                guard places.isOldCopy(old, of: kept) else { continue }
                try trash(old.folder)
                isGone = true
            }
            guard isGone else { return }
            // With those gone, a note of the same name that's saved there isn't a newer version of one of these.
            places.places[place]!.edited = ClaudeNotes.files(in: NotesPlaces.folder(place, in: data)).filter { $0 != NotesIndex.fileName }
            try places.save(to: data)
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
            let holders = places.holders(in: data, root: root)[name] ?? []
            if let was = place.was {
                // Claude looks where the repo is now, whoever's the notes are.
                guard holders.count == 1 || !manager.fileExists(atPath: root + "/" + was) else {
                    throw PlaybookError(message: "\(was) had the notes in \(AgentGuide.abbreviate(kept.path)), and another repo is in its place now. Choose whose they are on the Notes page first.")
                }
                place.project = holders.count == 1 ? holders[0] : was
            }

            // A session can have made the folder again where Graphitree's was before it moved.
            for line in Set(place.settingsFolders.compactMap({ NotesSetting.notesFolder(in: path(place, $0)) })) where isHere && NotesPlaces.isLeftBehind(line, name, data) && manager.fileExists(atPath: line) {
                let there = URL(fileURLWithPath: line)
                _ = try join(ClaudeNotes.files(in: there), of: there, into: kept)
            }

            let had = ClaudeNotes.files(in: kept), backIn = place.settingsFolders.map { claudes(path(place, $0), place) }
            func partial(_ folder: String) -> URL { claude(folder).appendingPathExtension("partial") }
            var undo: [() throws -> Void] = [], isOut: Set<String> = []
            do {
                // Claude's own folders change last, so when a settings file can't, they're as they were.
                for folder in backIn where isHere {
                    if manager.fileExists(atPath: partial(folder).path) { try trash(partial(folder)) }
                    undo.append {
                        guard manager.fileExists(atPath: partial(folder).path) else { return }
                        // It has what was in Claude's own, which went to the Trash right before.
                        if isOut.contains(folder), !manager.fileExists(atPath: claude(folder).path) { return try manager.moveItem(at: partial(folder), to: claude(folder)) }
                        try trash(partial(folder))
                    }
                    try manager.createDirectory(at: partial(folder), withIntermediateDirectories: true)
                    for file in had { try copy(kept.appendingPathComponent(file), to: partial(folder).appendingPathComponent(file)) }
                }
                // Also out of a copy of the repo, because the notes go away.
                for settings in holders.filter({ $0 != place.project }).map({ root + "/" + $0 }) {
                    try takeLine(out: settings, of: name, place)
                    undo.append { _ = try NotesSetting.add(kept, to: settings, copies: copies, now: now()) }
                }
                for folder in place.settingsFolders {
                    let settings = path(place, folder), line = NotesSetting.notesFolder(in: settings)
                    takeLines(outOfWorktreesOf: settings, of: name, madeFile: place.madeSettings.contains(folder))
                    // A line that names another folder isn't ours to take out. What was opened for these notes
                    // still is, because another project can get this place's name.
                    let isTheirs = line.map { !NotesSetting.isSame($0, kept) && !NotesPlaces.isLeftBehind($0, name, data) && manager.fileExists(atPath: $0) } ?? false
                    try takeOut(name, of: settings, andLine: !isTheirs, madeFile: place.madeSettings.contains(folder), excluded: !isTheirs && place.excluded.contains(folder))
                    if line != nil, !isTheirs { undo.append { _ = try NotesSetting.add(kept, to: settings, copies: copies, now: now()) } }
                }
                let sure = place.left == nil ? surelyOwn(place.project, places) : []
                for folder in backIn where isHere {
                    // Some can be there that never came here, as when the repo moved to a place Claude knew.
                    let there = claude(folder), others = new(in: .init(name: folder, folder: there, place: .general, files: []), places)
                    _ = try join(others, of: there, into: partial(folder))
                    isOut.insert(folder)
                    if manager.fileExists(atPath: there.path) { try trash(there) }
                    try manager.moveItem(at: partial(folder), to: there)
                    places.fill(folder, from: name)
                    if !others.isEmpty, !sure.contains(where: { NotesPlaces.isSame($0, folder) }) { places.places[name]!.leave([folder]) }
                }
                // With the folder gone, nothing that came from Claude's is anywhere else.
                if !isHere { places.places[name]!.cameFrom = [:] }
                places.retire(name, of: place.project, backIn: backIn, root: root)
                try places.save(to: data)
            } catch {
                for step in undo.reversed() { try? step() }
                throw error
            }
            guard isHere else { return }
            for folder in backIn { try catchUp(claude(folder), with: kept, had: had) }
            try trash(kept)
        }
    }

    /// Puts every place back, for uninstalling. One that can't be doesn't stop the rest.
    func putBackAll() -> [String] {
        if let problem = NotesPlaces.problem(in: data) { return [problem] }
        var problems: [String] = []
        do { try locked { try followPast(NotesPlaces.load(from: data)) } } catch { problems.append(error.localizedDescription) }
        return problems + NotesPlaces.load(from: data).places.keys.sorted().compactMap { name in
            do { try putBack(name) } catch { return error.localizedDescription }
            return nil
        }
    }

    /// The places that are there, with a folder whose settings don't lead to them.
    func brokenLines() -> [String] {
        let places = NotesPlaces.current(in: data, root: root).places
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
                            if let line = NotesSetting.notesFolder(in: settings), !manager.fileExists(atPath: line) || NotesPlaces.isLeftBehind(line, name, data) {
                                let there = URL(fileURLWithPath: line)
                                if manager.fileExists(atPath: line) { _ = try join(ClaudeNotes.files(in: there), of: there, into: target) }
                                try takeOut(name, of: settings, madeFile: false, excluded: false)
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

    // MARK: Whose

    /// The owner says whose the notes are that were nobody's. They join the ones that project has, and
    /// nobody else has their line after that.
    func give(_ name: String, to project: String) throws {
        try locked {
            var places = try record()
            guard let had = places.places[name], had.was != nil else { throw PlaybookError(message: "These notes are a project's already. Read the page again.") }
            guard NotesPlaces.projects(in: data).contains(project), WorkflowServing.mainCheckout(of: root + "/" + project) == nil else {
                throw PlaybookError(message: "\(project) isn't one of your projects.")
            }
            try recover(name)
            let given = NotesPlaces.folder(name, in: data), real = FolderMoves.realPath(root + "/" + project)
            let holders = (places.holders(in: data, root: root)[name] ?? []).map { root + "/" + $0 }, others = holders.filter { FolderMoves.realPath($0) != real }
            func takeLines() throws { for other in others { try takeLine(out: other, of: name, had) } }

            if places.folder(of: project) != nil {
                _ = try add(to: project, &places, now(), from: { _ in [(given, ClaudeNotes.files(in: given))] }) { place, added in
                    // Claude's folders for them aren't this project's, or not for sure.
                    place.left = Set(place.left ?? []).union(had.cameFrom.keys.filter { place.cameFrom[$0] == nil }).sorted()
                    place.cameFrom.merge(had.cameFrom, uniquingKeysWith: max)
                    // An older note of the same name that Claude still saves never takes the place of one of these.
                    place.edited = Set(place.edited ?? []).union(added).subtracting([NotesIndex.fileName]).sorted()
                }
                // They stay on the page until this is done. Given again, they're the same notes and add nothing.
                try takeLines()
                places.retire(name, of: project, backIn: [], root: root)
                try places.save(to: data)
                guard manager.fileExists(atPath: given.path), let into = places.folder(of: project) else { return }
                try catchUp(NotesPlaces.folder(into, in: data), with: given, had: [])
                try trash(given)
                return
            }
            var place = had
            if others.count == holders.count {
                // A copy of another project's repo still has that one's line.
                if let theirs = try another(ledToBy: project, places) { try takeLine(out: root + "/" + project, of: theirs.name, theirs.place) }
                (place.madeSettings, place.excluded) = ([], [])
                note(try NotesSetting.add(given, to: root + "/" + project, copies: copies, now: now()), for: NotesPlaces.Place.own, in: &place)
            }
            place.belong(to: project)
            places.places[name] = place
            try places.save(to: data)
            try takeLines()
        }
    }

    /// The place of another project that this one's settings lead to, as those of a copy do. The ones that
    /// are nobody's come first: with the line gone, nobody would know that they were this project's.
    private func another(ledToBy project: String, _ places: NotesPlaces) throws -> (name: String, place: NotesPlaces.Place)? {
        guard !project.isEmpty, let name = places.place(ledToBy: project, root: root, data: data), let place = places.places[name], place.project != project else { return nil }
        if let was = place.was { throw PlaybookError(message: "\(project)'s settings lead to other notes, which were \(was)'s. Say whose those are first.") }
        return (name, place)
    }

    /// The record follows a folder that Graphitree has just moved.
    func followMove(from old: String, to new: String) throws -> Int { try locked { try NotesPlaces.followMove(from: old, to: new, root: root, in: data) } }

    /// Takes the line out of a copy of a project's repo, so that Claude keeps the copy's notes by itself.
    func takeLine(outOf project: String, to name: String) throws {
        try locked {
            let places = try record()
            guard let place = places.places[name], place.project != project, places.holders(in: data, root: root)[name]?.contains(project) == true else { return }
            try takeLine(out: root + "/" + project, of: name, place)
        }
    }

    /// What Graphitree made in a repo is in its copies too.
    private func takeLine(out settings: String, of name: String, _ place: NotesPlaces.Place) throws {
        takeLines(outOfWorktreesOf: settings, of: name, madeFile: place.madeSettings.contains(NotesPlaces.Place.own))
        try takeOut(name, of: settings, madeFile: place.madeSettings.contains(NotesPlaces.Place.own), excluded: place.excluded.contains(NotesPlaces.Place.own))
    }

    /// A worktree can have a copy of its repo's settings file. Claude goes by the repo's, and an older one by
    /// the copy. One that can't be changed keeps its line: no other project gets a folder of this name, and
    /// what's saved there follows.
    private func takeLines(outOfWorktreesOf repo: String, of name: String, madeFile: Bool) {
        for tree in FolderMoves.worktreeLinks(of: repo).linked {
            try? takeOut(name, of: tree, andLine: NotesSetting.notesFolder(in: tree).map { isOurs($0, name) } ?? false, madeFile: madeFile, excluded: false)
        }
    }

    /// Takes the settings for a place's notes out of a folder, also those from before Graphitree's folder moved.
    private func takeOut(_ name: String, of settings: String, andLine: Bool = true, madeFile: Bool, excluded: Bool) throws {
        try NotesSetting.remove(from: settings, isOurs: { isOurs($0, name) }, andLine: andLine, madeFile: madeFile, excluded: excluded, copies: copies, now: now())
    }

    /// Whether a path in a settings file is a place's folder, also where Graphitree's was before it moved.
    private func isOurs(_ path: String, _ name: String) -> Bool {
        NotesSetting.isSame(path, NotesPlaces.folder(name, in: data)) || NotesPlaces.isLeftBehind((path as NSString).expandingTildeInPath, name, data)
    }

    /// The names Claude gives a project's own folder where they're surely nobody else's, now or before. The
    /// general notes are saved in the folders of the projects folder and the home folder.
    private func surelyOwn(_ project: String, _ places: NotesPlaces) -> Set<String> {
        guard !project.isEmpty else { return Set([root, home].flatMap { [FolderMoves.realPath($0), $0] }.map(ClaudeNotes.folderName)) }
        let moves = FolderMoves.load(from: data)
        return ClaudeNotes.own(project, root: root, map: FolderFile.load(from: data)).filter { !places.wasAnothers($0, at: project, than: project, root: root, moves: moves) }
    }

    /// Claude's folders that a place's notes come over from by themselves: the ones that some came from
    /// and that are surely its project's, and always were. Once another place has the name of one too, the
    /// doubt stays, because what that one saved is still there when it's gone.
    private func sources(of place: inout NotesPlaces.Place, _ places: NotesPlaces) -> [String] {
        let there = place.cameFrom.keys.filter { !place.hasLeft($0) && manager.fileExists(atPath: claude($0).path) }.sorted(), project = place.project
        guard !project.isEmpty, !there.isEmpty else { return there }
        let map = FolderFile.load(from: data), back = there.filter { places.isBack($0, than: project, root: root) }
        let shared = back + there.filter { ClaudeNotes.isAnothers($0, than: project, root: root, map: map) }
        if !shared.isEmpty { place.leave(shared) }
        let own = ClaudeNotes.own(project, root: root, map: map), mine = there.filter { !back.contains($0) }
        guard !own.isSuperset(of: mine) else { return mine }
        let folders = ClaudeNotes.folders(root: root, home: home, map: map, moves: [])
        return mine.filter { name in own.contains(name) || folders.contains { $0.name == name && $0.isNow(project) } }
    }

    private func new(in folder: ClaudeNotes.Folder, _ places: NotesPlaces) -> [String] {
        // As it is now. The page read it a while ago.
        var folder = folder
        folder.files = ClaudeNotes.files(in: folder.folder)
        return places.new(in: folder)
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
        let changed = ClaudeNotes.files(in: kept).filter { $0 != NotesIndex.fileName && ClaudeNotes.isLater(kept.appendingPathComponent($0), than: place.movedAt) }
        let all = Set(place.edited ?? []).union(changed)
        return all.isEmpty ? nil : all.sorted()
    }

    func locked<T>(_ work: () throws -> T) throws -> T {
        guard let done = try FileLock.with(locks.appendingPathComponent("notes.lock"), until: Date.now.addingTimeInterval(10), work) else {
            throw PlaybookError(message: "Graphitree is busy changing notes somewhere else. Try again in a moment.")
        }
        return done
    }

    /// With notes ticked for a backup, a record that isn't there was lost. A new one would let the next
    /// backup go over the good one with next to nothing.
    func stopIfLost() throws {
        guard !NotesPlaces.isThere(in: data), NotesBackup.isTicked(in: data) else { return }
        let file = "\(NotesPlaces.folderName)/\(NotesPlaces.fileName)"
        throw PlaybookError(message: "\(file) isn't there, though a backup takes your notes. Get the \(NotesPlaces.folderName) folder back from the Trash or from that backup. If it's gone for good, press Leave Notes Out in Folders › Back Up first.")
    }

    /// The record as the folders are now, saved when that changed whose something is.
    func record() throws -> NotesPlaces {
        try NotesPlaces.stopIfUnreadable(in: data)
        // It says where projects are, and what's a rename.
        try FolderFile.stopIfUnreadable(in: data)
        let saved = NotesPlaces.load(from: data), places = saved.current(in: data, root: root)
        if places != saved { try places.save(to: data) }
        return places
    }

    private func path(_ place: NotesPlaces.Place, _ folder: String) -> String { place.path(of: folder, root: root, home: home) }

    private func claude(_ name: String) -> URL { ClaudeNotes.projectsFolder(home: home).appendingPathComponent(name).appendingPathComponent("memory", isDirectory: true) }

    /// The folder that Claude goes by for a project or a folder with settings: its true path's. The one that
    /// notes came from can spell it another way, in capitals too, and be the same.
    private func claudes(_ settings: String, _ place: NotesPlaces.Place) -> String {
        let real = ClaudeNotes.folderName(for: FolderMoves.realPath(settings)), spelled = ClaudeNotes.folderName(for: settings)
        func known(_ name: String) -> String? {
            place.cameFrom.keys.sorted().first { $0 == name || NotesPlaces.isSame($0, name) && FolderMoves.realPath(claude($0).path) == FolderMoves.realPath(claude(name).path) }
        }
        return known(real) ?? known(spelled) ?? real
    }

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

    /// The files that have a name already, `deploy.md` and `deploy-2.md`, and the next one that's free.
    private func names(_ file: String, _ taken: [String: String]) -> (taken: [String], free: String) {
        let name = file as NSString, end = name.pathExtension.isEmpty ? "" : "." + name.pathExtension
        var there: [String] = [], next = file
        while let known = taken[next.lowercased()] {
            there.append(known)
            next = "\(name.deletingPathExtension)-\(there.count + 1)\(end)"
        }
        return (there, next)
    }

    /// Adds some files of one of Claude's folders to what's being filled, and says how many notes that added.
    private func join(_ files: [String], of source: URL, into folder: URL) throws -> Int {
        var renamed: [String: String] = [:], added = 0
        for file in files where file != NotesIndex.fileName {
            let taken = names(in: folder)
            let from = source.appendingPathComponent(file).resolvingSymlinksInPath()
            // It can be here already, also under the name it got when this was stopped half-way before.
            let (same, name) = names(file, taken)
            if let there = same.first(where: { manager.contentsEqual(atPath: from.path, andPath: folder.appendingPathComponent($0).path) }) {
                renamed[file] = there
                continue
            }
            try copy(from, to: folder.appendingPathComponent(name))
            renamed[file] = name
            if Note.isNote(file) { added += 1 }
        }
        let from = source.appendingPathComponent(NotesIndex.fileName), to = folder.appendingPathComponent(NotesIndex.fileName)
        guard !files.isEmpty, manager.fileExists(atPath: from.path) else { return added }
        let isAll = files.count == ClaudeNotes.files(in: source).count
        // The first index is taken as it is, headings and all.
        if isAll && !manager.fileExists(atPath: to.path) && renamed.allSatisfy({ $0.key == $0.value }) {
            try copy(from, to: to)
        } else {
            var index = NotesIndex.read(in: folder), theirs = NotesIndex.read(in: source)
            if !isAll { theirs.lines = theirs.lines.filter { NotesIndex.note(on: $0).map { renamed[$0] != nil } ?? files.contains(NotesIndex.fileName) } }
            let before = index
            index.join(theirs, renamed: renamed)
            if index != before { try Data(index.text.utf8).write(to: to, options: .atomic) }
        }
        return added
    }

    /// Brings what Claude saved in a folder of notes while others were joining them. Claude waits for no
    /// lock. `had` is what was in there before.
    private func catchUp(_ target: URL, with old: URL, had: [String]) throws {
        let changed = ClaudeNotes.files(in: old).filter { !manager.contentsEqual(atPath: old.appendingPathComponent($0).path, andPath: target.appendingPathComponent($0).path) }
        for file in changed where file != NotesIndex.fileName && had.contains(file) {
            let to = target.appendingPathComponent(file)
            if manager.fileExists(atPath: to.path) { try manager.removeItem(at: to) }
            try copy(old.appendingPathComponent(file), to: to)
        }
        _ = try join(changed.filter { $0 == NotesIndex.fileName || !had.contains($0) }, of: old, into: target)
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
        var count = 0, sawLate = false
        let left = place.left, from = sources(of: &place, places)
        if place.left != left {
            places.places[name] = place
            try places.save(to: data)
        }
        for folder in from {
            let source = claude(folder), last = places.lastCame(from: folder)!
            func isLate(_ file: URL) -> Bool { ClaudeNotes.isLater(file, than: last) }
            var renamed: [String: String] = [:], replaced: Set<String> = []
            for file in ClaudeNotes.files(in: source) where file != NotesIndex.fileName {
                let from = source.appendingPathComponent(file).resolvingSymlinksInPath(), taken = names(in: kept)
                guard isLate(from) else { continue }
                (sawLate, place.cameFrom[folder]) = (true, time)
                guard !taken.values.contains(where: { manager.contentsEqual(atPath: from.path, andPath: kept.appendingPathComponent($0).path) }) else { continue }
                var into = taken[file.lowercased()] ?? file
                if taken[file.lowercased()] != nil && (edited?.contains(into) == true || ClaudeNotes.isLater(kept.appendingPathComponent(into), than: since)) {
                    into = names(file, taken).free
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
            if isIndexLate { (sawLate, place.cameFrom[folder]) = (true, time) }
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
