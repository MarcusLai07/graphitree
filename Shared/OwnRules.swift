import Foundation

/// Your own text in `~/.claude/CLAUDE.md`, kept in Graphitree's `rules/me.md` instead, with one line left
/// there that points to it. Yours is everything outside the blocks Graphitree writes: those stay where
/// they are, because it keeps them up to date there. The home folder is always passed in.
enum OwnRules {
    enum State: Equatable, Sendable {
        case none
        /// Yours are in Claude's file, with this many lines that say something.
        case withClaude(lines: Int)
        /// The line points here. `more` is how many lines of yours were added beside it since.
        case kept(more: Int)
        /// They're here, and no line points to them, as after a restore. `beside` is how many lines of yours
        /// Claude's file still has.
        case notTold(beside: Int)
        /// The line names a file that isn't there. `isHere` is whether the open folder has yours.
        case leadsNowhere(String, isHere: Bool)
        /// The line names the rules of another of Graphitree's folders.
        case elsewhere(String)
    }

    static let folderName = "rules", fileName = "me.md"
    /// How Claude's file was when yours moved, so that they go back to where they were. It's about this Mac
    /// only, so no backup takes it.
    static let recordName = "moved.json"

    static func folder(_ data: URL) -> URL { data.appendingPathComponent(folderName, isDirectory: true) }
    static func url(_ data: URL) -> URL { folder(data).appendingPathComponent(fileName) }
    static func record(_ data: URL) -> URL { folder(data).appendingPathComponent(recordName) }

    /// Claude reads the file an `@` names. A space in a path has a backslash before it.
    static func pointer(to data: URL) -> String { "@" + url(data).path.replacingOccurrences(of: " ", with: "\\ ") }

    static func claudeFile(home: String) -> String { home + "/.claude/CLAUDE.md" }

    static func state(data: URL, home: String) throws -> State {
        let lines = Parts(try AgentSetup.text(at: claudeFile(home: home)) ?? "").own
            .flatMap { $0.split(whereSeparator: \.isNewline).map(String.init) }
            .filter { !$0.allSatisfy(\.isWhitespace) }
        let targets = lines.compactMap(target)
        let isHere = FileManager.default.fileExists(atPath: url(data).path)
        if targets.contains(where: { isSame($0, url(data).path) }) {
            guard isHere else { return .leadsNowhere(url(data).path, isHere: false) }
            return .kept(more: lines.filter { line in !(target(line).map { isSame($0, url(data).path) } ?? false) }.count)
        }
        if let other = targets.first(where: { FileManager.default.fileExists(atPath: $0) }) { return .elsewhere(other) }
        if let gone = targets.first { return .leadsNowhere(gone, isHere: isHere) }
        if isHere { return .notTold(beside: lines.count) }
        return lines.isEmpty ? .none : .withClaude(lines: lines.count)
    }

    /// What moving yours does where Claude's file is one that git has, as with a folder of dotfiles, or nil.
    /// Nothing is lost here, but the repo is where another Mac gets them from.
    static func inGit(home: String) -> String? {
        let real = URL(fileURLWithPath: FolderMoves.realPath(claudeFile(home: home))), folder = real.deletingLastPathComponent()
        guard GitExclude.isInGit(folder), let has = try? GitExclude.git(["ls-files", "--", ":(icase,literal)" + real.lastPathComponent], in: folder), !has.isEmpty else { return nil }
        return "git keeps this file, in \(AgentGuide.abbreviate(folder.path)). After the move that repo has only the line, so another Mac that gets the file from it doesn't have your rules."
    }

