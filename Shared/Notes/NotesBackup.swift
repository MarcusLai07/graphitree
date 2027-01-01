import Foundation

/// Which of the notes kept here go in a graph's backup: those of the main folders you ticked for it,
/// and no others. Each backup can go to another account, so what can't be told stays on this Mac.
enum NotesBackup {
    /// The tick for the general notes. No main folder has a slash in its name.
    static let general = "/general"

    /// A main folder, or an area made in Arrange, that can be ticked.
    struct Row: Equatable, Identifiable, Sendable {
        let id: String, title: String
        /// How many notes there are of its projects.
        let count: Int
        /// Your own rules go by this tick too.
        var hasRules = false

        /// What the tick takes, beside its title.
        var words: String { !hasRules ? "\(count)" : count == 0 ? "your own rules" : "\(count) and your own rules" }
        var spoken: String {
            if hasRules, count == 0 { return "Include your own rules" }
            return "Include \(counted(count, "note")) from \(title)" + (hasRules ? " and your own rules" : "")
        }
    }

    /// What can be ticked for a graph: its own folders that have notes, then the general notes. One
    /// that's ticked and has none now shows too, so that it can be taken off.
    static func folders(for graph: GraphPlan, owners: DecisionOwners, data: URL) -> [Row] {
        var counts: [String: Int] = [:]
        for (name, place) in places(in: data) {
            guard let tick = tick(for: place.project, in: graph.id, owners) else { continue }
            counts[tick, default: 0] += ClaudeNotes.files(in: NotesPlaces.folder(name, in: data)).filter(Note.isNote).count
        }
        for tick in graph.backup.notesFrom { counts[tick, default: 0] += 0 }
        // Your own rules go by the general notes' tick, so it's offered for them alone too.
        let hasRules = hasRules(data)
        if hasRules { counts[general, default: 0] += 0 }
        return counts.map { Row(id: $0, title: title(of: $0, owners), count: $1, hasRules: hasRules && $0 == general) }
            .sorted { ($0.id == general ? 1 : 0, $0.title) < ($1.id == general ? 1 : 0, $1.title) }
    }

    /// Whether any backup takes notes.
    static func isTicked(in data: URL) -> Bool { (GraphPlans.load(from: data) ?? []).contains { !$0.backup.notesFrom.isEmpty } }

    static func title(of tick: String, _ owners: DecisionOwners) -> String { tick == general ? "General" : owners.folderName(tick) }

    /// Who could read the notes in a backup, by what GitHub last said about its repo.
    static func readers(of plan: BackupPlan, visibility: BackupRemote.Visibility?) -> String {
        guard plan.destination == .github else { return "They stay on this Mac, in the backup's own folder." }
        let repo = "\(plan.login ?? "?")/\(plan.repo)"
        switch visibility {
        case .onlyOwner: return "\(repo) is private: you and anyone you invited to it can read them."
        case .missing: return "\(repo) will be private: only you can read them until you invite someone."
        case .everyone: return "\(repo) is public, so nothing goes there until you make it private."
        case nil: return "Whoever can open \(repo) can read them. Graphitree only backs up to a private repo."
        }
    }

    /// The tick a project's notes wait for in a graph's backup, or nil when they go in none of it.
    private static func tick(for project: String, in graph: String, _ owners: DecisionOwners) -> String? {
        guard !project.isEmpty else { return general }
        guard let place = owners.notesPlace(of: project, in: graph), !place.isStray else { return nil }
        return place.folder
    }

