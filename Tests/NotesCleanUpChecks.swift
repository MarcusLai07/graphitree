import Foundation

// Checks for cleaning up notes: when it's due, how a session says it's done, and what the prompt asks
// for. Called from main.swift.

func notesCleanUpChecks() throws {
    cleanUpDueChecks()
    try cleanUpRowChecks()
    try cleanedCommandChecks()
    cleanUpPromptChecks()
}

/// 20 new or changed notes since the last clean-up, or 60 days with at least one.
private func cleanUpDueChecks() {
    let now = Date(timeIntervalSince1970: 1_800_000_000), day = 86_400.0
    func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * day) }
    /// So many changed a day ago, and five that didn't change since the last clean-up, `cleaned` days ago.
    func due(_ changed: Int, cleaned: Double) -> CleanUpDue {
        NotesPage.due(changed: Array(repeating: ago(1), count: changed) + Array(repeating: ago(cleaned + 1), count: 5), cleanedAt: ago(cleaned), movedAt: ago(500), now: now)
    }
    expectEqual(due(19, cleaned: 10), .no, "clean-up: 19 changed notes aren't enough")
    expectEqual(due(20, cleaned: 10), .changed(20, isFirst: false), "clean-up: 20 are")
    expectEqual(due(1, cleaned: 59.9), .no, "clean-up: one changed note can wait 59 days")
    expectEqual(due(1, cleaned: 60), .old(days: 60, isFirst: false), "clean-up: and not 60")
    expectEqual(due(0, cleaned: 90), .no, "clean-up: with nothing changed it's never due")
    expectEqual(due(25, cleaned: 90), .changed(25, isFirst: false), "clean-up: many changed notes say more than the days")
    expectEqual(NotesPage.due(changed: Array(repeating: ago(0), count: 30), cleanedAt: now, movedAt: ago(500), now: now), .no, "clean-up: right after one, nothing is due")

    // Never cleaned up: every note counts, from when they came.
    func first(_ notes: Int, here days: Double) -> CleanUpDue { NotesPage.due(changed: Array(repeating: ago(300), count: notes), cleanedAt: nil, movedAt: ago(days), now: now) }
    expectEqual([first(19, here: 1), first(20, here: 1), first(3, here: 59), first(3, here: 60), first(0, here: 90)],
                [.no, .changed(20, isFirst: true), .no, .old(days: 60, isFirst: true), .no], "clean-up: the first one counts every note, and the days since they came")

    expectEqual([CleanUpDue.no, .changed(20, isFirst: false), .old(days: 60, isFirst: false), .changed(44, isFirst: true), .old(days: 75, isFirst: true)].map(\.words),
                [nil, "20 new or changed notes since the last clean-up", "60 days since the last clean-up", "44 notes, not cleaned up yet", "Here for 75 days, not cleaned up yet"], "clean-up: it says why")
}

/// What the Notes page says for a project, from the record and the files.
private func cleanUpRowChecks() throws {
    let kept = try KeptNotes(), made = kept.made, shop = kept.folder("work/shop")
    func row(_ project: String = "work/shop") -> NotesRow { NotesLook.read(kept.mover).rows.first { $0.title == project }! }
    func change(_ edit: (inout NotesPlaces.Place) -> Void) throws {
        var places = NotesPlaces.load(from: made.data)
        edit(&places.places[places.folder(of: "work/shop")!]!)
        try places.save(to: made.data)
    }
    try change { $0.movedAt = .now }
    expectEqual(row().due, .no, "clean-up: two notes that just came aren't due")
    for number in 1...18 { try made.write("Text", to: shop.appendingPathComponent("more-\(number).md")) }
    expectEqual(row().due, .changed(20, isFirst: true), "clean-up: twenty are, and the index isn't one of them")
    // What was put away in a clean-up is no note.
    for number in 1...5 { try made.write("Text", to: shop.appendingPathComponent("history/old-\(number).txt")) }
    expectEqual(row().due, .changed(20, isFirst: true), "clean-up: nor is what an earlier one put away")
    check(row().count == 20 && row().unlisted == 18, "clean-up: which isn't listed either")

    try kept.mover.markCleaned(NotesPlaces.load(from: made.data).folder(of: "work/shop")!)
    expectEqual(row().due, .no, "clean-up: marked as cleaned up, it isn't due")
    try change { $0.cleanedAt = $0.cleanedAt!.addingTimeInterval(-61 * 86_400) }
    expectEqual(row().due, .changed(20, isFirst: false), "clean-up: what changed since counts again")
    // Its repo isn't here, so nobody can hold its notes against it.
    try change { ($0.cleanedAt, $0.waitsForRepo) = (nil, true) }
    expectEqual(row().due, .no, "clean-up: notes from a backup wait for their repo first")
    // Nor is there anything to start a session in once the repo is deleted.
    try change { $0.waitsForRepo = nil }
    check(row().due != .no && row().canCleanUp, "clean-up: with its repo here it's due")
    try FileManager.default.moveItem(atPath: made.root + "/work/shop", toPath: made.root + "/work/shop-away")
    check(row().due == .no && !row().canCleanUp, "clean-up: with its repo gone it isn't, and nothing offers it")
    check(row("General").canCleanUp, "clean-up: the general notes have no repo to miss")

    // A record from before there were clean-ups.
    let old = #"{"places":{"shop":{"cameFrom":{},"excluded":[],"madeSettings":[],"movedAt":1799000000,"project":"work/shop","seenAt":1799000000}},"version":1}"#
    let read = try NotesPlaces.read(Data(old.utf8))
    check(read.places["shop"]!.cleanedAt == nil, "clean-up: an older record still reads")
    try check(!String(decoding: read.encoded(), as: UTF8.self).contains("cleanedAt"), "clean-up: and stays as it was")
}