    /// What to know before moving yours: which other places read Claude's file, or nil.
    static func toKnow(home: String) -> String? {
        let all = [inGit(home: home), openCode(home: home)].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: " ")
    }

    /// OpenCode reads Claude's file while it has no global `AGENTS.md`. Whether it follows an `@` line isn't
    /// in its documentation.
    private static func openCode(home: String) -> String? {
        let folder = home + "/.config/opencode"
        guard FileManager.default.fileExists(atPath: folder), !FileManager.default.fileExists(atPath: folder + "/AGENTS.md") else { return nil }
        return "OpenCode reads this file too while it has none of its own, and may find only the line. Add Your Rules in AI Models gives it one."
    }

    /// Other files in the folder, which yours may name. They're in no backup and don't go back with yours.
    static func besides(_ data: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder(data).path)) ?? []).filter { !$0.hasPrefix(".") && $0 != fileName && $0 != recordName }.sorted()
    }

    /// Whether an uninstall has rules to put back: ones that Claude's file points to. Where that can't be
    /// told, putting back is tried, so that what's wrong is said.
    static func isToPutBack(data: URL, home: String) -> Bool {
        guard FileManager.default.fileExists(atPath: url(data).path) else { return false }
        switch try? state(data: data, home: home) {
        case .kept, .leadsNowhere, nil: return true
        case .withClaude, .notTold, .elsewhere, .some(.none): return false
        }
    }

    // MARK: - The line

    /// The file a line points to, when it's an `@` line to the rules of one of Graphitree's folders.
    private static func target(_ line: String) -> String? {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard line.hasPrefix("@") else { return nil }
        let written = line.dropFirst().replacingOccurrences(of: "\\ ", with: "\u{0}")
        guard !written.contains(where: \.isWhitespace) else { return nil }
        let path = (written.replacingOccurrences(of: "\u{0}", with: " ") as NSString).expandingTildeInPath
        let end = "/\(folderName)/\(fileName)"
        guard path.hasPrefix("/"), path.hasSuffix(end) else { return nil }
        let data = URL(fileURLWithPath: String(path.dropLast(end.count)), isDirectory: true)
        return data.lastPathComponent == DataFolder.name || DataFolder.isOne(data) ? path : nil
    }

    private static func isSame(_ one: String, _ other: String) -> Bool { NotesSetting.plain(one) == NotesSetting.plain(other) }

    /// Whether a line points to the open folder's rules, or to none that are there. Those are Graphitree's
    /// to change. One that points to another folder's rules is left as yours.
    private static func isOurs(_ line: String, _ data: URL) -> Bool {
        guard let path = target(line) else { return false }
        return isSame(path, url(data).path) || !FileManager.default.fileExists(atPath: path)
    }

    // MARK: - The text

    /// A file as the stretches of yours with Graphitree's blocks between them: one more of the first.
    struct Parts {
        var own: [String] = [], blocks: [String] = []
        private static let marked = MarkedBlock(markers: [(RulesBlock.startMarker, RulesBlock.endMarker), (AgentSetup.startMarker, AgentSetup.endMarker)])

        init(_ text: String) {
            var from = text.startIndex
            for range in Self.marked.ranges(in: text) {
                own.append(String(text[from..<range.lowerBound]))
                blocks.append(String(text[range]))
                from = range.upperBound
            }
            own.append(String(text[from...]))
        }

        var text: String { zip(own, blocks).map { $0 + $1 }.joined() + own[own.count - 1] }
    }

    /// The blank lines before, what says something, and what follows it.
    private static func split(_ stretch: String) -> (lead: String, core: String, trail: String) {
        guard let first = stretch.firstIndex(where: { !$0.isWhitespace }), let last = stretch.lastIndex(where: { !$0.isWhitespace }) else { return (stretch, "", "") }
        let start = stretch[..<first].lastIndex(where: \.isNewline).map { stretch.index(after: $0) } ?? stretch.startIndex
        let end = stretch.index(after: last)
        return (String(stretch[..<start]), String(stretch[start..<end]), String(stretch[end...]))
    }

    /// The text with each line changed, and its line break kept. Nil takes the line out.
    private static func lines(of text: String, _ change: (String) -> String?) -> String {
        var result = "", rest = Substring(text)
        while !rest.isEmpty {
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            let next = end == rest.endIndex ? end : rest.index(after: end)
            if let line = change(String(rest[..<end])) { result += line + rest[end..<next] }
            rest = rest[next...]
        }
        return result
    }

    /// Whether a text has all the lines of another one, one after the other.
    private static func holds(_ text: String, _ part: String) -> Bool {
        func lines(_ text: String) -> [Substring] { text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) }
        let all = lines(text), some = lines(part)
        return part.isEmpty || all.indices.contains { all[$0...].starts(with: some) }
    }

    /// A relative `@` starts from the folder of the file it's in. In `me.md` it would name another file, so
    /// one that names a file beside `CLAUDE.md` says where that is. What's written as code stays.
    private static func absoluteImports(_ text: String, home: String) -> String {
        var fenced = false
        return lines(of: text) { line in
            let start = line.drop(while: \.isWhitespace)
            if start.hasPrefix("```") || start.hasPrefix("~~~") {
                fenced.toggle()
                return line
            }
            guard !fenced else { return line }
            return line.components(separatedBy: "`").enumerated().map { $0.offset % 2 == 0 ? absolute($0.element, home: home) : $0.element }.joined(separator: "`")
        }
    }

    private static func absolute(_ text: String, home: String) -> String {
        guard let imports = try? NSRegularExpression(pattern: "(?<!\\S)@((?:\\\\ |\\S)+)") else { return text }
        // A `CLAUDE.md` that's a link can have them beside the file it leads to.
        let real = (FolderMoves.realPath(claudeFile(home: home)) as NSString).deletingLastPathComponent
        let folders = [(path: home + "/.claude", written: "~/.claude"), (path: real, written: real.replacingOccurrences(of: " ", with: "\\ "))]
        var result = text
        for match in imports.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range(at: 1), in: text) else { continue }
            var path = String(text[range])
            guard !path.hasPrefix("/"), !path.hasPrefix("~") else { continue }
            func beside(_ path: String) -> String? {
                let path = path.hasPrefix("./") ? String(path.dropFirst(2)) : path
                return folders.first { folder in
                    var isFolder: ObjCBool = false
                    let file = folder.path + "/" + path.replacingOccurrences(of: "\\ ", with: " ")
                    return FileManager.default.fileExists(atPath: file, isDirectory: &isFolder) && !isFolder.boolValue
                }.map { $0.written + "/" + path }
            }
            // A full stop or a bracket after it is the sentence's.
            while !path.isEmpty, beside(path) == nil, let last = path.last, ".,;:!?)".contains(last) { path.removeLast() }
            guard !path.isEmpty, let whole = beside(path), let written = Range(NSRange(location: match.range(at: 1).location, length: path.utf16.count), in: result) else { continue }
            result.replaceSubrange(written, with: whole)
        }
        return result
    }

    // MARK: - Moving and putting back

    struct Record: Codable, Equatable {
        /// The stretches of yours as they were, and as they were left.
        var original: [String]
        var written: [String]
        /// What went to `me.md`. Once that's been changed, this says nothing about it.
        var mine: String
    }

    /// What the files would be after a move: `me.md`, the record when there can be one, and Claude's file.
    static func moving(_ claude: String, mine: String?, record: Record?, data: URL, home: String) -> (mine: String, record: Record?, claude: String) {
        let parts = Parts(claude), pointer = pointer(to: data)
        let pointed = parts.own.firstIndex { $0.split(whereSeparator: \.isNewline).contains { isOurs(String($0), data) } }
        let stripped = parts.own.map { lines(of: $0) { isOurs($0, data) ? nil : $0 } }
        let cores = stripped.map { split($0).core }
        let added = cores.filter { !$0.isEmpty }.map { absoluteImports($0, home: home) }.joined(separator: "\n\n")

        var new = mine ?? (added.isEmpty ? "" : added + "\n")
        // After a restore the same text can be in both. One that has all of the other is enough.
        if let mine, !added.isEmpty, !holds(split(mine).core, added) {
            new = holds(added, split(mine).core) ? added + "\n" : mine + (mine.hasSuffix("\n") ? "\n" : "\n\n") + added + "\n"
        }

        // The line goes where it was, or else where the first of yours was.
        let at = pointed ?? cores.firstIndex { !$0.isEmpty } ?? 0
        var left = parts
        for index in left.own.indices {
            let had = split(parts.own[index]), isLast = index == parts.blocks.count
            if index == at {
                var stretch = had.core.isEmpty ? pointer + (parts.blocks.isEmpty ? "\n" : "\n\n") : had.lead + pointer + had.trail
                if index > 0, !(stretch.first?.isNewline ?? false) { stretch = "\n" + stretch }
                if !(stretch.last?.isNewline ?? false) { stretch += "\n" }
                left.own[index] = stretch
            } else if !had.core.isEmpty {
                left.own[index] = isLast ? "\n" : "\n\n"
            }
        }
        let written = Parts(left.text).own

        // A record says how to get from what's left back to what was there, so it has to cover all of `me.md`.
        var next: Record?
        if pointed == nil {
            if new == added + "\n" { next = Record(original: parts.own, written: written, mine: new) }
        } else if var record, record.mine == mine, record.original.count == parts.own.count {
            for index in record.original.indices where !cores[index].isEmpty {
                let was = split(record.original[index]), now = split(stripped[index])
                record.original[index] = was.core.isEmpty ? stripped[index] : was.lead + was.core + "\n\n" + now.core + was.trail
            }
            next = Record(original: record.original, written: written, mine: new)
        }
        return (new, next, left.text)
    }

    /// Claude's file with yours in it again. What's been added to it since stays.
    static func puttingBack(_ claude: String, mine: String, record: Record?, data: URL, home: String) -> String {
        var parts = Parts(claude)
        let core = split(mine).core
        func pointers(_ stretches: [String]) -> [Int] {
            stretches.indices.filter { stretches[$0].split(whereSeparator: \.isNewline).contains { isOurs(String($0), data) } }
        }
        func replacing(in stretch: String, with text: String, isPlaced: inout Bool) -> String {
            lines(of: stretch) { line in
                guard isOurs(line, data) else { return line }
                defer { isPlaced = true }
                return isPlaced || text.isEmpty ? nil : text
            }
        }

        var isPlaced = false
        // Where nothing but the blocks' own words changed, each stretch goes back as it was.
        if let record, record.mine == mine, record.original.count == parts.own.count, record.written.count == parts.own.count,
           let at = record.written.firstIndex(where: { $0.contains("/\(folderName)/\(fileName)") }), pointers(parts.own) == [at] {
            for index in parts.own.indices {
                let now = parts.own[index], was = split(record.original[index])
                if now == record.written[index] {
                    parts.own[index] = record.original[index]
                } else if index == at {
                    parts.own[index] = replacing(in: now, with: was.core, isPlaced: &isPlaced)
                } else {
                    let added = split(now)
                    if added.core.isEmpty {
                        parts.own[index] = record.original[index]
                    } else if !was.core.isEmpty {
                        parts.own[index] = added.lead + was.core + "\n\n" + added.core + added.trail
                    }
                }
            }
            return parts.text
        }

        parts.own = parts.own.map { replacing(in: $0, with: core, isPlaced: &isPlaced) }
        var text = parts.text
        guard !isPlaced, !core.isEmpty else { return text }
        // With no line to say where, as after a restore, Claude's file can have them already, or some of them.
        let cores = parts.own.map { absoluteImports(split($0).core, home: home) }
        guard !holds(cores.filter { !$0.isEmpty }.joined(separator: "\n\n"), core) else { return text }
        let some = cores.indices.filter { !cores[$0].isEmpty && holds(core, cores[$0]) }
        if let first = some.first {
            for index in some {
                let had = split(parts.own[index])
                parts.own[index] = index == first ? had.lead + core + had.trail : index == parts.blocks.count ? "\n" : "\n\n"
            }
            return parts.text
        }
        if !text.isEmpty { text += text.hasSuffix("\n") ? "\n" : "\n\n" }
        return text + core + "\n"
    }
}

