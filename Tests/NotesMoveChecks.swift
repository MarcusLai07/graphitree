import Foundation
import JavaScriptCore

// Checks for moving Claude's notes into Graphitree's folder and putting them back, on made-up repos
// and a made-up home. Called from main.swift.

/// A made-up home with its mover, a clock that only moves when told, and a Trash of its own.
final class MadeUpMove {
    let made: MadeUpNotes
    var time = Date(timeIntervalSinceNow: 100)
    let trashed: URL

    init() throws {
        made = try MadeUpNotes()
        trashed = made.base.appendingPathComponent("Trash", isDirectory: true)
    }

    var mover: NotesMover {
        NotesMover(data: made.data, root: made.root, home: made.home, copies: made.copies, locks: made.base.appendingPathComponent("locks"),
                   trash: { [trashed] url in
                       let into = trashed.appendingPathComponent(UUID().uuidString, isDirectory: true)
                       try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true)
                       try FileManager.default.moveItem(at: url, to: into.appendingPathComponent(url.lastPathComponent))
                   }, now: { self.time })
    }

    func from(_ paths: String...) -> [ClaudeNotes.Folder] {
        let names = paths.map(ClaudeNotes.folderName)
        return names.compactMap { name in made.folders().first { $0.name == name } }
    }

    func kept(_ file: String) -> URL { NotesPlaces.folder(in: made.data).appendingPathComponent(file) }
    var places: [String: NotesPlaces.Place] { NotesPlaces.load(from: made.data).places }

    /// Saves a file as if at a later time, a minute after whatever happened last.
    func later(_ text: String, _ url: URL) throws {
        time += 60
        try made.write(text, to: url)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: url.path)
        time += 60
    }
}

/// Claude Code hides its settings file in git's own ignore list, which this Mac's repos would follow.
private func seeAll(_ made: MadeUpNotes, _ repo: String) throws { try made.git(repo, "config", "core.excludesFile", "/dev/null") }

private func settings(_ folder: String) -> URL { URL(fileURLWithPath: folder + "/.claude/settings.local.json") }

private func read(_ folder: String) -> NSDictionary? {
    (try? Data(contentsOf: settings(folder))).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? NSDictionary
}

/// The file as Claude Code reads it: nothing when there's a comma too many, and the last of a setting
/// that's there twice. Foundation forgives the one and goes by the first of the other.
private func asClaude(_ folder: String) -> NSDictionary? {
    guard let text = try? String(contentsOf: settings(folder), encoding: .utf8), let script = JSContext() else { return nil }
    return script.objectForKeyedSubscript("JSON")?.invokeMethod("parse", withArguments: [text])?.toDictionary() as NSDictionary?
}

/// The folders outside the repo that Claude may open there without asking.
private func opened(_ folder: String) -> [String] { (read(folder)?["permissions"] as? NSDictionary)?["additionalDirectories"] as? [String] ?? [] }

func notesMoveChecks() throws {
    try notesSettingChecks()
    try notesAccessChecks()
    try notesMoverChecks()
    try notesWorktreeLineChecks()
    try notesPastChecks()
    try notesMeanwhileChecks()
    try notesLateChecks()
    try notesFollowChecks()
    try notesWhoseChecks()
    notesJoinChecks()
    try notesRenamedRootChecks()
    try notesTidyChecks()
}

private func notesSettingChecks() throws {
    let made = try MadeUpNotes(), manager = FileManager.default, now = Date(timeIntervalSince1970: 1_800_000_000)
    let repo = try made.project("work/shop"), file = settings(repo)
    let notes = NotesPlaces.folder("shop", in: made.data)
    try seeAll(made, repo)
    func add(_ folder: String = repo) throws -> (madeFile: Bool, excluded: Bool) { try NotesSetting.add(notes, to: folder, copies: made.copies, now: now) }
    func remove(_ added: (madeFile: Bool, excluded: Bool), _ folder: String = repo) throws {
        try NotesSetting.remove(from: folder, isOurs: { NotesSetting.isSame($0, notes) }, madeFile: added.madeFile, excluded: added.excluded, copies: made.copies, now: now)
    }
    func copies() -> Int { (try? manager.contentsOfDirectory(atPath: made.copies.path))?.count ?? 0 }
    func status() throws -> String { try made.git(repo, "status", "--porcelain", "-uall") }
    let exclude = URL(fileURLWithPath: repo + "/.git/info/exclude"), excludeBefore = made.text(exclude)

    let fresh = try add()
    check(fresh.madeFile && fresh.excluded, "setting: a file is made and hidden from git")
    expectEqual(NotesSetting.notesFolder(in: repo), notes.path, "setting: it names the folder")
    expectEqual(read(repo), ["autoMemoryDirectory": notes.path, "permissions": ["additionalDirectories": [notes.path]]], "setting: and lets Claude open that one, and nothing else")
    expectEqual(try status(), "", "setting: nothing for git to commit")
    try remove(fresh)
    check(!manager.fileExists(atPath: file.path), "setting: a file Graphitree made is removed again")
    expectEqual(made.text(exclude), excludeBefore, "setting: and so is its exclude line")

    let before = "{\n  \"permissions\": { \"allow\": [\"Bash(ls:*)\"] },\n  \"env\": { \"B\": \"1\", \"A\": \"2\" }\n}\n"
    try made.write(before, to: file)
    let count = copies()
    let added = try add()
    check(!added.madeFile && added.excluded, "setting: a file that was there isn't made")
    check(made.text(file)?.contains("\"env\": { \"B\": \"1\", \"A\": \"2\" }") == true, "setting: the rest keeps its order and its spacing")
    check(made.text(file)?.hasPrefix("{\n  \"autoMemoryDirectory\": \"/") == true, "setting: the line comes first, with the file's indent")
    expectEqual(try status(), "", "setting: nothing for git to commit, the copy included")
    let again = try add()
    check(!again.madeFile && !again.excluded && copies() == count + 1, "setting: a line that's there already changes nothing")
    try remove(added)
    expectEqual(made.text(file), before, "setting: taken out, the file is as it was")
    expectEqual(copies(), count + 2, "setting: two changes at one time leave two copies")
    expectEqual(try manager.contentsOfDirectory(atPath: made.copies.path).filter { $0.hasPrefix("shop ") }.count, copies(), "setting: named after the repo")

    for shape in ["{}", "{}\n", "{\n}\n", "", "  \n", "{\"a\":1}", "{\r\n\t\"a\": 1\r\n}\r\n", "{ \"a\": { \"b\": [] } }", "{\n    \"a\": 1\n}", "\u{FEFF}{\n  \"a\": 1\n}\n"] {
        try made.write(shape, to: file)
        let was = manager.contents(atPath: file.path)
        let added = try add()
        check(!added.madeFile && NotesSetting.notesFolder(in: repo) == notes.path && opened(repo) == [notes.path], "setting: added to \(shape.debugDescription)")
        try remove(added)
        expectEqual(manager.contents(atPath: file.path), was, "setting: and back to \(shape.debugDescription)")
    }

    try made.write("{\n  \"a\": 1\n}\n", to: file)
    let edited = try add()
    try made.write("{\n  \"a\": 2,\n  \"autoMemoryDirectory\": \"\(notes.path)\"\n}\n", to: file)
    try remove(edited)
    expectEqual(made.text(file), "{\n  \"a\": 2\n}\n", "setting: changed by someone else, only the line goes")

    let other = "{\n  \"autoMemoryDirectory\": \"/somewhere/else\"\n}\n"
    for (text, why) in [("{ not json", "half a file"), ("{\n  // mine\n  \"a\": 1\n}\n", "comments"), ("[1]", "a list"), (other, "another folder")] {
        try made.write(text, to: file)
        check(NotesSetting.problem(in: repo, for: notes) != nil && (try? add()) == nil, "setting: refused for \(why)")
        expectEqual(made.text(file), text, "setting: nothing written for \(why)")
    }
    let spelled = "{\n  \"autoMemoryDirectory\": \"\(notes.path.uppercased())/\"\n}\n"
    try made.write(spelled, to: file)
    let same = try add()
    check(NotesSetting.problem(in: repo, for: notes) == nil && !same.madeFile && made.text(file) == spelled, "setting: this folder spelled another way is fine")

    try made.write("{}", to: file)
    try made.git(repo, "add", "-f", ".claude/settings.local.json")
    check(NotesSetting.problem(in: repo, for: notes) != nil && (try? add()) == nil && made.text(file) == "{}", "setting: a file git tracks isn't written")
    check((try? NotesSetting.remove(from: repo, isOurs: { NotesSetting.isSame($0, notes) }, madeFile: true, excluded: false, copies: made.copies, now: now)) == nil && made.text(file) == "{}", "setting: nor removed")

    let linked = try made.project("work/linked"), outside = made.base.appendingPathComponent("dotfiles")
    try made.write("{}", to: outside.appendingPathComponent("settings.local.json"))
    try manager.createSymbolicLink(atPath: linked + "/.claude", withDestinationPath: outside.path)
    check(NotesSetting.problem(in: linked, for: notes) != nil && (try? add(linked)) == nil, "setting: a .claude that leads outside isn't written through")
    try manager.removeItem(atPath: linked + "/.claude")
    try manager.createDirectory(atPath: linked + "/.claude", withIntermediateDirectories: true)
    try manager.createSymbolicLink(atPath: settings(linked).path, withDestinationPath: outside.path + "/settings.local.json")
    check(NotesSetting.problem(in: linked, for: notes) != nil && (try? add(linked)) == nil, "setting: nor a file that does")
    expectEqual(made.text(outside.appendingPathComponent("settings.local.json")), "{}", "setting: what it leads to is as it was")

    // Kept with the owner's other settings files in a repo of their own, as for the home folder.
    let person = made.base.appendingPathComponent("person").path, theirs = person + "/dotfiles"
    try made.write("{}", to: URL(fileURLWithPath: theirs + "/claude/settings.local.json"))
    try made.git(theirs, "init", "-q")
    try seeAll(made, theirs)
    try manager.createSymbolicLink(atPath: person + "/.claude", withDestinationPath: theirs + "/claude")
    let unseen = try add(person)
    try check(unseen.excluded && !made.git(theirs, "status", "--porcelain", "-uall").contains("settings.local"), "setting: behind a link to another repo, that one's git is told")
    try remove(unseen, person)
    try check(made.git(theirs, "status", "--porcelain", "-uall").contains("settings.local"), "setting: and told again when it goes")
    try made.git(theirs, "add", "-A")
    check((try? add(person)) == nil && made.text(URL(fileURLWithPath: theirs + "/claude/settings.local.json")) == "{}", "setting: and a file that one tracks isn't written")

    // Claude has put settings of its own in the file Graphitree made.
    let used = try made.project("work/used")
    try seeAll(made, used)
    let own = try add(used)
    try made.write("{\n  \"autoMemoryDirectory\": \"\(notes.path)\",\n  \"a\": 1\n}\n", to: settings(used))
    try remove(own, used)
    try check(made.text(settings(used)) == "{\n  \"a\": 1\n}\n" && made.git(used, "status", "--porcelain", "-uall") == "", "setting: a file that stays is still kept out of git")

    let ignored = try made.project("work/ignored")
    try made.write(".claude/\n", to: URL(fileURLWithPath: ignored + "/.gitignore"))
    let hidden = try add(ignored)
    check(!hidden.excluded, "setting: a file git ignores already needs no line")
    let plain = try made.project("notes-only", isRepo: false)
    let folder = try add(plain)
    check(!folder.excluded, "setting: a plain folder needs none either")
    check((try? NotesSetting.remove(from: made.root + "/gone", isOurs: { _ in true }, madeFile: true, excluded: true, copies: made.copies, now: now)) != nil, "setting: a folder that has gone has nothing to take out")
}

