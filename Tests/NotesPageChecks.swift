import Foundation

// Checks for what the Notes page lists, and its words. Called from main.swift.

func notesPageChecks() throws {
    let made = try MadeUpNotes()
    let shop = try made.project("work/shop"), till = try made.project("personal/till")
    try made.keep(["deploy.md": "On Fridays.", "stock.md": "Count twice."], for: shop)
    try FileManager.default.createDirectory(atPath: shop + "/docs", withIntermediateDirectories: true)
    try made.keep(["old.md": "Moved with it."], for: made.root + "/work/shop/docs")
    try made.keep(["fonts.md": "Use embedded ones."], for: made.home)
    try made.keep(["a.md": "One."], for: made.root)
    try made.keep(["b.md": "Two."], for: made.root + "/old/till")
    try made.keep(["c.md": "Three."], for: made.home + "/elsewhere")
    var places = NotesPlaces()
    func rows() -> [NotesRow] { NotesPage.rows(places: places, folders: made.folders(), data: made.data) }

    let before = rows()
    expectEqual(before.map(\.title), ["work/shop", "General", "old-till", "~/elsewhere"], "notes page: projects first, then general, then old places, then the ones that stay")
    expectEqual(before.map(\.count), [3, 2, 1, 1], "notes page: a project's folders count as one, and so do the general ones")
    expectEqual(before.map(\.state), [.withClaude("work/shop"), .withClaude(""), .moved(suggestion: "personal/till"), .outside], "notes page: each says where its notes are")
    check(before.allSatisfy { $0.changed != nil }, "notes page: and when they last changed")

    // One that's kept, with a note the owner hasn't seen.
    let kept = NotesPlaces.folder("till", in: made.data)
    try made.write("---\nname: rounding\ndescription: Round once\ntype: project\n---\nText", to: kept.appendingPathComponent("rounding.md"))
    try made.write("- [rounding](rounding.md) — Round once\n", to: kept.appendingPathComponent("MEMORY.md"))
    places.places["till"] = .init(project: "personal/till", cameFrom: [ClaudeNotes.folderName(for: made.root + "/old/till"): .now.addingTimeInterval(60)], seenAt: .now.addingTimeInterval(-60))
    let after = rows()
    expectEqual(after.map(\.title), ["personal/till", "work/shop", "General", "~/elsewhere"], "notes page: notes that moved aren't listed where they came from")
    check(after[0].state == .kept("till") && after[0].count == 1 && after[0].indexLines == 1 && after[0].new == 1 && after[0].sources.isEmpty, "notes page: a kept one says how long its index is and what's new")
    check(after[0].hasOldCopies && after[0].unlisted == 0, "notes page: and that the old copies are still with Claude")
    try made.write("Text", to: kept.appendingPathComponent("unlisted.md"))
    expectEqual(rows()[0].unlisted, 1, "notes page: a note the index doesn't list is counted")
    try made.keep(["late.md": "From a folder of its own."], for: till)
    expectEqual(rows()[0].sources.map(\.notes), [["late.md"]], "notes page: notes still with Claude for a kept project can join it")
    notesWordsChecks()
    try notesLookChecks()
    playbookLineChecks()
}