// MARK: - What the Notes page says

extension OwnRules {
    static let title = "Your own rules"
}

extension OwnRules.State {
    var sentence: String {
        let file = "~/.claude/CLAUDE.md"
        switch self {
        case .none: return "There's nothing of your own in \(file) to move."
        case .withClaude(let lines): return "\(counted(lines, "line")) of your own in \(file)."
        case .kept(0): return "Kept in Graphitree. \(file) points to them."
        case .kept(let more): return "Kept in Graphitree. \(counted(more, "line")) \(more == 1 ? "was" : "were") added to \(file) since."
        case .notTold(0): return "Kept in Graphitree, but no line in \(file) points to them, so Claude doesn't read them."
        case .notTold(let beside): return "Kept in Graphitree, but no line in \(file) points to them. Claude reads the \(counted(beside, "line")) of your own there."
        case .leadsNowhere(let path, let isHere): return "\(file) points to \(AgentGuide.abbreviate(path)), which isn't there." + (isHere ? "" : " Get the file back, or take that line out.")
        case .elsewhere(let path):
            let data = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent().path
            return "Kept in \(AgentGuide.abbreviate(data)). Open that folder to change this."
        }
    }

    /// Said at the top of the page too, because a session without your rules doesn't show it.
    var warning: String? {
        switch self {
        case .notTold(beside: 0), .leadsNowhere: return "Claude Code doesn't read your own rules now. \(OwnRules.title), below, says why."
        case .none, .withClaude, .kept, .notTold, .elsewhere: return nil
        }
    }