/// Claude reads and saves its notes without asking, but asks before it lists their folder, unless the
/// folder is one it may open. That goes in and out with the line, whatever else the file says.
private func notesAccessChecks() throws {
    let made = try MadeUpNotes(), now = Date(timeIntervalSince1970: 1_800_000_000)
    let plain = try made.project("notes-only", isRepo: false), file = settings(plain)
    let notes = NotesPlaces.folder("shop", in: made.data), other = made.home + "/drawings"
    func add() throws -> (madeFile: Bool, excluded: Bool) { try NotesSetting.add(notes, to: plain, copies: made.copies, now: now) }
    func remove(madeFile: Bool = false, andLine: Bool = true) throws {
        try NotesSetting.remove(from: plain, isOurs: { NotesSetting.isSame($0, notes) }, andLine: andLine, madeFile: madeFile, excluded: false, copies: made.copies, now: now)
    }

    // As Claude writes the file, by hand, with a list of folders already, and with names that mislead.
    let trap = "\"x\": { \"permissions\": { \"additionalDirectories\": [\"/a\"] } }", said = "\"y\": \"\\\"permissions\\\": {\""
    for shape in [
        "{\n  \"permissions\": {\n    \"allow\": [\n      \"Bash(ls:*)\"\n    ]\n  }\n}\n", "{\"permissions\":{\"allow\":[]}}",
        "{\n  \"permissions\": {\n    \"additionalDirectories\": [\n      \"\(other)\"\n    ],\n    \"deny\": []\n  }\n}",
        "{ \"permissions\": { \"additionalDirectories\": [\"\(other)\", \"/b\"] } }", "{\r\n\t\"permissions\": {\r\n\t\t\"ask\": []\r\n\t}\r\n}\r\n",
        "{ \(trap), \"permissions\": { \"deny\": [] } }", "{\n  \(trap),\n  \(said)\n}\n", "{ \(said), \"permissions\": { \"additionalDirectories\": [\"/a\"], \"allow\": [\"/a\"] } }",
    ] {
        try made.write(shape, to: file)
        let before = read(plain), had = opened(plain)
        _ = try add()
        check(NotesSetting.notesFolder(in: plain) == notes.path && opened(plain).sorted() == (had + [notes.path]).sorted(), "access: added to \(shape.debugDescription)")
        try remove()
        check(made.text(file) == shape && read(plain) == before, "access: and back to \(shape.debugDescription)")
    }

    // Where the file's own permissions are something else, the notes still move.
    for shape in ["{ \"permissions\": \"none\" }", "{ \"permissions\": { \"additionalDirectories\": \"/a\" } }", "{ \"permissions\": { \"additionalDirectories\": [1] } }"] {
        try made.write(shape, to: file)
        _ = try add()
        check(NotesSetting.notesFolder(in: plain) == notes.path && opened(plain) == [], "access: left out of \(shape)")
        try remove()
        expectEqual(made.text(file), shape, "access: and back to \(shape)")
    }

    // Claude can have asked, and saved the answer itself, before the notes came here.
    try made.write("{ \"permissions\": { \"additionalDirectories\": [\"\(notes.path)/\"], \"allow\": [] } }", to: file)
    _ = try add()
    expectEqual(opened(plain), [notes.path + "/"], "access: not added twice")
    try remove()
    expectEqual(read(plain), ["permissions": ["allow": []]], "access: it goes with the line, because the folder goes too")

    // The file as Claude writes it anew, with an answer of the owner's in it.
    let line = "\"autoMemoryDirectory\": \"\(notes.path)\"", open = "\"additionalDirectories\": [\n      \"\(notes.path)\"\n    ]"
    try made.write("{\n  \(line),\n  \"permissions\": {\n    \(open),\n    \"allow\": [\n      \"Bash(ls:*)\"\n    ]\n  }\n}\n", to: file)
    try remove(madeFile: true)
    expectEqual(made.text(file), "{\n  \"permissions\": {\n    \"allow\": [\n      \"Bash(ls:*)\"\n    ]\n  }\n}\n", "access: written anew, the owner's answer stays")
    try made.write("{\n  \"permissions\": {\n    \(open)\n  },\n  \(line)\n}\n", to: file)
    try remove(madeFile: true)
    check(made.text(file) == nil, "access: written anew without one, the file goes as well")

    // From before there was a second setting, and with the line taken out by hand.
    try made.write("  \n{ \(line) }\n", to: file)
    try remove()
    expectEqual(made.text(file), "  \n", "access: a file that was blank is blank again, also without it")
    try made.write("{\n  \(line),\n  \"a\": 1\n}\n", to: file)
    try remove()
    expectEqual(made.text(file), "{\n  \"a\": 1\n}\n", "access: a file that never had it loses only the line")
    try made.write("{\n  \"permissions\": {\n    \(open)\n  },\n  \"a\": 1\n}\n", to: file)
    try remove()
    expectEqual(made.text(file), "{\n  \"a\": 1\n}\n", "access: without the line it still goes when the notes do")
    try made.write("{ \"permissions\": { \"additionalDirectories\": [\"\(other)\"] }, \"a\": 1 }", to: file)
    try remove()
    expectEqual(opened(plain), [other], "access: another folder is the owner's own")

    // The line is the owner's own by now. What's for these notes goes, and nothing of theirs.
    let theirs = "{\n  \"autoMemoryDirectory\": \"\(other)\",\n  \"permissions\": {\"additionalDirectories\": [\"\(other)\"]}\n}\n"
    try made.write(theirs.replacingOccurrences(of: "[\"", with: "[\"\(notes.path)\", \""), to: file)
    try remove(madeFile: true, andLine: false)
    expectEqual(made.text(file), theirs, "access: a line of the owner's stays, with its folder")

    // Written by another program, with a comma too many, and with a setting that's there twice.
    let accented = NotesPlaces.folder("caf\u{E9}", in: made.data), odd = quotedAsPython(accented.path)
    for (text, left) in [
        ("{\"permissions\": {\"additionalDirectories\": [\(odd), \"/a\"]}, \"autoMemoryDirectory\": \(odd)}", "{\"permissions\": {\"additionalDirectories\": [\"/a\"]}}"),
        ("{\"permissions\": {\"additionalDirectories\": [\(odd)]}, \"autoMemoryDirectory\": \(odd), \"a\": 1}", "{\"a\": 1}"),
        ("{\"permissions\": {\"additionalDirectories\": [\(odd),],}, \"autoMemoryDirectory\": \(odd), \"a\": 1}", "{\"a\": 1}"),
        ("{\"permissions\": {\"additionalDirectories\": [\(odd)]}, \"permissions\": {\"allow\": []}, \"autoMemoryDirectory\": \(odd)}", nil),
    ] as [(String, String?)] {
        try made.write(text, to: file)
        try NotesSetting.remove(from: plain, isOurs: { NotesSetting.isSame($0, accented) }, madeFile: false, excluded: false, copies: made.copies, now: now)
        let claude = (asClaude(plain)?["permissions"] as? NSDictionary)?["additionalDirectories"] as? [String] ?? []
        check(claude.filter { $0 != "/a" } == [], "access: nor does Claude see it in \(made.text(file) ?? "nothing")")
        check(NotesSetting.notesFolder(in: plain) == nil && opened(plain).filter { $0 != "/a" } == [] && (left == nil || made.text(file) == left), "access: taken out of \(text), leaving \(made.text(file) ?? "nothing")")
    }

    // Where Graphitree and Claude read different ones of two, taking out can't be sure. Then it says so.
    let ours = "\"additionalDirectories\": [\"\(notes.path)\"]"
    for text in ["{\"permissions\": {\"allow\": []}, \(line), \"permissions\": {\(ours)}}", "{\(line), \"permissions\": {\"additionalDirectories\": [\"/a\"], \(ours)}}"] {
        try made.write(text, to: file)
        check((try? remove()) == nil && made.text(file) == text, "access: there twice, it's said and nothing is written: \(text)")
    }
    try made.write("{\(line), \"permissions\": {\"additionalDirectories\": [\"\(notes.path)\", null]}}", to: file)
    try remove()
    expectEqual(made.text(file), "{\"permissions\": {\"additionalDirectories\": [null]}}", "access: beside something that's no folder, only ours goes")

    // Any settings, written in any way: both in, everything else as it was, and the same text again after.
    var dice = Dice(state: 31), wrong: [String] = []
    for _ in 0..<300 {
        let text = anySettings(&dice, folders: [other, "/a", "/a,", ", ", "/b]}", notes.path + "-old"])
        try made.write(text, to: file)
        let before = read(plain), had = opened(plain)
        _ = try add()
        let after = NSMutableDictionary(dictionary: read(plain) ?? [:]), allowed = NSMutableDictionary(dictionary: after["permissions"] as? NSDictionary ?? [:])
        let isIn = NotesSetting.notesFolder(in: plain) == notes.path && opened(plain) == [notes.path] + had
        after["autoMemoryDirectory"] = nil
        allowed["additionalDirectories"] = (before?["permissions"] as? NSDictionary)?["additionalDirectories"]
        after["permissions"] = before?["permissions"] == nil ? nil : allowed
        let claude = asClaude(plain)
        try remove()
        if !isIn || claude == nil || after != before || made.text(file) != text { wrong.append(text) }
        // With ours last in the list, as someone may have put it.
        if had.isEmpty { continue }
        let swapped = NSMutableDictionary(dictionary: before ?? [:]), own = NSMutableDictionary(dictionary: before?["permissions"] as? NSDictionary ?? [:])
        own["additionalDirectories"] = had + [notes.path]
        swapped["permissions"] = own
        try JSONSerialization.data(withJSONObject: swapped, options: dice.chance(50) ? [.prettyPrinted] : []).write(to: file)
        try remove()
        if asClaude(plain) != before { wrong.append("ours last: \(text), left \(made.text(file) ?? "nothing")") }
    }
    check(wrong.isEmpty, "access, at random: \(wrong.count) wrong, such as \(wrong.first ?? "")")
}

/// Text in JSON as Python writes it, with every letter beyond ASCII as a number, and slashes as some others do.
private func quotedAsPython(_ text: String) -> String {
    "\"" + text.utf16.map { $0 == 47 ? "\\/" : $0 < 128 ? String(UnicodeScalar(UInt8($0))) : String(format: "\\u%04x", $0) }.joined() + "\""
}