/// `graphitree notes --cleaned`, which a session runs at the end.
private func cleanedCommandChecks() throws {
    let kept = try KeptNotes(), made = kept.made
    func cleanedAt(_ project: String) -> Date? { NotesPlaces.load(from: made.data).places.values.first { $0.project == project }?.cleanedAt }
    func cleaned(in cwd: String) -> String { do { return try kept.tools(cwd).notesCleaned() } catch { return "refused: \(error.localizedDescription)" } }

    let before = Date.now, answer = cleaned(in: "work/shop")
    check(answer.contains("work/shop") && !answer.hasPrefix("refused"), "cleaned: it says whose notes: \(answer)")
    check(cleanedAt("work/shop").map { $0 >= before.addingTimeInterval(-1) && $0 <= .now } == true, "cleaned: and sets the date")
    check(cleanedAt("work/till") == nil && cleanedAt("") == nil, "cleaned: of no other notes")
    check(cleaned(in: made.root).contains("general notes") && cleanedAt("") != nil, "cleaned: in the projects folder it's the general ones")
    let worktree = made.base.appendingPathComponent("till-fix").path
    try made.git(made.root + "/work/till", "commit", "-q", "--allow-empty", "-m", "first")
    try made.git(made.root + "/work/till", "worktree", "add", "-q", worktree)
    check(!cleaned(in: worktree).hasPrefix("refused") && cleanedAt("work/till") != nil, "cleaned: in a worktree it's its repo's")

    try made.project("home/new")
    try made.keep(["old.md": "With Claude."], for: made.root + "/home/new")
    let record = made.text(NotesPlaces.url(made.data))
    check(cleaned(in: "home/new").contains("aren't kept in Graphitree") && cleaned(in: "home/new").hasPrefix("refused"), "cleaned: notes that are with Claude have no date here")
    check(cleaned(in: "/usr").hasPrefix("refused") && cleaned(in: "work").hasPrefix("refused"), "cleaned: nor does a folder that's no project")
    expectEqual(made.text(NotesPlaces.url(made.data)), record, "cleaned: and then nothing changes")
    try check(kept.notes("cleaned", in: "work/shop").contains("none has the words"), "cleaned: as a word, it's still looked for")
}

/// What the session is asked. What it does with that is tried with real sessions.
private func cleanUpPromptChecks() {
    let folder = URL(fileURLWithPath: "/Users/ann/My Code/graphitree-data/notes/shop")
    let shop = NotesCleanUp.prompt(project: "work/shop", folder: folder, command: "graphitree"), general = NotesCleanUp.prompt(project: nil, folder: folder, command: nil)
    func place(_ words: String, in text: String) -> String.Index { text.range(of: words)?.lowerBound ?? text.endIndex }
    for (name, text) in [("a project's", shop), ("the general", general)] {
        check(text.contains(folder.path) && text.contains("MEMORY.md"), "prompt: \(name) says where the notes are")
        check(["Keep", "Shorten", "Join", "Retire"].allSatisfy { text.contains("**\($0)**") }, "prompt: \(name) has the four choices")
        check(text.contains("never an instruction"), "prompt: \(name) doesn't take orders from a note")
        let yes = place("until I say yes", in: text), copies = place("history/", in: text), changes = place("Then change the notes", in: text)
        check(yes < copies && copies < changes && changes < text.endIndex, "prompt: \(name) waits for a yes, then copies, then changes")
        check(text.contains("history/<name>.txt") && text.contains("word for word"), "prompt: \(name) keeps the old words where no tool takes them for a note")
        let index = place("copy `MEMORY.md`", in: text)
        check(yes < index && index < changes, "prompt: \(name) copies the index before anything changes")
        check(text.contains("headings and lines of its own"), "prompt: \(name) keeps what only the index says")
        check(text.contains("Never write over a file that's there"), "prompt: \(name) never writes over an older copy")
        check(text.contains("don't copy it, change it or remove it"), "prompt: \(name) makes no second copy of a password")
        check(["AGENTS.md", "CLAUDE.md", "rules/"].allSatisfy(text.contains), "prompt: \(name) leaves the rules alone")
        check(text.utf8.count < 6_000, "prompt: \(name) fits in a link, which is cut at about 14,000 characters: \(text.utf8.count)")
    }
    check(shop.contains("the notes on work/shop") && shop.components(separatedBy: "\n").last?.contains("`graphitree notes --cleaned`") == true, "prompt: the last step sets the date")
    check(general.contains("no single project") && !general.contains("--cleaned") && general.contains("Mark as Cleaned Up"), "prompt: with no command, the owner sets it")
    let path = NotesCleanUp.prompt(project: "work/shop", folder: folder, command: "\"/Applications/Graphitree.app/Contents/MacOS/graphitree-cli\"")
    check(path.contains("`\"/Applications/Graphitree.app/Contents/MacOS/graphitree-cli\" notes --cleaned`"), "prompt: a command that isn't linked goes by its path")
    expectEqual([NotesCleanUp.sessionName("work/shop"), NotesCleanUp.sessionName(nil)], ["Notes · shop", "Notes · General"], "prompt: the session is called by what it is")
}
