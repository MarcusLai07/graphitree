import Foundation

/// The line in a folder's `.claude/settings.local.json` that tells Claude Code where its notes are, and
/// with it that Claude may open that one folder without asking. Both are put in and taken out as text,
/// so the rest of the file stays as its owner wrote it.
enum NotesSetting {
    static let key = "autoMemoryDirectory"
    /// Claude's setting for folders outside the repo that it may open, and the one that's in.
    private static let folders = "additionalDirectories", permissions = "permissions"
    private static let local = ".claude/settings.local.json"
    private static let header = "# Graphitree's notes line, so it stays out of git"
    private static var manager: FileManager { .default }

    private static func file(_ folder: String) -> URL { URL(fileURLWithPath: folder).appendingPathComponent(local) }
    private static func shown(_ folder: String) -> String { AgentGuide.abbreviate(file(folder).path) }
    private static func isBlank(_ data: Data) -> Bool { data.allSatisfy { [0x20, 0x0A, 0x0D, 0x09].contains($0) } }
    private static func read(_ folder: String) -> Data { (try? Data(contentsOf: file(folder))) ?? Data() }

    private static func settings(_ data: Data) -> NSDictionary? {
        if isBlank(data) { return [:] }
        guard String(data: data, encoding: .utf8) != nil else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary
    }

    /// `folder` is a project's, the projects folder or the home folder. Claude takes a path from `~` too.
    static func notesFolder(in folder: String) -> String? { (settings(read(folder))?[key] as? NSString)?.expandingTildeInPath }

    /// Whether a path written in the file means this folder, however it's spelled.
    static func isSame(_ path: String, _ folder: URL) -> Bool { plain(path) == plain(folder.path) }

    static func plain(_ path: String) -> String {
        FolderMoves.realPath(URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path).lowercased()
    }

    static func problem(in folder: String, for notes: URL) -> String? {
        if let problem = unusable(folder) { return problem }
        guard let value = settings(read(folder))?[key] else { return nil }
        if let path = value as? String, isSame(path, notes) { return nil }
        return "\(shown(folder)) already names another notes folder, so it wasn't changed."
    }

    /// Why the file mustn't be written, whatever it names, or nil.
    private static func unusable(_ folder: String) -> String? {
        guard manager.fileExists(atPath: folder) else { return "\(AgentGuide.abbreviate(folder)) isn't there." }
        for path in [folder + "/.claude", file(folder).path] {
            let isThere = manager.fileExists(atPath: path)
            let isDeadLink = !isThere && (try? manager.destinationOfSymbolicLink(atPath: path)) != nil
            if isDeadLink || isThere && !FolderMoves.realPath(path).hasPrefix(FolderMoves.realPath(folder) + "/") {
                return "\(shown(folder)) is behind a link that leads outside its folder, so it wasn't changed."
            }
        }
        if manager.fileExists(atPath: file(folder).path), (try? Data(contentsOf: file(folder))).flatMap(settings) == nil {
            return "\(shown(folder)) can't be read as settings (plain JSON, without comments), so it wasn't changed."
        }
        let real = inGit(folder)
        for (place, name) in real.folder == folder ? [real] : [real, (folder, local)] {
            let url = URL(fileURLWithPath: place)
            guard GitExclude.isInGit(url) else { continue }
            guard let tracked = try? GitExclude.git(["ls-files", "--", ":(icase,literal)" + name], in: url) else {
                return "git can't say whether it tracks \(shown(folder)), so it wasn't changed."
            }
            if !tracked.isEmpty { return "git tracks \(shown(folder)), so it wasn't changed." }
        }
        return nil
    }

    /// Where git sees the file: its name in the folder it's really in. A link can lead to another repo,
    /// such as the one someone keeps their settings files in.
    private static func inGit(_ folder: String) -> (folder: String, name: String) {
        let path = file(folder).path, parent = folder + "/.claude"
        guard manager.fileExists(atPath: parent) else { return (folder, local) }
        let real = manager.fileExists(atPath: path) ? FolderMoves.realPath(path) : FolderMoves.realPath(parent) + "/settings.local.json"
        guard real != FolderMoves.realPath(folder) + "/" + local else { return (folder, local) }
        return ((real as NSString).deletingLastPathComponent, (real as NSString).lastPathComponent)
    }