/// Settings with some of what Claude Code keeps there, in one of the ways a file can be laid out. A list
/// of folders or a `permissions` that's empty isn't among them: those go with the line.
private func anySettings(_ dice: inout Dice, folders: [String]) -> String {
    let isTall = Bool.random(using: &dice), end = Bool.random(using: &dice) ? "\n" : "\r\n", colon = [":", ": ", " : "].randomElement(using: &dice)!
    let step = ["  ", "    ", "\t"].randomElement(using: &dice)!, pad = Bool.random(using: &dice) ? " " : ""
    func list(_ open: String, _ items: [String], _ close: String, _ depth: Int) -> String {
        if items.isEmpty { return open + close }
        if !isTall { return open + pad + items.joined(separator: "," + pad) + pad + close }
        let inner = end + String(repeating: step, count: depth + 1)
        return open + inner + items.joined(separator: "," + inner) + end + String(repeating: step, count: depth) + close
    }
    func some(_ from: [String]) -> [String] { from.filter { _ in Bool.random(using: &dice) }.shuffled(using: &dice) }
    func strings(_ from: [String], _ depth: Int) -> String { list("[", some(from).map { "\"\($0)\"" }, "]", depth) }
    func permissions(_ depth: Int) -> String {
        var parts = some(["allow", "deny", "ask"]).map { "\"\($0)\"\(colon)" + strings(["Bash(ls:*)", "Read(//a/**)", "say \\\"permissions\\\": {"], depth + 1) }
        let own = some(folders)
        if !own.isEmpty || parts.isEmpty { parts.append("\"additionalDirectories\"\(colon)" + list("[", (own.isEmpty ? [folders[0]] : own).map { "\"\($0)\"" }, "]", depth + 1)) }
        return list("{", parts.shuffled(using: &dice), "}", depth)
    }
    var parts = some(["\"model\"\(colon)\"opus\"", "\"env\"\(colon){}", "\"n\"\(colon)1.5", "\"z\"\(colon)null"])
    if Bool.random(using: &dice) { parts.append("\"permissions\"\(colon)" + permissions(1)) }
    if Bool.random(using: &dice) { parts.append("\"hooks\"\(colon)" + list("{", ["\"permissions\"\(colon)" + permissions(2)], "}", 1)) }
    return list("{", parts.shuffled(using: &dice), "}", 0) + (Bool.random(using: &dice) ? end : "")
}

private func notesMoverChecks() throws {
    let move = try MadeUpMove(), made = move.made, manager = FileManager.default
    let shop = try made.project("work/shop")
    try seeAll(made, shop)
    try made.keep(["deploy.md": "On Fridays.", "tax.md": "Round down."], for: shop)
    try made.write("kept in a subfolder", to: made.claude(shop).appendingPathComponent("old/first.md"))
    try made.write("a session", to: made.claude(shop).deletingLastPathComponent().appendingPathComponent("session.jsonl"))
    let start = made.contents(made.claude(shop))
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    try manager.setAttributes([.modificationDate: date], ofItemAtPath: made.claude(shop).appendingPathComponent("tax.md").path)

    expectEqual(move.mover.fixLines(), [], "lines: with nothing kept there's nothing to correct")
    check(!manager.fileExists(atPath: NotesPlaces.folder(in: made.data).path), "lines: and nothing is written")

    // There and back.
    expectEqual(try move.mover.move(move.from(shop), to: "work/shop"), 3, "move: it says how many notes moved")
    expectEqual(made.contents(move.kept("shop")), start, "move: every file is byte for byte the same")
    expectEqual(made.contents(made.claude(shop)), start, "move: and the originals are still with Claude")
    expectEqual(Note.read(move.kept("shop/tax.md")).changed, date, "move: dates are kept")
    expectEqual(NotesSetting.notesFolder(in: shop), move.kept("shop").path, "move: the repo's line leads to them")
    expectEqual(move.places["shop"]?.madeSettings, ["project"], "move: the record says the settings file was made")
    expectEqual(move.places["shop"]?.excluded, ["project"], "move: and hidden from git")
    check(move.places["shop"]?.movedAt.timeIntervalSince1970.rounded() == move.time.timeIntervalSince1970.rounded()
          && move.places["shop"]?.seenAt == move.places["shop"]?.movedAt, "move: and when")
    expectEqual(move.mover.brokenLines(), [], "move: nothing to correct")

    try move.mover.removeOldCopies("shop")
    check(!manager.fileExists(atPath: made.claude(shop).path), "old copies: Claude's memory folder goes to the Trash")
    check(manager.fileExists(atPath: made.claude(shop).deletingLastPathComponent().appendingPathComponent("session.jsonl").path), "old copies: the session logs stay")
    expectEqual(move.places["shop"]?.cameFrom.count, 1, "old copies: where they came from is still known")

    try move.mover.putBack("shop")
    expectEqual(made.contents(made.claude(shop)), start, "put back: Claude's folder is as it was")
    check(!manager.fileExists(atPath: settings(shop).path), "put back: and so are the repo's settings")
    check(move.places.isEmpty && !manager.fileExists(atPath: move.kept("shop").path), "put back: Graphitree's copy and its record are gone")
    check(manager.enumerator(atPath: move.trashed.path)?.contains { ($0 as? String)?.hasSuffix("shop/tax.md") == true } == true, "put back: to the Trash")

    // What goes wrong leaves nothing behind.
    func nothingLeft(_ why: String) {
        let left = (try? manager.contentsOfDirectory(atPath: NotesPlaces.folder(in: made.data).path))?.filter { $0 != NotesPlaces.fileName }
        check(move.places.isEmpty && left == [] && NotesSetting.notesFolder(in: shop) == nil && NotesSetting.notesFolder(in: made.root) == nil, "move: no line, record or folder after \(why)")
    }
    let tax = made.claude(shop).appendingPathComponent("tax.md")
    try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: tax.path)
    check((try? move.mover.move(move.from(shop), to: "work/shop")) == nil, "move: a file that can't be copied stops it")
    nothingLeft("a failed copy")
    try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: tax.path)

    try made.keep(["home.md": "From home."], for: made.home)
    try made.keep(["code.md": "From the projects folder."], for: made.root)
    try manager.createDirectory(atPath: made.home + "/.claude", withIntermediateDirectories: true)
    try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: made.home + "/.claude")
    check((try? move.mover.move(move.from(made.home, made.root), to: "")) == nil, "move: a line that can't be written stops it")
    nothingLeft("a line that failed, the one before it taken out again")
    try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: made.home + "/.claude")

    try made.write("{ half", to: settings(shop))
    check((try? move.mover.move(move.from(shop), to: "work/shop")) == nil && !manager.fileExists(atPath: move.kept("shop").path), "move: settings are looked at before anything is copied")
    try manager.removeItem(at: settings(shop))
    // With nothing known of an earlier place of that name.
    var record = NotesPlaces.load(from: made.data)
    record.past = nil
    try record.save(to: made.data)
    try made.write("mine", to: move.kept("shop/own.md"))
    check((try? move.mover.move(move.from(shop), to: "work/shop")) == nil && made.text(move.kept("shop/own.md")) == "mine", "move: a folder the record doesn't know stops it")
    try manager.removeItem(at: move.kept("shop"))
    try made.write("half a copy", to: move.kept("shop.partial/own.md"))
    check((try? move.mover.move(move.from(shop), to: "work/shop")) != nil && !manager.fileExists(atPath: move.kept("shop/own.md").path), "move: what a crash left goes to the Trash first")

    // The general notes.
    expectEqual(try move.mover.move(move.from(made.home, made.root), to: ""), 2, "general: both folders' notes move")
    expectEqual([NotesSetting.notesFolder(in: made.home), NotesSetting.notesFolder(in: made.root)], [move.kept("general").path, move.kept("general").path], "general: both get the line")
    expectEqual(opened(made.home) + opened(made.root), [move.kept("general").path, move.kept("general").path], "general: and may open that folder")
    expectEqual(NotesIndex.read(in: move.kept("general")).notes.sorted(), ["code.md", "home.md"], "general: one index for both")
    try move.mover.putBack("general")
    expectEqual(made.contents(made.claude(made.home)).keys.sorted(), ["MEMORY.md", "code.md", "home.md"], "general: put back, the home folder has them all")
    expectEqual(made.contents(made.claude(made.root)), made.contents(made.claude(made.home)), "general: and so has the projects folder")
    check(NotesSetting.notesFolder(in: made.home) == nil && NotesSetting.notesFolder(in: made.root) == nil && opened(made.home) + opened(made.root) == [], "general: the lines are out")

    // Two folders with a note of one name, and more joining later.
    let old = made.root + "/old/shop", third = made.root + "/older/shop", twins = try MadeUpMove()
    let other = try twins.made.project("work/shop")
    let a = twins.made.root + "/a", b = twins.made.root + "/b"
    try twins.made.keep(["deploy.md": "On Fridays.", "same.md": "Same."], for: a)
    try twins.made.keep(["Deploy.md": "On Mondays.", "same.md": "Same."], for: b)
    expectEqual(try twins.mover.move(twins.from(a, b), to: "work/shop"), 3, "join: a note with the same bytes isn't counted twice")
    expectEqual(ClaudeNotes.files(in: twins.kept("shop")), ["Deploy-2.md", "MEMORY.md", "deploy.md", "same.md"], "join: two of one name are both kept")
    expectEqual(NotesIndex.read(in: twins.kept("shop")).notes.sorted(), ["Deploy-2.md", "deploy.md", "same.md"], "join: with a line for each")
    try twins.made.keep(["deploy.md": "On Sundays."], for: old)
    let seen = twins.places["shop"]?.seenAt
    twins.time += 60
    expectEqual(try twins.mover.move(twins.from(old), to: "work/shop"), 1, "join: notes join a project that has a place")
    expectEqual(twins.places["shop"]?.seenAt, seen, "join: what was new there still is")
    check(twins.made.text(twins.kept("shop/deploy-3.md"))?.contains("On Sundays.") == true, "join: under the next free name")
    expectEqual(twins.places["shop"]?.cameFrom.keys.sorted(), [a, b, old].map(ClaudeNotes.folderName).sorted(), "join: every folder they came from is kept")
    expectEqual(twins.places["shop"]?.madeSettings, ["project"], "join: what was made is still known")
    try twins.made.keep(["new.md": "New."], for: third)
    try manager.createDirectory(atPath: other + "/.claude", withIntermediateDirectories: true)
    let new = twins.made.claude(third).appendingPathComponent("new.md")
    try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: new.path)
    let had = twins.made.contents(twins.kept("shop"))
    check((try? twins.mover.move(twins.from(third), to: "work/shop")) == nil && twins.made.contents(twins.kept("shop")) == had
          && twins.places["shop"]?.cameFrom.count == 3, "join: a failure leaves the place as it was")
    try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: new.path)

    // Graphitree's folder moves, and the lines are corrected.
    var moved = twins.mover
    moved.data = twins.made.base.appendingPathComponent("moved/graphitree-data")
    try manager.createDirectory(at: moved.data.deletingLastPathComponent(), withIntermediateDirectories: true)
    try manager.moveItem(at: twins.made.data, to: moved.data)
    expectEqual(moved.brokenLines(), ["shop"], "lines: one that names the old folder is broken")
    expectEqual(moved.fixLines(), [], "lines: and can be corrected")
    expectEqual(NotesSetting.notesFolder(in: other), NotesPlaces.folder("shop", in: moved.data).path, "lines: to where the notes are now")
    expectEqual(opened(other), [NotesPlaces.folder("shop", in: moved.data).path], "lines: and Claude may open that folder, not the old one")
    expectEqual(moved.brokenLines(), [], "lines: none left")
    try twins.made.write("{\n  \"autoMemoryDirectory\": \"\(twins.made.home)\"\n}\n", to: settings(other))
    expectEqual(moved.fixLines().count, 1, "lines: one that names another folder that's there is left, and said")
    expectEqual(NotesSetting.notesFolder(in: other), twins.made.home, "lines: as it was")
}