    /// The files for a graph's backup by their path in it, and what was left out of the ticked folders, in words.
    static func files(for graph: GraphPlan, owners: DecisionOwners, data: URL) throws -> (files: [String: Data], leftOut: [String]) {
        let ticked = Set(graph.backup.notesFrom), places = places(in: data)
        // No tick is offered for these, so they're named whatever is ticked.
        let strays = places.values.map(\.project).sorted().compactMap { project -> String? in
            guard let place = owners.notesPlace(of: project, in: graph.id), place.isStray else { return nil }
            let main = ProjectPlaces.mainFolder(of: project)
            return "\(project): \(owners.isLabelled(main) ? "it's in \(main)" : "\(main) has no label"), so its notes stay on this Mac, though you put it in \(owners.folderName(place.folder))"
        }
        guard !ticked.isEmpty else { return ([:], strays) }
        let unclaimed = places.sorted { $0.key < $1.key }.compactMap { name, place -> String? in
            guard let was = place.was, let tick = tick(for: was, in: graph.id, owners), ticked.contains(tick) else { return nil }
            return "\(name): they were \(was)'s, and it isn't clear whose they are now, so they stay on this Mac until you say on the Notes page"
        }
        // What can't be read or isn't there never counts as empty, because that would go over a good backup.
        try NotesPlaces.stopIfUnreadable(in: data)
        if !NotesPlaces.isThere(in: data) {
            throw PlaybookError(message: "\(NotesPlaces.folderName)/\(NotesPlaces.fileName) isn't there, so nobody can tell whose notes are whose, and nothing was backed up. The last backup stays as it is.")
        }
        let others = owners.namesOfOthers(than: graph.id, also: places.values.map(\.lastProject))
        var files: [String: Data] = [:], leftOut = strays + unclaimed, own = NotesPlaces()

        if ticked.contains(general), !hasRules(data), manager.fileExists(atPath: OwnRules.folder(data).path) {
            throw PlaybookError(message: "Your own rules aren't in \(rulesFile) any more, so nothing was backed up. The last backup stays as it is. Get the file back from the Trash, or move the \(OwnRules.folderName) folder there too.")
        }
        if ticked.contains(general), hasRules(data) {
            leftOut += OwnRules.besides(data).map { "\(OwnRules.folderName)/\($0): only \(OwnRules.fileName) is backed up from there" }
            let url = OwnRules.url(data)
            if !isPlain(OwnRules.folder(data), .typeDirectory) || !isPlain(url, .typeRegular) {
                leftOut.append("\(rulesFile): it's a link to another file")
            } else {
                guard let bytes = try? Data(contentsOf: url) else { throw PlaybookError(message: "Your own rules in \(rulesFile) can't be read, so nothing was backed up. The last backup stays as it is.") }
                if let text = String(data: bytes, encoding: .utf8) {
                    if let why = problem(text, others) { leftOut.append("\(rulesFile): \(why)") } else { files[rulesFile] = bytes }
                } else {
                    leftOut.append("\(rulesFile): it isn't text")
                }
            }
        }

        for (name, place) in places.sorted(by: { $0.key < $1.key }) {
            guard let tick = tick(for: place.project, in: graph.id, owners), ticked.contains(tick) else { continue }
            let folder = NotesPlaces.folder(name, in: data)
            guard manager.fileExists(atPath: folder.path) else {
                throw PlaybookError(message: "The notes on \(place.project.isEmpty ? "general" : place.project) aren't in \(NotesPlaces.folderName)/\(name) any more, so nothing was backed up. The last backup stays as it is. Get the folder back from the Trash, or press Put Back in Notes to let them go.")
            }
            guard isPlain(folder, .typeDirectory) else {
                leftOut.append("\(name): its folder is a link")
                continue
            }
            var texts: [String: String] = [:], held: [String] = []
            for file in ClaudeNotes.files(in: folder) {
                let url = folder.appendingPathComponent(file)
                func leave(_ why: String) {
                    leftOut.append("\(name)/\(file): \(why)")
                    held.append(file)
                }
                guard isPlain(url, .typeRegular) else { leave("it's a link to another file"); continue }
                guard let bytes = try? Data(contentsOf: url) else { throw PlaybookError(message: "The note \(name)/\(file) can't be read, so nothing was backed up. The last backup stays as it is.") }
                guard let text = String(data: bytes, encoding: .utf8) else { leave("it isn't text"); continue }
                if file == NotesIndex.fileName {
                    texts[file] = text
                } else if let why = problem(file + "\n" + text, others) {
                    leave(why)
                } else {
                    files["\(NotesPlaces.folderName)/\(name)/\(file)"] = bytes
                    texts[file] = text
                }
            }
            // What a clean-up kept of the index can have the lines of those too, also of one that's retired since.
            for file in texts.keys.sorted() where !held.isEmpty && NotesCleanUp.isIndexCopy(file) {
                leftOut.append("\(name)/\(file): it lists notes that stay on this Mac")
                (files["\(NotesPlaces.folderName)/\(name)/\(file)"], texts[file]) = (nil, nil)
            }
            let index = texts.removeValue(forKey: NotesIndex.fileName)
            guard !texts.isEmpty else { continue }
            if let index {
                files["\(NotesPlaces.folderName)/\(name)/\(NotesIndex.fileName)"] = Data(kept(of: NotesIndex(text: index), notes: Set(texts.keys), held: held, others).text.utf8)
            }
            own.places[name] = .init(project: place.project)
        }
        if !own.places.isEmpty { files["\(NotesPlaces.folderName)/\(NotesPlaces.fileName)"] = try own.encoded() }
        return (files, leftOut)
    }

    // MARK: Bringing them back

    /// One project's notes in a backup, by the path each file had. An empty project is the general notes.
    struct Saved: Equatable, Sendable {
        let project: String
        var files: [String: Data]
    }