    static func add(_ notes: URL, to folder: String, copies: URL, now: Date) throws -> (madeFile: Bool, excluded: Bool) {
        if let problem = problem(in: folder, for: notes) { throw PlaybookError(message: problem) }
        guard settings(read(folder))?[key] == nil else { return (false, false) }
        // Git is told first, so it never sees the file. That takes a moment, and Claude writes the file
        // too, so it's read after.
        let excluded = try exclude(folder)
        do {
            let isNew = !manager.fileExists(atPath: file(folder).path), old = read(folder)
            guard settings(old)?[key] == nil else { throw PlaybookError(message: "\(shown(folder)) was changed just now. Try again.") }
            let path = notes.path, isEmpty = !isNew && isBlank(old)
            let start = isEmpty ? Data("{\(access(path))}".utf8) : allowing(path, in: isNew ? Data("{\n}\n".utf8) : old)
            let new = isEmpty ? old + Data(blank(entry(path) + ", " + access(path)).utf8) : inserting(entry(path), into: start)
            guard settings(new) == with(path, for: key, in: settings(start) ?? [:]) else { throw PlaybookError(message: "The line couldn't be added to \(shown(folder)) without changing something else, so it wasn't changed.") }
            try keepCopy(of: folder, in: copies, now: now)
            try AgentSetup.write(new, to: file(folder).path)
            return (isNew, excluded)
        } catch {
            if excluded { try? include(folder) }
            throw error
        }
    }

    /// `isOurs` says which folders were opened for these notes. The line stays, with `andLine` off, when it's
    /// the owner's own by now.
    static func remove(from folder: String, isOurs: (String) -> Bool, andLine: Bool = true, madeFile: Bool, excluded: Bool, copies: URL, now: Date) throws {
        guard manager.fileExists(atPath: folder) else { return }
        if manager.fileExists(atPath: file(folder).path) {
            func left() -> (old: Data, new: Data?, isGone: Bool) {
                let old = read(folder), new = removing(from: old, isOurs: isOurs, andLine: andLine)
                return (old, new, madeFile && new.flatMap(settings)?.count == 0)
            }
            let before = left()
            // A file that nothing comes out of can be anyone's, git's too.
            if before.new != before.old || before.isGone {
                if let problem = unusable(folder) { throw PlaybookError(message: problem) }
                // Asking git takes a moment, and Claude writes the file too, so it's read again.
                let (_, new, isGone) = left()
                guard let new else { throw PlaybookError(message: "Graphitree's settings couldn't be taken out of \(shown(folder)) without changing something else. Take them out by hand.") }
                try keepCopy(of: folder, in: copies, now: now)
                if isGone { try manager.removeItem(at: file(folder)) } else { try AgentSetup.write(new, to: file(folder).path) }
            }
        }
        // One that Graphitree made and that has other settings by now would show up in git.
        if excluded, !(madeFile && manager.fileExists(atPath: file(folder).path)) { try include(folder) }
    }

    // MARK: The two settings, as text

    /// Any text in JSON. What a program made of a letter or a slash in it doesn't matter.
    private static let string = "\"(?:[^\"\\\\]|\\\\.)*\""