/// A worktree can have a settings file of its own, as `.worktreeinclude` copies it. Another project can
/// get the place's name later, so no line to it stays behind.
private func notesWorktreeLineChecks() throws {
    let manager = FileManager.default
    func start() throws -> (move: MadeUpMove, shop: String, tree: String) {
        let move = try MadeUpMove(), made = move.made, shop = try made.project("work/shop"), tree = shop + "/.claude/worktrees/fix"
        try made.git(shop, "commit", "-q", "--allow-empty", "-m", "first")
        try made.keep(["mine.md": "Work's."], for: shop)
        _ = try move.mover.moveForServing("work/shop")
        try made.git(shop, "worktree", "add", "-q", tree)
        try manager.createDirectory(atPath: tree + "/.claude", withIntermediateDirectories: true)
        try manager.copyItem(atPath: settings(shop).path, toPath: settings(tree).path)
        return (move, shop, tree)
    }
    let (back, shop, tree) = try start()
    try back.mover.putBack("shop")
    check(NotesSetting.notesFolder(in: tree) == nil && opened(tree).isEmpty, "worktree: Put Back takes both settings out of one's own file too")
    check(!manager.fileExists(atPath: settings(shop).path) && !back.made.text(URL(fileURLWithPath: shop + "/.git/info/exclude"))!.contains("settings.local.json"), "worktree: and out of the repo, as before")
    try back.made.keep(["rates.md": "The client's."], for: back.made.project("jobs/shop"))
    _ = try back.mover.moveForServing("jobs/shop")
    check(back.places.mapValues(\.project) == ["shop-jobs": "jobs/shop"] && NotesSetting.notesFolder(in: tree) == nil, "worktree: so it doesn't lead to another project's notes")

    // One that Graphitree made has nothing left in it, and git would show it.
    let (plain, clean, bare) = try start()
    try seeAll(plain.made, clean)
    try plain.mover.putBack("shop")
    check(!manager.fileExists(atPath: settings(bare).path), "worktree: a copy of a file Graphitree made goes as well")

    // One that can't be changed doesn't keep the notes here.
    for way in ["a link to the repo's", "a link to the repo's folder", "comments in it"] {
        let (move, repo, tree) = try start()
        if way == "comments in it" {
            try move.made.write("// mine\n{ \"model\": \"opus\" }\n", to: settings(tree))
        } else {
            let isFile = way == "a link to the repo's", link = isFile ? settings(tree).path : tree + "/.claude"
            try manager.removeItem(atPath: link)
            try manager.createSymbolicLink(atPath: link, withDestinationPath: isFile ? settings(repo).path : repo + "/.claude")
            try move.made.write("{ \"model\": \"opus\", " + String(try String(contentsOf: settings(repo), encoding: .utf8).dropFirst()), to: settings(repo))
        }
        let problems = move.mover.putBackEverything()
        check(problems.isEmpty && move.places.isEmpty && NotesSetting.notesFolder(in: repo) == nil, "worktree: with \(way), the notes still go back: \(problems)")
    }

    // One that leads somewhere else is the owner's.
    let (own, _, theirs) = try start()
    try own.made.write("{\"autoMemoryDirectory\": \"/elsewhere\"}", to: settings(theirs))
    try own.mover.putBack("shop")
    expectEqual(NotesSetting.notesFolder(in: theirs), "/elsewhere", "worktree: a line of the owner's stays")

    // The repo is copied twice and goes away, so the owner says which copy has its notes.
    let (given, first, _) = try start(), root = given.made.root
    try manager.removeItem(atPath: first + "/.claude/worktrees"); try given.made.git(first, "worktree", "prune")
    for copy in ["work/one", "work/two"] { try manager.copyItem(atPath: first, toPath: root + "/" + copy) }
    try manager.removeItem(atPath: first)
    let left = root + "/work/two/.claude/worktrees/fix"
    try given.made.git(root + "/work/two", "worktree", "add", "-q", "-b", "later", left)
    try manager.createDirectory(atPath: left + "/.claude", withIntermediateDirectories: true)
    try manager.copyItem(atPath: settings(root + "/work/two").path, toPath: settings(left).path)
    try given.mover.give("shop", to: "work/one")
    check(NotesSetting.notesFolder(in: root + "/work/one") != nil && NotesSetting.notesFolder(in: root + "/work/two") == nil && NotesSetting.notesFolder(in: left) == nil, "worktree: nor does one of a copy, once the notes are another's")
}

/// What the record still knows of a place after Put Back.
private func notesPastChecks() throws {
    let cash = "---\nname: cash\ndescription: Cash\n---\n\nCash only.\n"
    // A session that was open goes on saving in the folder that's gone.
    let move = try MadeUpMove(), made = move.made, work = try made.project("work/shop")
    try made.project("home/shop")
    try made.keep(["deploy.md": "On Fridays."], for: work)
    _ = try move.mover.moveForServing("work/shop")
    let open = URL(fileURLWithPath: NotesSetting.notesFolder(in: work)!)
    try move.mover.putBack("shop")
    _ = try move.mover.moveForServing("home/shop")
    check(move.places["shop"] == nil && move.places.values.map(\.project) == ["home/shop"], "past: another project doesn't get the name: \(move.places.mapValues(\.project))")
    try move.later(cash, open.appendingPathComponent("cash.md"))
    try move.later("- [Cash](cash.md) — how they pay\n", open.appendingPathComponent("MEMORY.md"))
    expectEqual(move.mover.bringLateNotes().problems, [], "past: what it saves after Put Back is no problem")
    let claudes = made.claude(FolderMoves.realPath(work))
    expectEqual(made.contents(claudes).keys.sorted(), ["MEMORY.md", "cash.md", "deploy.md"], "past: it goes to Claude, where the others are")
    expectEqual(made.text(claudes.appendingPathComponent("MEMORY.md")), "- [deploy](deploy.md) — On Fridays.\n- [Cash](cash.md) — how they pay\n", "past: with its line in the index")
    check(!FileManager.default.fileExists(atPath: open.path) && NotesLook.read(move.mover).strays.isEmpty, "past: and nothing stays behind")
    // Saved right before it's served again, and the page's Move has its list from before that.
    let listed = move.from(FolderMoves.realPath(work))
    try move.later(cash.replacingOccurrences(of: "Cash", with: "Card"), open.appendingPathComponent("card.md"))
    _ = try move.mover.move(listed, to: "work/shop")
    _ = move.mover.bringLateNotes()
    expectEqual(move.places["shop"]?.project, "work/shop", "past: the project itself gets its name again")
    expectEqual(made.contents(move.kept("shop")).keys.sorted(), ["MEMORY.md", "card.md", "cash.md", "deploy.md"], "past: with all that was saved since")

    // Renamed while it was here, it still gets that one again, and the session goes on in its notes.
    try FileManager.default.moveItem(atPath: work, toPath: made.root + "/work/till")
    _ = move.mover.bringLateNotes()
    try move.mover.putBack("shop")
    _ = try move.mover.moveForServing("work/till")
    expectEqual(move.places["shop"]?.project, "work/till", "past: also once it was renamed")
    // Renamed while it wasn't, it gets another one. The page asks about what's with Claude, late or not.
    try move.mover.putBack("shop")
    try FileManager.default.moveItem(atPath: made.root + "/work/till", toPath: made.root + "/work/kiosk")
    let tills = FolderMoves.realPath(made.root) + "/work/till"
    _ = try move.mover.move(move.from(tills), to: "work/kiosk")
    try move.later("Closed on Sundays.\n", open.appendingPathComponent("MEMORY.md"))
    try move.later(cash.replacingOccurrences(of: "Cash", with: "Coins"), open.appendingPathComponent("coins.md"))
    _ = move.mover.bringLateNotes()
    _ = try move.mover.move(move.from(tills), to: "work/kiosk")
    check(made.text(move.kept("kiosk/coins.md")) != nil && made.text(move.kept("kiosk/MEMORY.md"))?.contains("Closed on Sundays.") == true, "past: what's saved at the old one can still join it: \(made.text(move.kept("kiosk/MEMORY.md")) ?? "")")

    // Back again, it's the place it was: when it was cleaned up, and which of Claude's folders can have another's.
    let again = try MadeUpMove(), docs = try again.made.project("work/shop-docs")
    try again.made.keep(Dictionary(uniqueKeysWithValues: (1...25).map { ("n\($0).md", "Note \($0).") }), for: docs)
    _ = try again.mover.moveForServing("work/shop-docs")
    again.time += 60
    try again.mover.markCleaned("shop-docs")
    let cleaned = again.places["shop-docs"]?.cleanedAt
    try again.mover.putBack("shop-docs")
    _ = try again.mover.moveForServing("work/shop-docs")
    check(cleaned != nil && again.places["shop-docs"]?.cleanedAt == cleaned, "past: when it was last cleaned up is still known")
    expectEqual(again.places["shop-docs"]?.left, nil, "past: and that its folder was never another's")
    let other = try again.made.project("work-shop/docs")
    try again.later(cash, again.made.claude(FolderMoves.realPath(other)).appendingPathComponent("secret.md"))
    _ = again.mover.bringLateNotes()
    try FileManager.default.removeItem(atPath: again.made.root + "/work-shop")
    FolderScan.forgetDetectedGroups(root: again.made.root)
    try again.mover.putBack("shop-docs")
    _ = try? again.mover.moveForServing("work/shop-docs")
    check(!again.places.keys.contains { again.made.text(again.kept($0 + "/secret.md")) != nil }, "past: a note of another project in a folder they shared is still asked about: \(again.places.keys.sorted())")
    _ = try again.mover.move(again.from(FolderMoves.realPath(docs)), to: "work/shop-docs")
    check(again.made.text(again.kept("shop-docs/secret.md")) != nil, "past: and the owner can say it's its")

    // An uninstall takes along what's saved after a Put Back.
    let leaving = try MadeUpMove(), menu = try leaving.made.project("work/menu")
    try leaving.made.keep(["menu.md": "Lunch."], for: menu)
    _ = try leaving.mover.moveForServing("work/menu")
    try leaving.mover.putBack("menu")
    try leaving.later(cash, leaving.kept("menu/cash.md"))
    expectEqual(leaving.mover.putBackEverything(), [], "past: nothing in an uninstall's way")
    check(leaving.made.contents(leaving.made.claude(FolderMoves.realPath(menu))).keys.contains("cash.md"), "past: and it goes to Claude too")

    // The general notes went to two folders.
    let all = try MadeUpMove()
    try all.made.keep(["me.md": "Short answers."], for: all.made.root)
    _ = try all.mover.move(all.from(all.made.root), to: "")
    try all.mover.putBack("general")
    try all.later(cash, all.kept("general/cash.md"))
    expectEqual(all.mover.bringLateNotes().problems, [], "past: general notes too")
    for folder in [all.made.root, all.made.home] {
        check([folder, FolderMoves.realPath(folder)].contains { all.made.contents(all.made.claude($0)).keys.sorted() == ["MEMORY.md", "cash.md", "me.md"] }, "past: in both folders they went back to")
    }

    // A repo whose notes came here was renamed, and another one is where it was.
    for isBack in [false, true] {
        let (move, what) = (try MadeUpMove(), isBack ? "after Put Back" : "before Put Back"), made = move.made, shop = try made.project("work/shop")
        try made.keep(["deploy.md": "The first shop's."], for: shop)
        _ = try move.mover.moveForServing("work/shop")
        move.time += 60
        try FileManager.default.moveItem(atPath: shop, toPath: made.root + "/work/store")
        _ = move.mover.bringLateNotes()
        try made.project("work/shop")
        if isBack { try move.mover.putBack("shop") }
        move.time += 60
        _ = try? move.mover.moveForServing("work/shop")
        check(!move.places.contains { $0.value.project == "work/shop" && made.text(move.kept($0.key + "/deploy.md")) != nil }, "past: a new repo doesn't get the first one's notes, \(what)")
    }

    // Given to a project that has notes, and the folder they were in is used no more.
    let given = try MadeUpMove()
    for name in ["work/shop", "work/menu", "jobs/shop"] { try given.made.project(name) }
    try given.made.keep(["deploy.md": "On Fridays."], for: given.made.root + "/work/shop")
    _ = try given.mover.moveForServing("work/shop"); _ = try given.mover.moveForServing("work/menu")
    try given.made.project("home/x")
    try FileManager.default.moveItem(atPath: given.made.root + "/work/shop", toPath: given.made.root + "/home/shop")
    _ = given.mover.bringLateNotes()
    try given.mover.give("shop", to: "work/menu")
    _ = try given.mover.moveForServing("jobs/shop")
    check(given.places["shop"] == nil && given.places.count == 2, "past: nor does one get the name of notes that joined another's: \(given.places.mapValues(\.project))")
}