    var canMove: Bool {
        switch self {
        case .withClaude, .notTold: return true
        case .leadsNowhere(_, let isHere): return isHere
        case .kept(let more): return more > 0
        case .none, .elsewhere: return false
        }
    }

    var canPutBack: Bool {
        switch self {
        case .kept, .notTold: return true
        case .none, .withClaude, .leadsNowhere, .elsewhere: return false
        }
    }

    var askMove: String {
        switch self {
        case .kept: return "The added lines go to the end of your rules in Graphitree, and leave ~/.claude/CLAUDE.md. \(Self.inBackup)"
        case .notTold: return "One line pointing to your rules goes into ~/.claude/CLAUDE.md. Anything else of your own there joins them in Graphitree. \(Self.inBackup)"
        case .leadsNowhere: return "The line in ~/.claude/CLAUDE.md is changed to point to your rules in this folder."
        case .none, .withClaude, .elsewhere: return "Your own text in ~/.claude/CLAUDE.md goes to Graphitree, and one line pointing there stays. Graphitree's own lines stay where they are. \(Self.inBackup) Put Back undoes this."
        }
    }

    private static let inBackup = "A backup that has General ticked takes your rules along."

    var askPutBack: String { "Your rules go back into ~/.claude/CLAUDE.md, and the file in Graphitree goes to the Trash." }
}