    private static func quoted(_ text: String) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
    }

    private static func entry(_ path: String) -> String { "\"\(key)\": " + quoted(path) }
    private static func list(_ path: String) -> String { "\"\(folders)\": [\(quoted(path))]" }
    private static func access(_ path: String) -> String { "\"\(permissions)\": {\(list(path))}" }

    /// What's put in a blank file: a shape nothing else gives, so that it can be made blank again.
    private static func blank(_ entries: String) -> String { "{ \(entries) }\n" }

    private static func with(_ value: Any?, for key: String, in settings: NSDictionary) -> NSDictionary {
        let all = NSMutableDictionary(dictionary: settings)
        all[key] = value
        return all
    }

    /// Right after the first `{`.
    private static func inserting(_ entry: String, into data: Data) -> Data {
        let text = String(decoding: data, as: UTF8.self) as NSString
        return inserting(entry, at: NSMaxRange(text.range(of: "{")), in: text)
    }

    /// First in the object or the list that opens just before `place`, on a line of its own where that has lines.
    private static func inserting(_ entry: String, at place: Int, in text: NSString) -> Data {
        let rest = text.substring(from: place)
        let lineEnd = rest.range(of: "^[ \t]*\r?\n", options: .regularExpression).map { rest[$0].utf8.contains(13) ? "\r\n" : "\n" }
        let indent = rest.range(of: "(?<=\n)[ \t]+(?=\")", options: .regularExpression).map { String(rest[$0]) } ?? "  "
        let isEmpty = rest.range(of: "^\\s*[}\\]]", options: .regularExpression) != nil
        let line = (lineEnd.map { $0 + indent } ?? "") + entry + (isEmpty ? "" : lineEnd == nil ? ", " : ",")
        return Data(text.replacingCharacters(in: NSRange(location: place, length: 0), with: line).utf8)
    }

    /// With the notes' folder among the ones Claude may open. Without it Claude still reads and saves its
    /// notes, so a file whose own permissions can't take it is left as it is.
    private static func allowing(_ path: String, in data: Data) -> Data {
        guard !isBlank(data), let before = settings(data), let own = (before[permissions] ?? [:]) as? NSDictionary, let had = (own[folders] ?? []) as? [String],
              !had.contains(where: { isSame($0, URL(fileURLWithPath: path)) }) else { return data }
        let (opening, entry) = own[folders] != nil ? ("\"\(folders)\"\\s*:\\s*\\[", quoted(path))
            : before[permissions] != nil ? ("\"\(permissions)\"\\s*:\\s*\\{", list(path)) : ("\\{", access(path))
        let after = with(with([path] + had, for: folders, in: own), for: permissions, in: before)
        // The same words can be somewhere else in the file too. Only one of the places gives these settings.
        let text = String(decoding: data, as: UTF8.self) as NSString
        return matches(opening, text).lazy.map { inserting(entry, at: NSMaxRange($0), in: text) }.first { settings($0) == after } ?? data
    }

    /// Without the line and what was opened for the notes, or nil when that can't be done without changing
    /// something else.
    private static func removing(from data: Data, isOurs: (String) -> Bool, andLine: Bool) -> Data? {
        guard let before = settings(data) else { return nil }
        if andLine, let line = before[key] as? String {
            let text = String(decoding: data, as: UTF8.self)
            // One from before there was a second setting has only the line.
            for shape in [blank(entry(line) + ", " + access(line)), blank(entry(line))] where text.hasSuffix(shape) {
                let start = Data(text.dropLast(shape.count).utf8)
                if isBlank(start) { return start }
            }
        }
        guard let data = disallowing(isOurs, in: data), !opens(isOurs, in: data), let now = settings(data) else { return nil }
        return !andLine || now[key] == nil ? data : removing("\"\(key)\"\\s*:\\s*\(string)", from: data, leaving: with(nil, for: key, in: now))
    }

    private static func disallowing(_ isOurs: (String) -> Bool, in data: Data) -> Data? {
        var data = data
        while let now = settings(data), let own = now[permissions] as? NSDictionary, var left = own[folders] as? [Any], let index = left.firstIndex(where: { ($0 as? String).map(isOurs) ?? false }) {
            left.remove(at: index)
            let list = "\"\(folders)\"\\s*:\\s*\\[\\s*\(string)\\s*,?\\s*\\]"
            // With nothing left in it, the list goes, and so do permissions with only that. A file where they
            // can't keeps an empty one, which means the same.
            let ways = left.isEmpty ? [("\"\(permissions)\"\\s*:\\s*\\{\\s*\(list)\\s*,?\\s*\\}", with(nil, for: permissions, in: now)),
                                       (list, with(with(nil, for: folders, in: own), for: permissions, in: now))] : []
            // A whole entry: between two that have a comma at their ends, there's text that looks like one.
            let entry = (string + "(?=\\s*[,\\]])", with(with(left, for: folders, in: own), for: permissions, in: now))
            guard let new = (ways + [entry]).lazy.compactMap({ removing($0.0, from: data, leaving: $0.1) }).first else { return nil }
            data = new
        }
        return data
    }

    /// Whether any list of folders in the text still has one of these. Of a setting that's there twice,
    /// `settings` has the first and Claude goes by the last.
    private static func opens(_ isOurs: (String) -> Bool, in data: Data) -> Bool {
        let text = String(decoding: data, as: UTF8.self) as NSString
        return matches("\"\(folders)\"\\s*:\\s*\\[(?:[^\"\\]]|\(string))*+\\]", text).contains { place in
            let list = text.substring(with: place) as NSString
            return matches(string, list).contains { item in
                ((try? JSONSerialization.jsonObject(with: Data(list.substring(with: item).utf8), options: .fragmentsAllowed)) as? String).map(isOurs) ?? false
            }
        }
    }

    private static func matches(_ pattern: String, _ text: NSString) -> [NSRange] {
        ((try? NSRegularExpression(pattern: pattern))?.matches(in: text as String, range: NSRange(location: 0, length: text.length)) ?? []).map(\.range)
    }

    /// Takes out the one place that leaves these settings: as it was added, with the comma after it. Then
    /// where someone has since put it last, with the comma before it. Then on its own.
    private static func removing(_ found: String, from data: Data, leaving: NSDictionary) -> Data? {
        let text = String(decoding: data, as: UTF8.self) as NSString
        for pattern in ["\r?\n[ \t]*\(found)\\s*,", "\(found)\\s*, ?", "\\s*,\\s*\(found)", "(?:\r?\n[ \t]*)?\(found)"] {
            for match in matches(pattern, text) {
                let new = Data(text.replacingCharacters(in: match, with: "").utf8)
                if settings(new) == leaving { return new }
            }
        }
        return nil
    }

    /// Outside the repo, because the file can hold private settings, and one for each change.
    private static func keepCopy(of folder: String, in copies: URL, now: Date) throws {
        guard manager.fileExists(atPath: file(folder).path) else { return }
        try manager.createDirectory(at: copies, withIntermediateDirectories: true)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "\((folder as NSString).lastPathComponent) \(format.string(from: now))"
        let free = (1...).lazy.map { copies.appendingPathComponent(name + ($0 == 1 ? "" : " \($0)") + " settings.local.json") }
            .first { !manager.fileExists(atPath: $0.path) }!
        try manager.copyItem(at: file(folder).resolvingSymlinksInPath(), to: free)
    }

    // MARK: Git

    private static func excludedLines(_ folder: String) throws -> String {
        let place = inGit(folder)
        return header + "\n" + (try GitExclude.line(for: place.name, in: URL(fileURLWithPath: place.folder))) + "\n"
    }

    /// Hides the file from git where git would see it, and says whether it had to.
    private static func exclude(_ folder: String) throws -> Bool {
        let place = inGit(folder)
        guard GitExclude.isInGit(URL(fileURLWithPath: place.folder)) else { return false }
        // 0 is ignored already and 1 isn't. Anything else is git not working here.
        let status = try RepoGit.run(["check-ignore", "-q", place.name], in: place.folder).status
        guard status != 0 else { return false }
        guard status == 1 else { throw PlaybookError(message: "git can't say whether it ignores \(shown(folder)), so it wasn't changed.") }
        let list = try WorkflowServing.excludeURL(repo: place.folder)
        var text = try GitExclude.text(list)
        if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
        try AgentSetup.write(text + excludedLines(folder), to: list.path)
        return true
    }

    private static func include(_ folder: String) throws {
        let list = try WorkflowServing.excludeURL(repo: inGit(folder).folder)
        let text = try GitExclude.text(list)
        try AgentSetup.write(text.replacingOccurrences(of: excludedLines(folder), with: ""), to: list.path)
    }
}