/// What Claude saves in the moment that something is put back, given or taken out.
private func notesMeanwhileChecks() throws {
    let made = try MadeUpNotes(), now = Date(timeIntervalSince1970: 1_800_000_000), notes = NotesPlaces.folder("shop", in: made.data)
    for (name, before) in [("own", "{\n  \"permissions\": {\n    \"allow\": [\n      \"Bash(ls:*)\"\n    ]\n  }\n}\n"), ("made", nil)] as [(String, String?)] {
        let repo = try made.project("work/\(name)"), file = settings(repo)
        try seeAll(made, repo)
        if let before { try made.write(before, to: file) }
        let added = try NotesSetting.add(notes, to: repo, copies: made.copies, now: now)
        var isSaved = false
        try NotesSetting.remove(from: repo, isOurs: { path in
            if !isSaved, let all = read(repo).map(NSMutableDictionary.init(dictionary:)) {
                isSaved = true
                all["model"] = "opus"
                try? JSONSerialization.data(withJSONObject: all, options: .prettyPrinted).write(to: file)
            }
            return NotesSetting.isSame(path, notes)
        }, madeFile: added.madeFile, excluded: added.excluded, copies: made.copies, now: now)
        check(isSaved && read(repo)?["model"] as? String == "opus", "meanwhile: what Claude saves in the settings just then stays, \(name): \(made.text(file) ?? "no file")")
        check(NotesSetting.notesFolder(in: repo) == nil && opened(repo).isEmpty, "meanwhile: and both settings are out, \(name)")
    }

    /// Saves a note, and changes one, once the copy of `done` is there.
    func saving(_ move: MadeUpMove, in place: String, once done: URL) -> NotesMover {
        var mover = move.mover, isSaved = false
        mover.now = {
            if !isSaved, FileManager.default.fileExists(atPath: done.path) {
                isSaved = true
                try? move.made.write("Cash only.", to: move.kept(place + "/cash.md"))
                try? move.made.write("On Mondays.", to: move.kept(place + "/deploy.md"))
            }
            return move.time
        }
        return mover
    }
    let back = try MadeUpMove(), shop = try back.made.project("work/shop"), claudes = back.made.claude(FolderMoves.realPath(shop))
    try back.made.keep(["deploy.md": "On Fridays."], for: shop)
    _ = try back.mover.moveForServing("work/shop")
    try saving(back, in: "shop", once: claudes.appendingPathComponent("deploy.md")).putBack("shop")
    check(back.made.text(claudes.appendingPathComponent("cash.md")) == "Cash only." && back.made.text(claudes.appendingPathComponent("deploy.md")) == "On Mondays.", "meanwhile: what's saved during Put Back goes along: \(back.made.contents(claudes).keys.sorted())")

    let given = try MadeUpMove()
    for name in ["work/shop", "work/menu"] { try given.made.project(name) }
    try given.made.project("home/x")
    try given.made.keep(["deploy.md": "On Fridays."], for: given.made.root + "/work/shop")
    _ = try given.mover.moveForServing("work/shop"); _ = try given.mover.moveForServing("work/menu")
    try FileManager.default.moveItem(atPath: given.made.root + "/work/shop", toPath: given.made.root + "/home/shop")
    _ = given.mover.bringLateNotes()
    try saving(given, in: "shop", once: given.kept("menu/deploy.md")).give("shop", to: "work/menu")
    let texts = given.made.contents(given.kept("menu")).values.map { String(decoding: $0, as: UTF8.self) }
    check(texts.contains("Cash only.") && texts.contains("On Mondays."), "meanwhile: and what's saved while they join another project's: \(given.made.contents(given.kept("menu")).keys.sorted())")

    // Claude's old copies are gone, so a note it makes there is no newer version of one here.
    let old = try MadeUpMove(), menu = try old.made.project("work/menu")
    try old.made.keep(["deploy.md": "Only on Fridays, after the till is closed."], for: menu)
    _ = try old.mover.moveForServing("work/menu")
    old.time += 60
    try old.mover.removeOldCopies("menu")
    try old.later("---\nname: deploy\ndescription: Staging\n---\n\nStaging moved.\n", old.made.claude(menu).appendingPathComponent("deploy.md"))
    expectEqual(old.mover.bringLateNotes().brought, 1, "meanwhile: a note made after the old copies went comes over")
    check(old.made.text(old.kept("menu/deploy.md"))?.contains("after the till is closed") == true && old.made.text(old.kept("menu/deploy-2.md"))?.contains("Staging moved.") == true, "meanwhile: beside the one of that name: \(old.made.contents(old.kept("menu")).keys.sorted())")
}

private func notesLateChecks() throws {
    let move = try MadeUpMove(), made = move.made, manager = FileManager.default
    let shop = try made.project("work/shop"), menu = try made.project("work/menu")
    try made.keep(["deploy.md": "On Fridays.", "tax.md": "Round down.", "gone.md": "Old."], for: shop)
    try made.keep(["menu.md": "Lunch."], for: menu)
    _ = try move.mover.move(move.from(shop), to: "work/shop")
    _ = try move.mover.move(move.from(menu), to: "work/menu")
    let theirs = made.claude(shop), seen = move.places["shop"]?.seenAt
    func late() -> Int { move.mover.bringLateNotes().brought }
    expectEqual(late(), 0, "late: nothing new, nothing brought")
    // An edit made here before an old session saves the same note, with looks in between.
    try move.later("Weekly, says the owner.", move.kept("shop/stock.md"))
    expectEqual(late(), 0, "late: an edit here isn't late")
    try move.later("Daily, says Claude.", made.claude(shop).appendingPathComponent("stock.md"))
    expectEqual(late(), 1, "late: an old session's is, after it")
    expectEqual([made.text(move.kept("shop/stock.md")), made.text(move.kept("shop/stock-2.md"))], ["Weekly, says the owner.", "Daily, says Claude."], "late: and the edit stays, however often anyone looked")
    var without = NotesIndex.read(in: move.kept("shop"))
    for file in ["stock.md", "stock-2.md"] {
        try manager.removeItem(at: move.kept("shop/" + file))
        without.remove(file)
    }
    try made.write(without.text, to: move.kept("shop/MEMORY.md"))
    expectEqual(late(), 0, "late: nor does it come back once deleted")

    // Deleted in Graphitree.
    try manager.removeItem(at: move.kept("shop/gone.md"))
    var index = NotesIndex.read(in: move.kept("shop"))
    index.remove("gone.md")
    try made.write(index.text, to: move.kept("shop/MEMORY.md"))

    // Claude saves a new note, changes one, and changes one that was changed here too.
    try move.later("A new one.", theirs.appendingPathComponent("new.md"))
    try move.later("Never on Fridays.", theirs.appendingPathComponent("deploy.md"))
    try move.later("Round up, says Claude.", theirs.appendingPathComponent("tax.md"))
    try move.later("Round even, says the owner.", move.kept("shop/tax.md"))
    var claude = NotesIndex.read(in: theirs)
    claude.lines = claude.lines.map { $0.hasPrefix("- [deploy]") ? "- [deploy](deploy.md) — never on Fridays" : $0 } + ["- [new](new.md) — a new one", "Ask first."]
    try move.later(claude.text, theirs.appendingPathComponent("MEMORY.md"))
    expectEqual(late(), 3, "late: the new and the changed are brought")
    expectEqual(made.text(move.kept("shop/new.md")), "A new one.", "late: the new one")
    expectEqual(made.text(move.kept("shop/deploy.md")), "Never on Fridays.", "late: one only Claude changed replaces the kept one")
    expectEqual(made.text(move.kept("shop/tax.md")), "Round even, says the owner.", "late: one changed on both sides stays")
    expectEqual(made.text(move.kept("shop/tax-2.md")), "Round up, says Claude.", "late: and is kept twice")
    check(!manager.fileExists(atPath: move.kept("shop/gone.md").path), "late: one deleted here never comes back")
    let now = NotesIndex.read(in: move.kept("shop"))
    expectEqual(now.notes.sorted(), ["deploy.md", "new.md", "tax-2.md", "tax.md"], "late: each has its line, and the deleted one none")
    check(now.lines.contains("- [new](new.md) — a new one") && now.lines.contains("- [deploy](deploy.md) — never on Fridays") && now.lines.contains("Ask first."), "late: as Claude's index says")
    expectEqual(late(), 0, "late: running it again brings nothing")
    expectEqual(move.places["shop"]?.seenAt, seen, "late: what's been seen stays")
    check(move.places["shop"]!.movedAt > seen!, "late: from now on only what's later")

    // One place that can't be read doesn't stop the others.
    try move.later("Dinner.", made.claude(menu).appendingPathComponent("dinner.md"))
    try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: made.claude(menu).appendingPathComponent("dinner.md").path)
    try move.later("Another.", theirs.appendingPathComponent("another.md"))
    let result = move.mover.bringLateNotes()
    check(result.brought == 1 && result.problems.count == 1, "late: one place's problem doesn't stop the next")
    check((try? move.mover.removeOldCopies("menu")) == nil && manager.fileExists(atPath: made.claude(menu).path), "old copies: they stay while one isn't here yet")
    check((try? move.mover.putBack("menu")) == nil && move.places["menu"] != nil && NotesSetting.notesFolder(in: menu) != nil, "put back: not before every note is here")

    // Settings that can't be changed keep Graphitree's copy in use.
    try made.git(shop, "add", "-f", ".claude/settings.local.json")
    check((try? move.mover.putBack("shop")) == nil, "put back: refused when the line can't be taken out")
    check(move.places["shop"] != nil && manager.fileExists(atPath: move.kept("shop/deploy.md").path) && NotesSetting.notesFolder(in: shop) == move.kept("shop").path,
          "put back: and Graphitree's copy stays in use")
}