// MARK: - On the disk

extension NotesMover {
    /// Moves what's yours to `me.md` and leaves the line. `me.md` is written and read back first, and
    /// Claude's file is copied aside before it changes. Whatever fails, both are as they were.
    func moveOwnRules() throws {
        try locked {
            let state = try OwnRules.state(data: data, home: home)
            switch state {
            case .none, .kept(more: 0): return
            case .elsewhere(let path): throw Self.keptElsewhere(path)
            case .leadsNowhere(let path, isHere: false): throw Self.gone(path)
            case .withClaude, .kept, .notTold, .leadsNowhere: break
            }
            try stopIfLinked()
            let file = OwnRules.claudeFile(home: home), me = OwnRules.url(data)
            let before = try AgentSetup.text(at: file), mine = try AgentSetup.text(at: me.path)
            let after = OwnRules.moving(before ?? "", mine: mine, record: savedRecord(), data: data, home: home)

            var undo: [() throws -> Void] = []
            do {
                let folder = OwnRules.folder(data)
                if !FileManager.default.fileExists(atPath: folder.path) { undo.append { try trash(folder) } }
                try makeRulesFolder()
                if after.mine != mine {
                    undo.append { try restore(mine.map { Data($0.utf8) }, at: me) }
                    try write(Data(after.mine.utf8), to: me)
                }
                let record = OwnRules.record(data), had = FileManager.default.contents(atPath: record.path)
                undo.append { try restore(had, at: record) }
                if let next = after.record {
                    try write(JSONEncoder().encode(next), to: record)
                } else if had != nil {
                    try trash(record)
                }
                try change(file, from: before, to: after.claude)
            } catch {
                for step in undo.reversed() { try? step() }
                throw error
            }
            // With rules to back up and no notes, a backup needs to know that there are none. Not where some
            // were ticked before, because then they're lost.
            if !NotesPlaces.isThere(in: data), !NotesBackup.isTicked(in: data), ClaudeNotes.files(in: NotesPlaces.folder(in: data)).isEmpty { try? NotesPlaces().save(to: data) }
        }
    }

