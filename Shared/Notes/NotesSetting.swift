import Foundation

/// The one line in a folder's `.claude/settings.local.json` that tells Claude Code where its notes
/// are. It's put in and taken out as text, so the rest of the file stays as its owner wrote it.
enum NotesSetting {
    static let key = "autoMemoryDirectory"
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
            let new = isNew ? Data("{\n  \(entry(notes.path))\n}\n".utf8) : inserting(notes.path, into: old)
            let after = NSMutableDictionary(dictionary: settings(old) ?? [:])
            guard after[key] == nil else { throw PlaybookError(message: "\(shown(folder)) was changed just now. Try again.") }
            after[key] = notes.path
            guard settings(new) == after else { throw PlaybookError(message: "The line couldn't be added to \(shown(folder)) without changing something else, so it wasn't changed.") }
            try keepCopy(of: folder, in: copies, now: now)
            try AgentSetup.write(new, to: file(folder).path)
            return (isNew, excluded)
        } catch {
            if excluded { try? include(folder) }
            throw error
        }
    }

    static func remove(from folder: String, madeFile: Bool, excluded: Bool, copies: URL, now: Date) throws {
        guard manager.fileExists(atPath: folder) else { return }
        if manager.fileExists(atPath: file(folder).path) {
            if let problem = unusable(folder) { throw PlaybookError(message: problem) }
            let old = read(folder), before = settings(old) ?? [:]
            let after = NSMutableDictionary(dictionary: before)
            after.removeObject(forKey: key)
            let isGone = madeFile && after.count == 0
            if before[key] != nil || isGone {
                let new = before[key] == nil ? old : removing(from: old, value: before[key] as? String ?? "", leaving: after)
                guard let new else { throw PlaybookError(message: "The line couldn't be taken out of \(shown(folder)) without changing something else. Take it out by hand.") }
                try keepCopy(of: folder, in: copies, now: now)
                if isGone { try manager.removeItem(at: file(folder)) } else { try AgentSetup.write(new, to: file(folder).path) }
            }
        }
        // One that Graphitree made and that has other settings by now would show up in git.
        if excluded, !(madeFile && manager.fileExists(atPath: file(folder).path)) { try include(folder) }
    }

    // MARK: The line

    private static func entry(_ path: String) -> String {
        let quoted = (try? JSONSerialization.data(withJSONObject: path, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data()
        return "\"\(key)\": " + String(decoding: quoted, as: UTF8.self)
    }

    /// Right after the first `{`, on a line of its own where the file has lines. A blank file gets a
    /// shape nothing else gives, so that it can be made blank again.
    private static func inserting(_ path: String, into data: Data) -> Data {
        if isBlank(data) { return data + Data("{ \(entry(path)) }\n".utf8) }
        let text = String(decoding: data, as: UTF8.self) as NSString
        let brace = text.range(of: "{").location + 1
        let rest = text.substring(from: brace)
        let lineEnd = rest.range(of: "^[ \t]*\r?\n", options: .regularExpression).map { rest[$0].utf8.contains(13) ? "\r\n" : "\n" }
        let indent = rest.range(of: "(?<=\n)[ \t]+(?=\")", options: .regularExpression).map { String(rest[$0]) } ?? "  "
        let isEmpty = rest.range(of: "^\\s*\\}", options: .regularExpression) != nil
        let line = (lineEnd.map { $0 + indent } ?? "") + entry(path) + (isEmpty ? "" : lineEnd == nil ? ", " : ",")
        return Data(text.replacingCharacters(in: NSRange(location: brace, length: 0), with: line).utf8)
    }

    private static func removing(from data: Data, value: String, leaving: NSDictionary) -> Data? {
        let text = String(decoding: data, as: UTF8.self) as NSString
        let blank = "{ \(entry(value)) }\n"
        if text.hasSuffix(blank) {
            let start = Data(text.substring(to: text.length - (blank as NSString).length).utf8)
            if isBlank(start) { return start }
        }
        let found = "\"\(key)\"\\s*:\\s*\"(?:[^\"\\\\]|\\\\.)*\""
        // As it was added, with the comma after it. Then where someone has since put it last, with
        // the comma before it. Then on its own.
        for pattern in ["\r?\n[ \t]*\(found)\\s*,", "\(found)\\s*, ?", "\\s*,\\s*\(found)", "(?:\r?\n[ \t]*)?\(found)"] {
            let matches = (try? NSRegularExpression(pattern: pattern))?.matches(in: text as String, range: NSRange(location: 0, length: text.length)) ?? []
            for match in matches {
                let new = Data(text.replacingCharacters(in: match.range, with: "").utf8)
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
        let status = try ProcessRunner.run("/usr/bin/git", ["-C", place.folder, "check-ignore", "-q", place.name], timeout: 20).status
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