    /// The notes in a fetched backup, with what's damaged in words. Links aren't followed, because a repo
    /// could have one to any file on this Mac.
    static func saved(in backup: URL) -> (notes: [Saved], lost: [String]) {
        let shown = "\(NotesPlaces.folderName)/\(NotesPlaces.fileName)"
        guard manager.fileExists(atPath: NotesPlaces.url(backup).path) else { return ([], []) }
        guard isPlain(NotesPlaces.folder(in: backup), .typeDirectory), isPlain(NotesPlaces.url(backup), .typeRegular),
              let record = try? NotesPlaces.read(Data(contentsOf: NotesPlaces.url(backup))) else { return ([], ["\(shown) can't be read, so no notes come back"]) }
        var notes: [Saved] = [], lost: [String] = []
        for (name, place) in record.places.sorted(by: { $0.key < $1.key }) {
            let folder = NotesPlaces.folder(name, in: backup)
            guard NotesPlaces.isSafe(name, place), isPlain(folder, .typeDirectory) else {
                lost.append("The notes on \(place.project.isEmpty ? "general" : place.project): \(shown) doesn't lead to them")
                continue
            }
            var found = Saved(project: place.project, files: [:])
            for file in ClaudeNotes.files(in: folder) {
                if isPlain(folder.appendingPathComponent(file), .typeRegular), let bytes = manager.contents(atPath: folder.appendingPathComponent(file).path), String(data: bytes, encoding: .utf8) != nil {
                    found.files[file] = bytes
                } else {
                    lost.append("\(NotesPlaces.folderName)/\(name)/\(file) can't be read")
                }
            }
            if !found.files.isEmpty { notes.append(found) }
        }
        return (notes, lost)
    }

    /// Your own rules in a fetched backup, with what's damaged in words. No link is followed.
    static func savedRules(in backup: URL) -> (rules: Data?, lost: [String]) {
        guard hasRules(backup) else { return (nil, []) }
        guard isPlain(OwnRules.folder(backup), .typeDirectory), isPlain(OwnRules.url(backup), .typeRegular),
              let bytes = manager.contents(atPath: OwnRules.url(backup).path), String(data: bytes, encoding: .utf8) != nil else { return (nil, ["\(rulesFile) can't be read"]) }
        return (bytes, [])
    }

    // MARK: -

    /// Your own rules' path in a backup, as in Graphitree's folder.
    static let rulesFile = "\(OwnRules.folderName)/\(OwnRules.fileName)"

    /// Whether something is there, a link that leads nowhere too.
    static func hasRules(_ data: URL) -> Bool { (try? manager.attributesOfItem(atPath: OwnRules.url(data).path)) != nil }

    private static var manager: FileManager { .default }

    private static func places(in data: URL) -> [String: NotesPlaces.Place] {
        NotesPlaces.current(in: data, root: GraphSource(outDirectory: data).rootPath).places
    }

    /// Whether something is there and is a file or folder itself, not a link to one.
    private static func isPlain(_ url: URL, _ type: FileAttributeType) -> Bool { (try? manager.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == type }

    private static func problem(_ text: String, _ others: NSRegularExpression?) -> String? {
        if SessionDigest.hasSecret(text) { return "it looks like it has a key or password in it" }
        return isNaming(text, others) ? "it names a project from another graph" : nil
    }

    /// Names are written with their accents and without.
    static func withoutAccents(_ text: String) -> String { text.folding(options: .diacriticInsensitive, locale: nil) }

    private static func isNaming(_ text: String, _ others: NSRegularExpression?) -> Bool {
        let text = withoutAccents(text)
        return others?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// The index with only the lines of the notes that go in, and its own words, less any that lead to one
    /// that's held back. A key can go over several lines, so when there's one anywhere, only the lines
    /// of notes are kept.
    private static func kept(of index: NotesIndex, notes: Set<String>, held: [String], _ others: NSRegularExpression?) -> NotesIndex {
        var index = index
        let isClean = !SessionDigest.hasSecret(index.text)
        // From the start of its name: `garden-deploy.md` isn't `deploy.md`.
        let links = held.flatMap { file in
            ["(?<![\\w-]|\\w/)" + NSRegularExpression.escapedPattern(for: file), NSRegularExpression.escapedPattern(for: "[[\((file as NSString).deletingPathExtension)]]")]
        }
        index.lines = index.lines.filter { line in
            guard problem(line, others) == nil, !links.contains(where: { line.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }) else { return false }
            return NotesIndex.note(on: line).map(notes.contains) ?? isClean
        }
        return index
    }
}