    /// Writes what's yours back into Claude's file, then `me.md` goes to the Trash. Other files beside it stop
    /// this, because yours may name them, except when uninstalling.
    func putBackOwnRules(isUninstalling: Bool = false) throws {
        try locked {
            let me = OwnRules.url(data)
            switch try OwnRules.state(data: data, home: home) {
            case .none, .withClaude: return
            case .elsewhere(let path): throw Self.keptElsewhere(path)
            case .leadsNowhere(let path, isHere: false): throw Self.gone(path)
            case .kept, .notTold, .leadsNowhere: break
            }
            try stopIfLinked()
            let besides = OwnRules.besides(data)
            guard isUninstalling || besides.isEmpty else {
                throw PlaybookError(message: "\(AgentGuide.abbreviate(OwnRules.folder(data).path)) also has \(besides.joined(separator: ", ")), which your rules may name. Move \(besides.count == 1 ? "it" : "them") out of there first.")
            }
            let file = OwnRules.claudeFile(home: home), before = try AgentSetup.text(at: file)
            guard let mine = try AgentSetup.text(at: me.path) else { return }
            let after = OwnRules.puttingBack(before ?? "", mine: mine, record: savedRecord(), data: data, home: home)
            if after != before { try change(file, from: before, to: after) }
            do {
                try trash(me)
            } catch {
                if after != before { try? restore(before.map { Data($0.utf8) }, at: URL(fileURLWithPath: file)) }
                throw error
            }
            let record = OwnRules.record(data)
            if FileManager.default.fileExists(atPath: record.path) { try? trash(record) }
            // The folder without your rules would say that they're lost. What else is in it stays.
            let folder = OwnRules.folder(data), left = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? ["?"]
            if left.allSatisfy({ $0 == ".DS_Store" }) { try? FileManager.default.removeItem(at: folder) }
            // The quiet backup goes by when something was last saved, and what's gone has no date.
            if NotesPlaces.isThere(in: data) { try? NotesPlaces.load(from: data).save(to: data) }
        }
    }

    /// Everything Graphitree keeps for Claude Code goes back to it, for uninstalling.
    func putBackEverything() -> [String] {
        var problems = putBackAll()
        if OwnRules.isToPutBack(data: data, home: home) {
            do { try putBackOwnRules(isUninstalling: true) } catch { problems.append(error.localizedDescription) }
        }
        return problems
    }

    /// The rules from a backup, where there are none. Claude's file isn't touched. False when yours stay.
    func restoreOwnRules(_ bytes: Data) throws -> Bool {
        try locked {
            try stopIfLinked()
            guard (try? FileManager.default.attributesOfItem(atPath: OwnRules.url(data).path)) == nil else { return false }
            try makeRulesFolder()
            try write(bytes, to: OwnRules.url(data))
            return true
        }
    }

    // MARK: -

    private static func keptElsewhere(_ path: String) -> PlaybookError {
        PlaybookError(message: "Your rules are kept in \(AgentGuide.abbreviate(path)). Open that Graphitree folder to change this.")
    }

    private static func gone(_ path: String) -> PlaybookError {
        PlaybookError(message: "~/.claude/CLAUDE.md points to \(AgentGuide.abbreviate(path)), which isn't there. Get the file back, or take that line out.")
    }

    /// A link could lead into a repo, and what's written there could be committed.
    private func stopIfLinked() throws {
        for url in [OwnRules.folder(data), OwnRules.url(data)] where (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil {
            throw PlaybookError(message: "\(AgentGuide.abbreviate(url.path)) is a link, so your rules weren't changed. Put a real \(url == OwnRules.url(data) ? "file" : "folder") there.")
        }
    }

    private func makeRulesFolder() throws {
        let folder = OwnRules.folder(data)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try DataFolder.hideFromGit(folder)
    }

    private func savedRecord() -> OwnRules.Record? {
        FileManager.default.contents(atPath: OwnRules.record(data).path).flatMap { try? JSONDecoder().decode(OwnRules.Record.self, from: $0) }
    }

    private func write(_ bytes: Data, to url: URL) throws {
        try bytes.write(to: url, options: .atomic)
        guard FileManager.default.contents(atPath: url.path) == bytes else {
            throw PlaybookError(message: "\(url.lastPathComponent) didn't read back as written, so nothing was moved.")
        }
    }

    private func restore(_ bytes: Data?, at url: URL) throws {
        if let bytes {
            try AgentSetup.write(bytes, to: url.path)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try trash(url)
        }
    }

    /// Changes Claude's file, unless someone else did since it was read.
    private func change(_ file: String, from before: String?, to after: String) throws {
        guard try AgentSetup.text(at: file) == before else { throw PlaybookError(message: "CLAUDE.md changed while this ran, so it was left alone. Try again.") }
        try AgentSetup.backUp(file, now: now())
        try AgentSetup.write(after, to: file)
    }
}