/// The record follows a repo that moves, a served repo without notes starts with Graphitree's, and
/// uninstalling puts all of it back.
private func notesFollowChecks() throws {
    let move = try MadeUpMove(), made = move.made, manager = FileManager.default
    let shop = try made.project("work/shop"), menu = try made.project("work/menu"), till = try made.project("work/till")
    for repo in ["work/stock", "work/rota", "personal/kiln"] { try made.project(repo) }
    try made.keep(["deploy.md": "On Fridays."], for: shop)
    try made.keep(["menu.md": "Lunch."], for: menu)
    let before = made.contents(made.claude(shop))
    try seeAll(made, shop)

    // Serving is what brings notes. Following the workflow on its own never does.
    func serve(_ project: String, _ mover: NotesMover?) throws -> [String: String] {
        try WorkflowServing.serve([.init(path: made.root + "/" + project, project: project)], workflow: .standard, playbook: Playbook(), outDirectory: made.data, notes: mover).problems
    }
    // The first project ever served has nothing with Claude, and still gets a place.
    expectEqual(try serve("work/till", move.mover), [:], "serve: the first project, without notes")
    expectEqual(NotesSetting.notesFolder(in: till), move.kept("till").path, "serve: gets a place")
    try move.later("Cash only.", made.claude(till).appendingPathComponent("cash.md"))
    expectEqual(move.mover.bringLateNotes().brought, 1, "serve: what a session that was running saves is brought over")

    expectEqual(try serve("work/shop", move.mover), [:], "serve: a project with notes")
    expectEqual(NotesSetting.notesFolder(in: shop), move.kept("shop").path, "serve: they're in Graphitree now")
    expectEqual(made.contents(move.kept("shop")), before, "serve: word for word")
    expectEqual(made.contents(made.claude(shop)), before, "serve: and Claude's own copies stay")
    expectEqual(try move.mover.moveForServing("work/shop"), 0, "serve: a second time changes nothing")
    try move.later("Cash only.", made.claude(shop).appendingPathComponent("cash.md"))
    expectEqual(move.mover.bringLateNotes().brought, 1, "serve: what a session that was open saves comes over")
    let shopNotes = made.contents(move.kept("shop"))
    expectEqual(try move.mover.moveForServing("work/menu"), 1, "serve: it says how many notes moved")
    check(NotesSetting.notesFolder(in: menu) != nil, "serve: with the line")

    expectEqual(try serve("work/stock", move.mover), [:], "serve: with notes")
    expectEqual(NotesSetting.notesFolder(in: made.root + "/work/stock"), move.kept("stock").path, "serve: starts a place for the repo's")
    expectEqual(try serve("work/rota", nil), [:], "serve: without")
    WorkflowServing.refreshStore(outDirectory: made.data)
    check(NotesSetting.notesFolder(in: made.root + "/work/rota") == nil && move.places["rota"] == nil, "serve: and following the workflow later adds no line")
    try made.write("{ not settings", to: settings(made.root + "/personal/kiln"))
    let refused = try serve("personal/kiln", move.mover)
    check(refused.values.first?.contains("settings.local.json") == true && WorkflowServing.load(from: made.data).repos[made.root + "/personal/kiln"] != nil, "serve: a repo whose settings can't be read is served, and says why its notes aren't here")
    try notesServingChecks()
    try notesServedWhoseChecks()

    // Moved in Graphitree, and back.
    let moved = try FolderMoves.perform(MoveRequest(item: "work/shop", newParent: "personal"), root: made.root, outDirectory: made.data, arrangement: nil)
    expectEqual(move.places["shop"]?.project, "personal/shop", "moved: the record follows the repo")
    check(moved.fixups?.notes == 1 && moved.fixups?.summary.contains("its notes") == true, "moved: and the move says so")
    check(move.mover.brokenLines().isEmpty && NotesPage.rows(places: NotesPlaces.load(from: made.data), folders: made.folders(moves: [moved]), data: made.data).filter { $0.title.hasSuffix("shop") }.map(\.state) == [.kept("shop")], "moved: its notes are still its, in one line")
    _ = try FolderMoves.undoLast(root: made.root, log: made.data)
    expectEqual(move.places["shop"]?.project, "work/shop", "moved: undoing takes it back")
    _ = try FolderMoves.perform(.rename("work", to: "jobs"), root: made.root, outDirectory: made.data, arrangement: nil)
    expectEqual(move.places.values.map(\.project).sorted(), ["jobs/menu", "jobs/shop", "jobs/stock", "jobs/till"], "moved: a main folder takes all of its repos' along")

    // Moved in Finder, which tells nobody. A copy isn't a move.
    try FolderFile.save(FolderMap(folders: [FolderLabel(path: "jobs", purpose: .work, holdsProjects: true), FolderLabel(path: "personal", purpose: .personal, holdsProjects: true)]), to: made.data)
    try manager.moveItem(atPath: made.root + "/jobs/till", toPath: made.root + "/jobs/register")
    try manager.copyItem(atPath: made.root + "/jobs/shop", toPath: made.root + "/personal/shop-copy")
    _ = move.mover.bringLateNotes()
    expectEqual(move.places["till"]?.project, "jobs/register", "moved in Finder: found by the line it took along")
    expectEqual(move.places["shop"]?.project, "jobs/shop", "moved in Finder: a copy doesn't take the notes")
    func asked() -> [NotesRow] { NotesLook.read(move.mover).rows.filter { if case .unclaimed = $0.state { true } else { false } } }
    check(asked().isEmpty, "moved in Finder: nothing to ask")
    expectEqual(NotesLook.read(move.mover).rows.first { $0.title == "jobs/shop" }?.holders, ["personal/shop-copy"], "moved in Finder: the page names the copy")

    // Another main folder can be someone else's, so only the owner can say the notes are its now.
    try manager.moveItem(atPath: made.root + "/jobs/stock", toPath: made.root + "/personal/stock")
    _ = move.mover.bringLateNotes()
    expectEqual(move.places["stock"]?.was, "jobs/stock", "moved in Finder: into another main folder, the notes don't follow")
    expectEqual(asked().map(\.title), ["jobs/stock"], "moved in Finder: the page asks")
    expectEqual(asked().map(\.state), [.unclaimed("stock", suggestion: "personal/stock")], "moved in Finder: and knows where it went")
    check((try? move.mover.give("stock", to: "personal/kiln")) == nil && (try? move.mover.give("shop", to: "personal/shop-copy")) == nil, "moved in Finder: they go to no other, nor from a repo that's here")
    try move.mover.give("stock", to: "personal/stock")
    expectEqual(move.places["stock"]?.project, "personal/stock", "moved in Finder: until the owner says so")
    check(asked().isEmpty && move.mover.brokenLines().isEmpty, "moved in Finder: which settles it")
    // The owner had put it with work in Arrange, by its old name.
    var said = FolderFile.load(from: made.data)!
    said.placement["personal/stock"] = .area("jobs")
    try FolderFile.save(said, to: made.data)
    try manager.moveItem(atPath: made.root + "/personal/stock", toPath: made.root + "/personal/stock-2")
    _ = move.mover.bringLateNotes()
    expectEqual(asked().map(\.state), [.unclaimed("stock", suggestion: "personal/stock-2")], "moved in Finder: a new name can undo what was said in Arrange, so that's asked too")
    try manager.moveItem(atPath: made.root + "/personal/stock-2", toPath: made.root + "/personal/stock")
    check(asked().isEmpty, "moved in Finder: and one that's back is its own again")
    // One that isn't answered yet still goes back to where Claude looks now.
    try manager.moveItem(atPath: made.root + "/jobs/register", toPath: made.root + "/personal/register")

    // Uninstalling.
    expectEqual(move.mover.putBackAll(), [], "put back: all of it")
    check(move.places.isEmpty && ["jobs/shop", "jobs/menu", "personal/stock", "personal/register", "personal/shop-copy"].allSatisfy { NotesSetting.notesFolder(in: made.root + "/" + $0) == nil }, "put back: no project's settings lead here any more")
    func now(_ project: String) -> URL { made.claude(FolderMoves.realPath(made.root + "/" + project)) }
    expectEqual(made.contents(now("jobs/shop")), shopNotes, "put back: with Claude, where it looks for them now")
    check(made.text(now("personal/register").appendingPathComponent("cash.md")) == "Cash only.", "put back: for each repo")
    try made.write("{", to: NotesPlaces.url(made.data))
    expectEqual(move.mover.putBackAll().count, 1, "put back: a record that can't be read is said")
}

/// What serving takes, what it leaves with Claude, a starter that serves, and stopping.
private func notesServingChecks() throws {
    let move = try MadeUpMove(), made = move.made, manager = FileManager.default
    try FolderFile.save(FolderMap(folders: [FolderLabel(path: "work", purpose: .work, holdsProjects: true), FolderLabel(path: "personal", purpose: .personal, holdsProjects: true)]), to: made.data)
    for project in ["work/shop", "work/till", "work/menu", "work/rota", "work/stock", "personal/kiln"] { try made.project(project) }
    func at(_ project: String) -> String { made.root + "/" + project }
    func request(_ project: String) -> WorkflowServing.Request { .init(path: at(project), project: project) }
    func serve(_ project: String) throws -> [String: String] {
        try WorkflowServing.serve([request(project)], workflow: .standard, playbook: Playbook(), outDirectory: made.data, notes: move.mover).problems
    }

    // Settings that can't be read leave Claude's folder alone.
    try made.keep(["deploy.md": "On Fridays."], for: at("work/shop"))
    let before = made.contents(made.claude(at("work/shop")))
    try made.write("{ not settings", to: settings(at("work/shop")))
    let problem = try serve("work/shop").values.first
    check(problem?.hasPrefix("Its notes stay with Claude: ") == true, "serve: settings that can't be read are said: \(problem ?? "nothing")")
    check(move.places.isEmpty && made.contents(made.claude(at("work/shop"))) == before, "serve: and Claude's folder is as it was")
    try manager.removeItem(at: settings(at("work/shop")))

    // A path that a project has left, with nothing moved yet. What's there stays.
    try made.keep(["old.md": "From before the move."], for: at("work/till"))
    let moved = try FolderMoves.perform(MoveRequest(item: "work/till", newParent: "personal"), root: made.root, outDirectory: made.data, arrangement: nil)
    check(moved.from == "work/till", "serve: the till moves")
    expectEqual(try serve("personal/till"), [:], "serve: a project whose notes are at a path it left")
    check(move.places["till"] != nil && ClaudeNotes.files(in: move.kept("till")).isEmpty, "serve: gets a place, without them")
    check(made.text(made.claude(at("work/till")).appendingPathComponent("old.md"))?.contains("From before the move.") == true, "serve: they stay with Claude")

    // A new repo where one has left can't tell whose they are, so it isn't given a line that would
    // hide them from Claude.
    try made.project("work/till")
    let second = try serve("work/till").values.first
    check(second?.hasPrefix("Its notes stay with Claude: Some were saved in work/till.") == true, "serve: a path another project has been at is left, and said: \(second ?? "nothing")")
    check(NotesSetting.notesFolder(in: at("work/till")) == nil && move.places.values.allSatisfy { $0.project != "work/till" }, "serve: no line and no place")

    // A starter that serves moves them too, and one that isn't served doesn't.
    try made.keep(["menu.md": "Lunch."], for: at("work/menu"))
    try made.keep(["rota.md": "Mondays."], for: at("work/rota"))
    let notice = [Seeds.Item(path: Seeds.agentsFile, kind: .file("# Menu\n\n" + WorkflowServing.noticeText + "\n"))]
    let plain = [Seeds.Item(path: Seeds.agentsFile, kind: .file("# Rota\n"))]
    check(WorkflowServing.servesStarter(notice) && !WorkflowServing.servesStarter(plain), "starter: which one serves")
    let written = Seeds.WriteResult(written: [Seeds.agentsFile])
    expectEqual(WorkflowServing.recordStarter(notice, written: written, repo: at("work/menu"), project: "work/menu", outDirectory: made.data, notes: move.mover), [], "starter: serving it")
    check(NotesSetting.notesFolder(in: at("work/menu")) == move.kept("menu").path && made.text(move.kept("menu/menu.md"))?.contains("Lunch.") == true, "starter: moves its notes")
    expectEqual(WorkflowServing.recordStarter(plain, written: written, repo: at("work/rota"), project: "work/rota", outDirectory: made.data, notes: move.mover), [], "starter: a shared one")
    check(NotesSetting.notesFolder(in: at("work/rota")) == nil && move.places["rota"] == nil, "starter: leaves them where they are")

    // What Repos brings for the ones served already, and stopping.
    try made.keep(["stock.md": "Count twice."], for: at("work/stock"))
    let rows = NotesLook.read(move.mover).rows
    expectEqual(NotesPage.toBring(rows, served: ["work/rota", "work/menu", "work/stock"]).map(\.title), ["work/rota", "work/stock"], "bring: the served ones with notes at Claude, not one whose notes are here")
    expectEqual(try serve("work/stock"), [:], "stop: a served project with notes")
    let record = WorkflowServing.load(from: made.data).repos[WorkflowServing.standard(at("work/stock"))]!
    _ = WorkflowServing.stop(record, repo: at("work/stock"))
    check(NotesSetting.notesFolder(in: at("work/stock")) == move.kept("stock").path && made.text(move.kept("stock/stock.md"))?.contains("Count twice.") == true, "stop: the notes and the line stay")
    try move.mover.putBack("stock")
    check(NotesSetting.notesFolder(in: at("work/stock")) == nil && made.text(made.claude(at("work/stock")).appendingPathComponent("stock.md"))?.contains("Count twice.") == true, "stop: Put Back returns them")
}

