import Foundation

// Checks for moving Claude's notes into Graphitree's folder and putting them back, on made-up repos
// and a made-up home. Called from main.swift.

/// A made-up home with its mover, a clock that only moves when told, and a Trash of its own.
private final class MadeUpMove {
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

func notesMoveChecks() throws {
    try notesSettingChecks()
    try notesMoverChecks()
    try notesLateChecks()
    try notesFollowChecks()
    try notesTidyChecks()
}

private func notesSettingChecks() throws {
    let made = try MadeUpNotes(), manager = FileManager.default, now = Date(timeIntervalSince1970: 1_800_000_000)
    let repo = try made.project("work/shop"), file = settings(repo)
    let notes = NotesPlaces.folder("shop", in: made.data)
    try seeAll(made, repo)
    func add(_ folder: String = repo) throws -> (madeFile: Bool, excluded: Bool) { try NotesSetting.add(notes, to: folder, copies: made.copies, now: now) }
    func remove(_ added: (madeFile: Bool, excluded: Bool), _ folder: String = repo) throws {
        try NotesSetting.remove(from: folder, madeFile: added.madeFile, excluded: added.excluded, copies: made.copies, now: now)
    }
    func copies() -> Int { (try? manager.contentsOfDirectory(atPath: made.copies.path))?.count ?? 0 }
    func status() throws -> String { try made.git(repo, "status", "--porcelain", "-uall") }
    let exclude = URL(fileURLWithPath: repo + "/.git/info/exclude"), excludeBefore = made.text(exclude)

    let fresh = try add()
    check(fresh.madeFile && fresh.excluded, "setting: a file is made and hidden from git")
    expectEqual(NotesSetting.notesFolder(in: repo), notes.path, "setting: it names the folder")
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
        check(!added.madeFile && NotesSetting.notesFolder(in: repo) == notes.path, "setting: added to \(shape.debugDescription)")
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
    check((try? NotesSetting.remove(from: repo, madeFile: true, excluded: false, copies: made.copies, now: now)) == nil && made.text(file) == "{}", "setting: nor removed")

    let linked = try made.project("work/linked"), outside = made.base.appendingPathComponent("dotfiles")
    try made.write("{}", to: outside.appendingPathComponent("settings.local.json"))
    try manager.createSymbolicLink(atPath: linked + "/.claude", withDestinationPath: outside.path)
    check(NotesSetting.problem(in: linked, for: notes) != nil && (try? add(linked)) == nil, "setting: a .claude that leads outside isn't written through")
    try manager.removeItem(atPath: linked + "/.claude")
    try manager.createDirectory(atPath: linked + "/.claude", withIntermediateDirectories: true)
    try manager.createSymbolicLink(atPath: settings(linked).path, withDestinationPath: outside.path + "/settings.local.json")
    check(NotesSetting.problem(in: linked, for: notes) != nil && (try? add(linked)) == nil, "setting: nor a file that does")
    expectEqual(made.text(outside.appendingPathComponent("settings.local.json")), "{}", "setting: what it leads to is as it was")

    let ignored = try made.project("work/ignored")
    try made.write(".claude/\n", to: URL(fileURLWithPath: ignored + "/.gitignore"))
    let hidden = try add(ignored)
    check(!hidden.excluded, "setting: a file git ignores already needs no line")
    let plain = try made.project("notes-only", isRepo: false)
    let folder = try add(plain)
    check(!folder.excluded, "setting: a plain folder needs none either")
    check((try? NotesSetting.remove(from: made.root + "/gone", madeFile: true, excluded: true, copies: made.copies, now: now)) != nil, "setting: a folder that has gone has nothing to take out")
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
    try made.write("mine", to: move.kept("shop/own.md"))
    check((try? move.mover.move(move.from(shop), to: "work/shop")) == nil && made.text(move.kept("shop/own.md")) == "mine", "move: a folder the record doesn't know stops it")
    try manager.removeItem(at: move.kept("shop"))
    try made.write("half a copy", to: move.kept("shop.partial/own.md"))
    check((try? move.mover.move(move.from(shop), to: "work/shop")) != nil && !manager.fileExists(atPath: move.kept("shop/own.md").path), "move: what a crash left goes to the Trash first")

    // The general notes.
    expectEqual(try move.mover.move(move.from(made.home, made.root), to: ""), 2, "general: both folders' notes move")
    expectEqual([NotesSetting.notesFolder(in: made.home), NotesSetting.notesFolder(in: made.root)], [move.kept("general").path, move.kept("general").path], "general: both get the line")
    expectEqual(NotesIndex.read(in: move.kept("general")).notes.sorted(), ["code.md", "home.md"], "general: one index for both")
    try move.mover.putBack("general")
    expectEqual(made.contents(made.claude(made.home)).keys.sorted(), ["MEMORY.md", "code.md", "home.md"], "general: put back, the home folder has them all")
    expectEqual(made.contents(made.claude(made.root)), made.contents(made.claude(made.home)), "general: and so has the projects folder")
    check(NotesSetting.notesFolder(in: made.home) == nil && NotesSetting.notesFolder(in: made.root) == nil, "general: the lines are out")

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
    expectEqual(twins.places["shop"]?.cameFrom, [a, b, old].map(ClaudeNotes.folderName), "join: every folder they came from is kept")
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
    expectEqual(moved.brokenLines(), [], "lines: none left")
    try twins.made.write("{\n  \"autoMemoryDirectory\": \"\(twins.made.home)\"\n}\n", to: settings(other))
    expectEqual(moved.fixLines().count, 1, "lines: one that names another folder that's there is left, and said")
    expectEqual(NotesSetting.notesFolder(in: other), twins.made.home, "lines: as it was")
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

    // An empty place, for a repo Claude has nothing about.
    func start(_ project: String) throws -> Bool { try move.mover.startEmpty(project) }
    let tooSoon = try start("work/till")
    check(!tooSoon && NotesSetting.notesFolder(in: till) == nil, "start: not before any notes are kept here")
    _ = try move.mover.move(move.from(shop), to: "work/shop")
    let again = try start("work/shop"), theirs = try start("work/menu")
    check(!again && !theirs && NotesSetting.notesFolder(in: menu) == nil, "start: nor where notes are, with Graphitree or with Claude")
    let started = try start("work/till")
    check(started && NotesSetting.notesFolder(in: till) == move.kept("till").path, "start: a repo without any gets a place")
    try move.later("Cash only.", made.claude(till).appendingPathComponent("cash.md"))
    expectEqual(move.mover.bringLateNotes().brought, 1, "start: what a session that was running saves is brought over")

    // Serving is what starts one. Following the workflow on its own never does.
    func serve(_ project: String, _ mover: NotesMover?) throws -> [String: String] {
        try WorkflowServing.serve([.init(path: made.root + "/" + project, project: project)], workflow: .standard, playbook: Playbook(), outDirectory: made.data, notes: mover).problems
    }
    expectEqual(try serve("work/stock", move.mover), [:], "serve: with notes")
    expectEqual(NotesSetting.notesFolder(in: made.root + "/work/stock"), move.kept("stock").path, "serve: starts a place for the repo's")
    expectEqual(try serve("work/rota", nil), [:], "serve: without")
    WorkflowServing.refreshStore(outDirectory: made.data)
    check(NotesSetting.notesFolder(in: made.root + "/work/rota") == nil && move.places["rota"] == nil, "serve: and following the workflow later adds no line")
    try made.write("{ not settings", to: settings(made.root + "/personal/kiln"))
    let refused = try serve("personal/kiln", move.mover)
    check(refused.values.first?.contains("settings.local.json") == true && WorkflowServing.load(from: made.data).repos[made.root + "/personal/kiln"] != nil, "serve: a repo whose settings can't be read is served, and says why its notes aren't here")

    // Moved in Graphitree, and back.
    let moved = try FolderMoves.perform(MoveRequest(item: "work/shop", newParent: "personal"), root: made.root, outDirectory: made.data, arrangement: nil)
    expectEqual(move.places["shop"]?.project, "personal/shop", "moved: the record follows the repo")
    check(moved.fixups?.notes == 1 && moved.fixups?.summary.contains("its notes") == true, "moved: and the move says so")
    check(move.mover.brokenLines().isEmpty && NotesPage.rows(places: NotesPlaces.load(from: made.data), folders: made.folders(moves: [moved]), data: made.data).filter { $0.title.hasSuffix("shop") }.map(\.state) == [.kept("shop")], "moved: its notes are still its, in one line")
    _ = try FolderMoves.undoLast(root: made.root, log: made.data)
    expectEqual(move.places["shop"]?.project, "work/shop", "moved: undoing takes it back")
    _ = try FolderMoves.perform(.rename("work", to: "jobs"), root: made.root, outDirectory: made.data, arrangement: nil)
    expectEqual(move.places.values.map(\.project).sorted(), ["jobs/shop", "jobs/stock", "jobs/till"], "moved: a main folder takes all of its repos' along")

    // Moved in Finder, which tells nobody. A copy isn't a move.
    try manager.moveItem(atPath: made.root + "/jobs/till", toPath: made.root + "/personal/register")
    try manager.copyItem(atPath: made.root + "/jobs/shop", toPath: made.root + "/personal/shop-copy")
    _ = move.mover.bringLateNotes()
    expectEqual(move.places["till"]?.project, "personal/register", "moved in Finder: found by the line it took along")
    expectEqual(move.places["shop"]?.project, "jobs/shop", "moved in Finder: a copy doesn't take the notes")

    // Uninstalling.
    expectEqual(move.mover.putBackAll(), [], "put back: all of it")
    check(move.places.isEmpty && ["jobs/shop", "jobs/stock", "personal/register"].allSatisfy { NotesSetting.notesFolder(in: made.root + "/" + $0) == nil }, "put back: no project's settings lead here any more")
    func now(_ project: String) -> URL { made.claude(FolderMoves.realPath(made.root + "/" + project)) }
    expectEqual(made.contents(now("jobs/shop")), before, "put back: with Claude, where it looks for them now")
    check(made.text(now("personal/register").appendingPathComponent("cash.md")) == "Cash only.", "put back: for each repo")
    try made.write("{", to: NotesPlaces.url(made.data))
    expectEqual(move.mover.putBackAll().count, 1, "put back: a record that can't be read is said")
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