/// Everything the page shows, read from a made-up home.
private func notesLookChecks() throws {
    let made = try MadeUpNotes()
    let shop = try made.project("work/shop"), menu = try made.project("work/menu"), till = try made.project("work/till")
    try made.write("x", to: URL(fileURLWithPath: shop + "/a.txt"))
    try made.git(shop, "add", "-A")
    try made.git(shop, "commit", "-q", "-m", "first")
    try made.git(shop, "worktree", "add", "-q", made.root + "/work/shop-sale")
    for repo in [shop, menu, till] { try made.keep(["deploy.md": "On Fridays."], for: repo) }
    try made.write(#"{"autoMemoryDirectory": "~/elsewhere"}"#, to: URL(fileURLWithPath: menu + "/.claude/settings.local.json"))
    let mover = NotesMover(data: made.data, root: made.root, home: made.home, copies: made.copies, locks: made.base.appendingPathComponent("locks"), trash: { try FileManager.default.removeItem(at: $0) }, now: { .now })
    _ = try mover.move(made.folders().filter { $0.place == .project("work/shop") }, to: "work/shop")

    var look = NotesLook.read(mover)
    expectEqual(look.rows.map(\.title), ["work/menu", "work/shop", "work/till"], "look: every project with notes")
    expectEqual(look.notes["shop"]?.map(\.name), ["deploy"], "look: a kept one's notes are read")
    expectEqual(look.projects, ["work/menu", "work/shop", "work/till"], "look: the projects to pick from, without worktrees")
    check(look.rows[0].problem?.contains("already names another notes folder") == true && look.rows[2].problem == nil, "look: why one can't move")
    check(look.unavailable == nil && look.brokenLines.isEmpty && look.rows[1].problem == nil, "look: and nothing else is wrong")

    // Its line is gone: said once, with a button, and not on the row too.
    try FileManager.default.removeItem(atPath: shop + "/.claude/settings.local.json")
    look = NotesLook.read(mover)
    check(look.brokenLines == ["work/shop"] && look.rows[1].problem == nil, "look: a project whose line is gone, by its path")
    try made.write("{", to: NotesPlaces.url(made.data))
    look = NotesLook.read(mover)
    check(look.unavailable?.contains("places.json") == true, "look: a record that can't be read stops everything")

    // One repo mapped by itself has no projects for notes to belong to.
    let alone = try DataFolder.create(in: URL(fileURLWithPath: till, isDirectory: true))
    check(NotesMover.unavailable(alone) != nil && NotesMover.unavailable(made.base) != nil, "look: notes aren't kept for a repo on its own, or before the move to Graphitree's folder")
}

private func playbookLineChecks() {
    var book = Playbook()
    book = NotesPage.adding(" Round once. ", to: "always", in: book)
    expectEqual(book.habits["always"], "Round once.", "playbook: a first line")
    book = NotesPage.adding("Ask before\na migration.", to: "always", in: NotesPage.adding("Round once.", to: "always", in: book))
    expectEqual(book.habits["always"], "Round once.\nAsk before a migration.", "playbook: under what's there, and never twice")
    book.habits["other"] = "One.\n\nTwo."
    expectEqual(NotesPage.adding("Three.", to: "other", in: book).habits["other"], "One.\n\nTwo.\nThree.", "playbook: blank lines stay")
    book.habits["never"] = "- Push on Fridays\n- Guess\n"
    book = NotesPage.adding("Force-push", to: "never", in: NotesPage.adding("Guess", to: "never", in: book))
    expectEqual(book.habits["never"], "- Push on Fridays\n- Guess\n- Force-push", "playbook: as a list, where it is one")
    check(NotesPage.adding("  ", to: "design", in: book) == book, "playbook: an empty line adds nothing")
    func note(_ about: String) -> Note { Note(name: "n", about: about, kind: "user", text: "", savedBy: nil, file: URL(fileURLWithPath: "/made/up/n.md"), changed: .now) }
    check(NotesPage.isIn(book, note("Guess")) && !NotesPage.isIn(book, note("Guess twice")), "playbook: it's known which are in it")
}

private func notesWordsChecks() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    // 2026-12-24 12:00 UTC.
    let now = Date(timeIntervalSince1970: 1_798_113_600)
    func changed(_ hours: Double) -> String? { NotesPage.changed(now.addingTimeInterval(-hours * 3600), now: now, calendar: calendar) }

    expectEqual([NotesPage.count(0), NotesPage.count(1), NotesPage.count(44)], ["No notes", "1 note", "44 notes"], "notes words: how many")
    expectEqual([changed(1), changed(-5), changed(13), changed(72)], ["changed today", "changed today", "changed yesterday", "changed 3 days ago"], "notes words: days are by the calendar")
    expectEqual([changed(24 * 40), changed(24 * 400)], ["changed on 14 November", "changed on 19 November 2025"], "notes words: long ago is a date, with the year when it isn't this one")
    expectEqual(NotesPage.changed(nil, now: now, calendar: calendar), nil, "notes words: nothing to say without a date")

    func folder(_ notes: [String], _ place: ClaudeNotes.Place = .general) -> ClaudeNotes.Folder {
        ClaudeNotes.Folder(name: "-x", folder: URL(fileURLWithPath: "/made/up"), place: place, isHere: true, files: notes + ["MEMORY.md"])
    }
    func row(_ title: String, _ state: NotesRow.State, sources: [ClaudeNotes.Folder] = [], problem: String? = nil) -> NotesRow {
        NotesRow(id: title, title: title, state: state, count: 0, changed: nil, sources: sources, problem: problem)
    }
    let one = [folder(["a.md"])], two = [folder(["a.md", "b.md"])]
    let shop = row("work/shop", .withClaude("work/shop"), sources: two)
    let kept = row("personal/till", .kept("till"), sources: one)
    let general = row("General", .withClaude(""), sources: one)
    let broken = row("work/menu", .withClaude("work/menu"), sources: one, problem: "Its settings file is in git.")
    let gone = row("old-shop", .moved(suggestion: "work/shop"), sources: one)

    expectEqual([shop, kept, general].map { NotesPage.place($0.state) }, ["With Claude", "Kept here", "With Claude"], "notes words: where they are")
    expectEqual(NotesPage.name(shop).name + "|" + (NotesPage.name(shop).folder ?? ""), "shop|work", "notes words: a project is called by its folder, with the main folder after")
    expectEqual(NotesPage.name(general).folder, nil, "notes words: General has no main folder")
    expectEqual(NotesPage.name(row("menu", .withClaude("menu"))).name, "menu", "notes words: nor does a project that is one")
    expectEqual(NotesPage.name(gone).name, "old-shop", "notes words: an old place is called what it was")

    expectEqual([NotesPage.project(of: shop), NotesPage.project(of: kept), NotesPage.project(of: general)], ["work/shop", "personal/till", ""], "notes words: each row's project")
    expectEqual([NotesPage.project(of: gone), NotesPage.project(of: gone, picked: "personal/till")], ["work/shop", "personal/till"], "notes words: a moved one starts at the suggestion")
    expectEqual(NotesPage.project(of: row("old-shop", .moved(suggestion: ""))), nil, "notes words: without one there's no project yet")
    expectEqual([NotesPage.goesTo(nil), NotesPage.goesTo("work/shop")], ["goes to: choose…", "goes to: work/shop"], "notes words: where a moved one goes")

    check(NotesPage.canMove(shop) && NotesPage.canMove(kept) && NotesPage.canMove(general) && NotesPage.canMove(gone), "notes words: what's still with Claude can move")
    check(!NotesPage.canMove(broken) && !NotesPage.canMove(row("work/shop", .kept("shop"))) && !NotesPage.canMove(row("~/x", .outside, sources: one)), "notes words: not with a problem, with nothing waiting, or from outside")
    expectEqual(NotesPage.moveAll([shop, kept, general, broken, gone]).map(\.title), ["work/shop", "personal/till"], "notes words: Move All takes projects of their own only")
    expectEqual([NotesPage.waiting(kept), NotesPage.waiting(shop), NotesPage.waiting(row("a", .kept("a")))], ["1 more with Claude", nil, nil], "notes words: a kept one says what's still with Claude")

    expectEqual(NotesPage.index(lines: 160), "index 160 of 200 lines", "notes words: how long the index is")
    var long = kept
    long.indexLines = 170
    expectEqual(NotesPage.indexWarning(long), nil, "notes words: no warning unless it's near")
    long.isIndexNearLimit = true
    expectEqual(NotesPage.indexWarning(long), "Claude loads the first 200 lines", "notes words: near by lines")
    long.indexLines = 40
    expectEqual(NotesPage.indexWarning(long), "Claude loads the first 25 KB", "notes words: near by size")

    expectEqual(NotesPage.unlisted(1), "1 note has no line in the index, so Claude doesn't know of it", "notes words: one unlisted note")
    expectEqual(NotesPage.unlisted(2), "2 notes have no line in the index, so Claude doesn't know of them", "notes words: two")
    expectEqual(NotesPage.broken([]), nil, "notes words: no broken lines, nothing to say")
    expectEqual(NotesPage.broken(["work/shop"]), "Claude can't find the notes of shop, because its settings lead somewhere else", "notes words: one broken line")
    expectEqual(NotesPage.broken(["work/shop", "personal/till", ""]), "Claude can't find the notes of shop, till and General, because their settings lead somewhere else", "notes words: several")
    expectEqual(NotesPage.broken(["work/till", "personal/till"]), "Claude can't find the notes of work/till and personal/till, because their settings lead somewhere else", "notes words: two of a name keep their folders")
    expectEqual([NotesPage.staying(1), NotesPage.staying(3)], ["1 folder stays with Claude", "3 folders stay with Claude"], "notes words: those that stay")
    expectEqual([NotesPage.why("~/elsewhere"), NotesPage.why("-Volumes-disk-shop"), NotesPage.why("work")], ["Outside your projects folder", "Outside your projects folder", "A folder of projects, not a project"], "notes words: why it stays")

    func note(_ kind: String, about: String = "", savedBy: String? = nil) -> Note {
        Note(name: "rounding", about: about, kind: kind, text: "", savedBy: savedBy, file: URL(fileURLWithPath: "/made/up/rounding.md"), changed: now)
    }
    expectEqual(NotesPage.marks(note("feedback", savedBy: "Codex"), isNew: true), ["New", "by Codex", "About you"], "notes words: a note's marks")
    expectEqual(NotesPage.marks(note("project"), isNew: false), [], "notes words: and none")
    expectEqual([NotesPage.playbookLine(note("user", about: "Round\nonce ")), NotesPage.playbookLine(note("user"))], ["Round once", "rounding"], "notes words: the line offered for the Playbook is one line")
    expectEqual([NotesPage.new(0), NotesPage.new(2)], [nil, "2 new"], "notes words: how many are new")

    // What each button says before it does anything.
    let move = NotesPage.askMove(shop, to: "work/shop")
    check(move.hasPrefix("2 notes are copied to Graphitree's folder and compared") && move.contains(".claude/settings.local.json") && move.hasSuffix("Claude's own copies stay until you remove them."), "notes words: moving says what happens: \(move)")
    check(NotesPage.askMove(general, to: "").contains("your home folder and your projects folder"), "notes words: General's line goes in two folders")
    check(NotesPage.askMove(gone, to: "work/shop").hasPrefix("1 note is copied") && NotesPage.askMove(gone, to: "work/shop").contains("with work/shop's"), "notes words: a moved one says where it joins")
    check(!NotesPage.askMove(kept, to: "personal/till").contains("settings"), "notes words: one that's kept has its line already")
    check(NotesPage.askMove(row("a", .withClaude("a"), sources: [folder([])]), to: "a").hasPrefix("The index is copied"), "notes words: an index on its own")
    let all = NotesPage.askMoveAll([shop, kept, general])
    check(all.hasPrefix("The notes of shop and till are copied") && all.hasSuffix("General moves with its own button."), "notes words: Move All names them: \(all)")
    check(!NotesPage.askMoveAll([shop]).contains("General"), "notes words: and says nothing of General when it has none")
    check(NotesPage.askMoveAll([shop]).contains("one line in the repo's") && all.contains("one line in each repo's"), "notes words: one repo isn't each repo")
    check(NotesPage.askMoveAll((1...6).map { row("work/shop-\($0)", .withClaude("work/shop-\($0)"), sources: one) }).hasPrefix("The notes of 6 projects are copied"), "notes words: many are counted")
    check(NotesPage.askPutBack(kept).contains("copied back to Claude's folder") && NotesPage.askPutBack(kept).contains("comes out of"), "notes words: putting back")
    check(NotesPage.askPutBack(row("General", .kept("general"))).contains("your home folder and your projects folder"), "notes words: General's line comes out of both")
    check(NotesPage.askPutBack(kept).hasSuffix("The copies kept here go to the Trash."), "notes words: and what was kept here goes to the Trash")
    check(NotesPage.askRemoveCopies(kept).contains("go to the Trash"), "notes words: old copies go to the Trash")
    let groups = NotesPage.groups([shop, kept, gone, row("~/x", .outside), general])
    expectEqual([groups.projects.map(\.title), groups.moved.map(\.title), groups.staying.map(\.title)], [["work/shop", "personal/till", "General"], ["old-shop"], ["~/x"]], "notes words: the three lists")
    expectEqual([NotesPage.goesIn(nil), NotesPage.goesIn("Never do")], ["goes in: choose…", "goes in: Never do"], "notes words: which part of the Playbook")
    expectEqual(NotesPage.oneLine("  Round once.\n\nNever twice. "), "Round once. Never twice.", "notes words: what's typed becomes one line")
    expectEqual(NotesPage.askDelete(note("project")), "“rounding” goes to the Trash, and its line comes out of the index.", "notes words: deleting a note")
}