/// What serving must not take: a worktree's notes are its repo's, two projects can share one of Claude's
/// folders, and what serving left stays marked. A record that's missing isn't an empty one.
private func notesServedWhoseChecks() throws {
    func labels(_ folders: String...) -> FolderMap { FolderMap(folders: folders.map { FolderLabel(path: $0, purpose: .work, holdsProjects: true) }) }
    func words(_ look: NotesLook, _ project: String) -> NotesWhenServed { NotesPage.whenServed(look, project: project) }

    // A worktree beside its repo is on the Serve sheet too, and can be served first.
    let trees = try MadeUpMove(), root = trees.made.root
    try FolderFile.save(labels("work"), to: trees.made.data)
    let shop = try trees.made.project("work/shop")
    try trees.made.write("x", to: URL(fileURLWithPath: shop + "/a.txt"))
    try trees.made.git(shop, "add", "-A")
    try trees.made.git(shop, "commit", "-q", "-m", "first")
    try trees.made.git(shop, "worktree", "add", "-q", root + "/work/shop-fix")
    try trees.made.keep(["deploy.md": "On Fridays."], for: shop)
    try trees.made.keep(["fix.md": "From the worktree."], for: root + "/work/shop-fix")
    var look = NotesLook.read(trees.mover, isForServing: true)
    expectEqual([words(look, "work/shop"), words(look, "work/shop-fix")], [.moves(2), .here], "whose: a worktree's notes are its repo's, and the sheet says nothing for it")
    expectEqual(try trees.mover.moveForServing("work/shop-fix"), 0, "whose: serving the worktree first takes none")
    check(trees.places.isEmpty && NotesSetting.notesFolder(in: root + "/work/shop-fix") == nil, "whose: and gives it no place of its own")
    expectEqual(try trees.mover.moveForServing("work/shop"), 2, "whose: then its repo gets both, as the sheet said")

    // Claude calls `work/shop-docs` and `work-shop/docs` the same.
    let twins = try MadeUpMove(), made = twins.made
    try FolderFile.save(labels("work", "work-shop"), to: made.data)
    let one = try made.project("work/shop-docs"), two = try made.project("work-shop/docs")
    expectEqual(ClaudeNotes.folderName(for: one), ClaudeNotes.folderName(for: two), "whose: two projects that share one of Claude's folders")
    try made.keep(["secret.md": "The other client's."], for: two)
    let before = made.contents(made.claude(two))
    look = NotesLook.read(twins.mover, isForServing: true)
    for project in ["work/shop-docs", "work-shop/docs"] {
        guard case .stays(let why) = words(look, project) else { check(false, "whose: the sheet says that \(project)'s stay"); continue }
        check(why.contains("work/shop-docs") && why.contains("work-shop/docs"), "whose: the sheet names both for \(project): \(why)")
        let refused = Result { try twins.mover.moveForServing(project) }
        if case .failure(let error) = refused { expectEqual(error.localizedDescription, why, "whose: and serving says the same") } else { check(false, "whose: serving \(project) takes nobody's notes") }
    }
    check(twins.places.isEmpty && made.contents(made.claude(two)) == before && NotesSetting.notesFolder(in: one) == nil, "whose: nothing moved")
    try FileManager.default.removeItem(at: made.claude(two))
    expectEqual(try twins.mover.moveForServing("work/shop-docs"), 0, "whose: with no notes there, one starts here")
    try twins.later("The other client's.", made.claude(two).appendingPathComponent("late.md"))
    expectEqual(twins.mover.bringLateNotes().brought, 0, "whose: and what's saved in the shared folder later isn't taken for its own")
    // A folder inside another project is no project, so there's no doubt.
    try FileManager.default.removeItem(atPath: made.root + "/work-shop/docs")
    try made.project("work/till-app")
    try made.project("work/till")
    try FileManager.default.createDirectory(atPath: made.root + "/work/till/app", withIntermediateDirectories: true)
    try made.keep(["cash.md": "Cash only."], for: made.root + "/work/till-app")
    expectEqual(words(NotesLook.read(twins.mover, isForServing: true), "work/till-app"), .moves(1), "whose: a project wins over a folder inside another")

    // What serving leaves as maybe another project's stays marked once the project is kept.
    let left = try MadeUpMove()
    try FolderFile.save(labels("work", "personal"), to: left.made.data)
    let was = try left.made.project("work/shop")
    try FileManager.default.createDirectory(atPath: was + "/docs", withIntermediateDirectories: true)
    try left.made.keep(["old.md": "The first shop's."], for: was + "/docs")
    try FileManager.default.createDirectory(atPath: left.made.root + "/personal", withIntermediateDirectories: true)
    _ = try FolderMoves.perform(MoveRequest(item: "work/shop", newParent: "personal"), root: left.made.root, outDirectory: left.made.data, arrangement: nil)
    try left.made.project("work/shop")
    try FileManager.default.createDirectory(atPath: was + "/docs", withIntermediateDirectories: true)
    expectEqual(try left.mover.moveForServing("work/shop"), 0, "whose: a new repo where one was gets none of the first one's")
    let rows = NotesLook.read(left.mover).rows
    expectEqual(NotesPage.toBring(rows, served: ["work/shop"]).map(\.title), [], "whose: nor does Bring Notes take them after")
    check(NotesPage.moveAll(rows).allSatisfy { $0.title != "work/shop" } && rows.contains { $0.title == "work/shop" && NotesPage.waiting($0) == "1 more with Claude, from work/shop/docs" }, "whose: nor Move All, and the row says where they're from: \(rows.map { NotesPage.waiting($0) ?? "" })")

    // Notes ticked for a backup, and no record of them: it's lost, so none is made over it.
    let lost = try MadeUpMove()
    try FolderFile.save(labels("work"), to: lost.made.data)
    try lost.made.project("work/shop")
    try lost.made.keep(["deploy.md": "On Fridays."], for: lost.made.root + "/work/shop")
    func ticked(_ folders: [String]) throws { try GraphPlans.save([GraphPlan(id: "one", name: "One", areaIDs: [], backup: BackupPlan(destination: .local, notesFrom: folders), isHome: true)], to: lost.made.data) }
    try ticked(["work"])
    for (what, move) in [("serving", { _ = try lost.mover.moveForServing("work/shop") }), ("Move", { _ = try lost.mover.move(lost.from(lost.made.root + "/work/shop"), to: "work/shop") })] as [(String, () throws -> Void)] {
        do { try move(); check(false, "lost: \(what) stops") } catch { check(error.localizedDescription.contains("places.json") && error.localizedDescription.contains("Back Up"), "lost: \(what) stops, and says what to do: \(error.localizedDescription)") }
    }
    check(!NotesPlaces.isThere(in: lost.made.data) && NotesSetting.notesFolder(in: lost.made.root + "/work/shop") == nil, "lost: no new record, so the backup still stops")
    try lost.made.write("# Mine\n", to: URL(fileURLWithPath: lost.made.home + "/.claude/CLAUDE.md"))
    try lost.mover.moveOwnRules()
    check(lost.made.text(OwnRules.url(lost.made.data)) == "# Mine\n" && !NotesPlaces.isThere(in: lost.made.data), "lost: moving your rules makes none either")
    try ticked([])
    expectEqual(try lost.mover.moveForServing("work/shop"), 1, "lost: with the ticks off, it starts again")
}

/// Whose notes are whose once repos have moved, and what a stop halfway leaves.
private func notesWhoseChecks() throws {
    let move = try MadeUpMove(), made = move.made, manager = FileManager.default
    try FolderFile.save(FolderMap(folders: [FolderLabel(path: "work", purpose: .work, holdsProjects: true), FolderLabel(path: "personal", purpose: .personal, holdsProjects: true)]), to: made.data)
    for project in ["work/shop", "work/till", "personal/kiln"] { try made.project(project) }
    try made.keep(["deploy.md": "On Fridays."], for: made.root + "/work/shop")
    try made.keep(["cash.md": "Cash only."], for: made.root + "/work/till")
    _ = try move.mover.move(move.from(made.root + "/work/shop"), to: "work/shop")
    _ = try move.mover.move(move.from(made.root + "/work/till"), to: "work/till")

    // A new repo starts where one that moved away was.
    let moved = try FolderMoves.perform(MoveRequest(item: "work/shop", newParent: "personal"), root: made.root, outDirectory: made.data, arrangement: nil)
    let old = made.claude(made.root + "/work/shop")
    try move.later("Said to the old place.", old.appendingPathComponent("late.md"))
    expectEqual(move.mover.bringLateNotes().brought, 0, "whose: what's saved at the old place after a move could be anyone's")
    func rows() -> [NotesRow] { NotesPage.rows(places: NotesPlaces.load(from: made.data), folders: made.folders(moves: [moved]), data: made.data) }
    expectEqual(rows().first { $0.title == "personal/shop" }?.sources.map(\.notes), [["late.md"]], "whose: so the page has it, for the owner to move")
    try made.project("work/shop")
    try move.later("The new shop's.", old.appendingPathComponent("new-shop.md"))
    expectEqual(move.mover.bringLateNotes().brought, 0, "whose: a new repo at the old place keeps its own")
    check(!manager.fileExists(atPath: move.kept("shop/new-shop.md").path), "whose: they aren't the moved one's")
    check(rows().contains { $0.title == "work/shop" && $0.state == .withClaude("work/shop") } && rows().first { $0.title == "personal/shop" }?.hasOldCopies == false, "whose: and the page lists it")
    try move.mover.removeOldCopies("shop")
    check(manager.fileExists(atPath: old.appendingPathComponent("new-shop.md").path), "whose: removing old copies leaves them")

    // An edit made here is never replaced, however many notes came since.
    let at = made.claude(made.root + "/work/till")
    try move.later("Edited here.", move.kept("till/cash.md"))
    try move.later("Another.", at.appendingPathComponent("another.md"))
    expectEqual(move.mover.bringLateNotes().brought, 1, "edited: another note comes")
    try move.later("From an old session.", at.appendingPathComponent("cash.md"))
    expectEqual(move.mover.bringLateNotes().brought, 1, "edited: then one that was edited here")
    check(made.text(move.kept("till/cash.md")) == "Edited here." && made.text(move.kept("till/cash-2.md")) == "From an old session.", "edited: both are kept")

    // The deleted repo's notes aren't the next one's when another takes its path.
    try manager.removeItem(atPath: made.root + "/personal/shop")
    _ = try FolderMoves.perform(MoveRequest(item: "work/till", newParent: "personal", newName: "shop"), root: made.root, outDirectory: made.data, arrangement: nil)
    expectEqual(move.places["till"]?.project, "personal/shop", "whose: a repo can take a deleted one's path")
    expectEqual(move.places["shop"]?.was, "personal/shop", "whose: and the deleted one's notes are nobody's then")

    // Stopped while two folders were being joined.
    let kept = move.kept("till"), aside = move.kept("till.old.partial"), had = made.contents(kept)
    try manager.moveItem(at: kept, to: aside)
    expectEqual(move.mover.bringLateNotes().problems, [], "stopped: a folder that was being replaced is put back")
    expectEqual(made.contents(kept), had, "stopped: with every note")
    try manager.copyItem(at: kept, to: aside)
    try made.keep(["kiln.md": "Hot."], for: made.root + "/personal/kiln")
    _ = try move.mover.move(move.from(made.root + "/personal/kiln"), to: "personal/shop")
    check(!manager.fileExists(atPath: aside.path) && manager.fileExists(atPath: move.kept("till/kiln.md").path), "stopped: what was left over doesn't stop the next one")

    // In a folder of its own, a note is listed by its path, once.
    try made.write("---\nname: first\n---\nOld.", to: kept.appendingPathComponent("old/first.md"))
    try move.mover.addMissingLines("till")
    try move.mover.addMissingLines("till")
    expectEqual(NotesIndex.read(in: kept).notes.filter { $0.contains("first") }, ["old/first.md"], "lines: a note in a subfolder is listed by its path")
    expectEqual(NotesPage.rows(places: NotesPlaces.load(from: made.data), folders: [], data: made.data).first { $0.title == "personal/shop" }?.unlisted, 0, "lines: and counts as listed")

    // Someone changed the line by hand. Another project can get the name of this place later, so what
    // was for these notes goes with them.
    let hand = try MadeUpMove(), first = try hand.made.project("work/shop"), second = try hand.made.project("personal/shop"), mine = hand.made.home + "/mine"
    try manager.createDirectory(atPath: mine, withIntermediateDirectories: true)
    try hand.made.keep(["deploy.md": "On Fridays."], for: second)
    for line in [nil, mine, hand.made.home + "/not-there"] {
        try? manager.removeItem(at: settings(first))
        try hand.made.keep(["till.md": "Count twice."], for: first)
        _ = try hand.mover.move(hand.from(first), to: "work/shop")
        let own = line.map { "\"autoMemoryDirectory\": \"\($0)\", " } ?? ""
        try hand.made.write("{ \(own)\"permissions\": { \"additionalDirectories\": [\"\(hand.kept("shop").path)\", \"\(line ?? "/a")\"] } }", to: settings(first))
        try hand.mover.putBack("shop")
        check(opened(first) == [line ?? "/a"] && NotesSetting.notesFolder(in: first) == (line == mine ? mine : nil), "put back: with \(line ?? "no line") written by hand, only what was for these notes goes")
    }
    // A file nothing has to come out of isn't Graphitree's to judge, whoever keeps it.
    try? manager.removeItem(at: settings(first))
    _ = try hand.mover.move(hand.from(first), to: "work/shop")
    try hand.made.write("{ \"autoMemoryDirectory\": \"\(mine)\" }", to: settings(first))
    try hand.made.git(first, "add", "-f", ".claude/settings.local.json")
    try hand.mover.putBack("shop")
    check(hand.places.isEmpty && NotesSetting.notesFolder(in: first) == mine, "put back: a line of the owner's in a file git tracks doesn't stop it")
    try hand.made.git(first, "rm", "-q", "--cached", "-f", ".claude/settings.local.json")
    try manager.removeItem(at: settings(first))

    _ = try hand.mover.move(hand.from(second), to: "personal/shop")
    check(hand.places.mapValues(\.project) == ["shop-personal": "personal/shop"] && opened(second) == [hand.kept("shop-personal").path] && !opened(first).contains { $0.hasPrefix(hand.kept("").path) }, "put back: so another project's notes don't open there, and it gets a name of its own")

    // Deleted in Finder: the line can still be taken out.
    try manager.removeItem(at: kept)
    try move.mover.putBack("till")
    check(move.places["till"] == nil && NotesSetting.notesFolder(in: made.root + "/personal/shop") == nil && opened(made.root + "/personal/shop") == [], "put back: with the notes' folder gone, the line and the record go")
    check(manager.fileExists(atPath: at.appendingPathComponent("cash.md").path), "put back: and Claude's own copies stay")
}

/// A line of the owner's own can mean the opposite under another heading.
private func notesJoinChecks() {
    func joined(_ ours: String, _ theirs: String) -> [String] {
        var index = NotesIndex(text: ours)
        index.join(NotesIndex(text: theirs), renamed: [:])
        return index.lines
    }
    expectEqual(joined("# Memory\n## Always\n- Use spaces\n", "# Memory\n## Never\n- Push on Fridays\n"), ["# Memory", "## Always", "- Use spaces", "", "## Never", "- Push on Fridays"], "join: a line keeps its heading")
    expectEqual(joined("## Never\n- Guess\n\n## Always\n- Ask\n", "## Never\n- Guess\n- Push\n## Always\n- Guess\n"), ["## Never", "- Guess", "- Push", "", "## Always", "- Ask", "- Guess"], "join: under the same one when it's there")
    expectEqual(joined("## Never\n- Guess\n", "Ask first.\n"), ["Ask first.", "## Never", "- Guess"], "join: and one without a heading gets none")
    expectEqual(joined("Ask first.\n", "Ask first.\nThen do.\n"), ["Ask first.", "Then do."], "join: a line that's here isn't added again")
    let code = "## Run\n```\n# first\nmake\n\nmake\n```\n"
    expectEqual(joined("## Run\n- By hand\n", code), ["## Run", "- By hand", "```", "# first", "make", "", "make", "```"], "join: a block of code comes whole")
    expectEqual(joined(code + "- By hand\n", code), NotesIndex(text: code + "- By hand\n").lines, "join: once")
    let nested = "## Till\n### Never\n- Guess\n## Shop\n### Never\n- Guess\n"
    expectEqual(joined("# Notes\n", "# Memory\n" + nested), ["# Notes", "", "## Till", "### Never", "- Guess", "", "## Shop", "### Never", "- Guess"], "join: a line under two headings stays under both")
    expectEqual(joined("## Till\n### Never\n- Push\n## Shop\n", nested), ["## Till", "### Never", "- Push", "- Guess", "## Shop", "", "### Never", "- Guess"], "join: each where that heading is")
}

/// The projects folder gets another name, and a session makes the old one's notes folder again.
private func notesRenamedRootChecks() throws {
    let move = try MadeUpMove(), made = move.made, manager = FileManager.default
    let shop = try made.project("work/shop")
    try made.keep(["deploy.md": "On Fridays."], for: shop)
    _ = try move.mover.move(move.from(shop), to: "work/shop")
    let root = made.home + "/Projects"
    try manager.moveItem(atPath: made.root, toPath: root)
    try made.write("---\nname: since\ndescription: Since then\n---\nText", to: move.kept("shop/since.md"))
    try made.write("- [since](since.md) — Since then\n", to: move.kept("shop/MEMORY.md"))
    var mover = move.mover
    (mover.root, mover.data) = (root, URL(fileURLWithPath: root).appendingPathComponent(made.data.lastPathComponent, isDirectory: true))
    let now = NotesPlaces.folder("shop", in: mover.data)
    expectEqual(mover.brokenLines(), ["shop"], "renamed: the line leads to the old folder")
    expectEqual(mover.fixLines(), [], "renamed: it can be corrected, though a session made the old folder again")
    expectEqual(NotesSetting.notesFolder(in: root + "/work/shop").map { NotesSetting.isSame($0, now) }, true, "renamed: it leads here")
    expectEqual(opened(root + "/work/shop").map { NotesSetting.isSame($0, now) }, [true], "renamed: and Claude may open it, not the old one")
    expectEqual(NotesIndex.read(in: now).notes, ["deploy.md", "since.md"], "renamed: with the note that was saved there since")

    // Put back instead, with the old folder made again and a note saved there.
    let late = try MadeUpMove(), till = try late.made.project("work/till")
    try late.made.keep(["cash.md": "Count twice."], for: till)
    _ = try late.mover.move(late.from(till), to: "work/till")
    var after = late.mover
    after.data = late.made.base.appendingPathComponent("moved/\(late.made.data.lastPathComponent)", isDirectory: true)
    try manager.createDirectory(at: after.data.deletingLastPathComponent(), withIntermediateDirectories: true)
    try manager.moveItem(at: late.made.data, to: after.data)
    try late.made.write("---\nname: since\ndescription: Since then\n---\nText", to: late.kept("till/since.md"))
    try late.made.write("- [since](since.md) — Since then\n", to: late.kept("till/MEMORY.md"))
    try after.putBack("till")
    check(NotesSetting.notesFolder(in: till) == nil && opened(till) == [], "renamed: put back, nothing leads to the old folder")
    expectEqual(late.made.contents(late.made.claude(till)).keys.sorted(), ["MEMORY.md", "cash.md", "since.md"], "renamed: and Claude has what was saved there since")

    // A line of someone else's isn't touched.
    try made.write("{\"autoMemoryDirectory\": \"\(made.home)/mine/notes/shop\"}", to: settings(root + "/work/shop"))
    try manager.createDirectory(atPath: made.home + "/mine/notes/shop", withIntermediateDirectories: true)
    expectEqual(mover.fixLines().count, 1, "renamed: a folder that isn't Graphitree's stays the owner's choice")
}

/// What the Notes page's own buttons change in a kept project's notes.
private func notesTidyChecks() throws {
    let move = try MadeUpMove(), made = move.made, manager = FileManager.default
    let shop = try made.project("work/shop")
    try made.keep(["deploy.md": "On Fridays.", "tax.md": "Round down."], for: shop)
    _ = try move.mover.move(move.from(shop), to: "work/shop")
    func index() -> NotesIndex { NotesIndex.read(in: move.kept("shop")) }

    try move.mover.delete(move.kept("shop/tax.md"), from: "shop")
    check(!manager.fileExists(atPath: move.kept("shop/tax.md").path) && index().notes == ["deploy.md"], "delete: the note and its line are gone")
    check(manager.enumerator(atPath: move.trashed.path)?.contains { ($0 as? String)?.hasSuffix("/tax.md") == true } == true, "delete: to the Trash")
    expectEqual(move.mover.bringLateNotes().brought, 0, "delete: and Claude's old copy doesn't bring it back")
    try made.write("Mine.", to: made.base.appendingPathComponent("mine.md"))
    for file in [made.base.appendingPathComponent("mine.md"), move.kept("shop/../places.json"), move.kept("shop/MEMORY.md")] {
        check((try? move.mover.delete(file, from: "shop")) == nil && manager.fileExists(atPath: file.path), "delete: only a note that's in there")
    }

    try made.write("---\nname: stock\ndescription: Count twice\n---\nText", to: move.kept("shop/stock.md"))
    try move.mover.addMissingLines("shop")
    check(index().notes == ["deploy.md", "stock.md"] && index().lines.last == "- [stock](stock.md) — Count twice", "lines: a note without one gets it")
    let had = made.contents(move.kept("shop"))
    try move.mover.addMissingLines("shop")
    expectEqual(made.contents(move.kept("shop")), had, "lines: and only once")

    let before = move.places["shop"]!
    move.time += 60
    try move.mover.markSeen("shop")
    let after = move.places["shop"]!
    // Saving a date rounds it by less than a microsecond.
    check(abs(after.seenAt.timeIntervalSince(move.time)) < 0.001 && after.seenAt > before.seenAt && after.movedAt == before.movedAt, "seen: opening a project's notes marks them seen, and nothing else")
}
