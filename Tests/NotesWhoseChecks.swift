import Foundation

// Checks for whose notes are whose once repos were moved, renamed, copied, deleted and replaced: some
// stories, then random ones held against the rule. Called from main.swift.

private extension MadeUpMove {
    /// Two main folders, each in a graph with a backup that has their notes ticked.
    static func world() throws -> MadeUpMove {
        let move = try MadeUpMove(), folders = [("work", FolderPurpose.work), ("personal", .personal)]
        for (name, _) in folders { try FileManager.default.createDirectory(atPath: move.at(name), withIntermediateDirectories: true) }
        try FolderFile.save(FolderMap(folders: folders.map { FolderLabel(path: $0.0, purpose: $0.1, holdsProjects: true) }), to: move.made.data)
        try GraphPlans.save(folders.map { name, _ in GraphPlan(id: name, name: name, areaIDs: [name], backup: BackupPlan(destination: .local, notesFrom: [name]), isHome: name == "personal") }, to: move.made.data)
        try NotesPlaces().save(to: move.made.data)
        return move
    }

    func at(_ project: String) -> String { made.root + "/" + project }
    func claude(_ project: String, _ file: String) -> URL { made.claude(at(project)).appendingPathComponent(file) }
    /// As in Finder, which tells nobody.
    func drag(_ project: String, to new: String) throws { try FileManager.default.moveItem(atPath: at(project), toPath: at(new)) }
    func delete(_ project: String) throws { try FileManager.default.removeItem(atPath: at(project)) }

    /// A project with a note, kept in Graphitree. Gives back the note's words.
    @discardableResult
    func keep(_ project: String, _ words: String = "On Fridays.") throws -> String {
        try made.project(project)
        try made.keep(["deploy.md": words], for: at(project))
        _ = try mover.move(from(at(project)), to: project)
        return words
    }

    func say(in project: String, all: Bool = false) throws -> String {
        let mover = mover
        return try GraphitreeTools(source: GraphSource(outDirectory: made.data), cwd: at(project), program: { nil }, locks: mover.locks, mover: { _ in mover }).notes(nil, all: all)
    }

    func backup(_ graph: String) throws -> (notes: [String], text: String, leftOut: [String]) {
        let bundle = try BackupContents.build(graphID: graph, arrangement: BackupJob.arrangement(outDirectory: made.data), outDirectory: made.data)
        let notes = bundle.files.filter { $0.key.hasPrefix("notes/") }
        return (notes.keys.filter { $0.hasSuffix(".md") }.sorted(), notes.values.map { String(decoding: $0, as: UTF8.self) }.joined(), bundle.notesLeftOut)
    }

    var rows: [NotesRow] { NotesLook.read(mover).rows }
    var unclaimed: [NotesRow] { rows.filter { if case .unclaimed = $0.state { true } else { false } } }
    func now(_ place: String) -> NotesPlaces.Place? { NotesPlaces.current(in: made.data, root: made.root).places[place] }
    func save(_ project: String) throws -> URL { try mover.save(NoteDraft(name: "since", about: "Since", kind: "project", by: "Codex", text: "Text"), for: project, replacing: false) }
}

func notesOwnerChecks() throws {
    try notesReplacedChecks()
    try notesFollowingChecks()
    try notesPutBackWhereItIsChecks()
    try notesDuringAMoveChecks()
    try notesUnlistedChecks()
    try notesReturningChecks()
    try notesJoiningChecks()
    try notesLinkAndStrayChecks()
    // While changing the rule, longer ones, such as NOTES_STORIES="100 200 30": from, up to, and how many steps.
    let asked = (ProcessInfo.processInfo.environment["NOTES_STORIES"] ?? "").split(separator: " ").compactMap { UInt64($0) }
    try notesRandomChecks(seeds: asked.count == 3 ? asked[0]..<asked[1] : 0..<48, steps: asked.count == 3 ? Int(asked[2]) : 16)
}

/// A repo leaves for another main folder, and a new one starts in its place.
private func notesReplacedChecks() throws {
    let move = try MadeUpMove.world(), manager = FileManager.default
    let words = try move.keep("work/shop")
    let before = try (move.say(in: "work/shop"), move.backup("work"))
    check(before.0.contains(words) && before.1.notes.contains("notes/shop/deploy.md"), "replaced: to begin with, its sessions and its backup have the notes")
    try move.drag("work/shop", to: "personal/shop")
    try move.made.project("work/shop")

    // Nothing has looked and saved yet, and reading alone knows.
    for project in ["work/shop", "personal/shop"] {
        try check(!move.say(in: project).contains(words), "replaced: no session in \(project) is given them")
        check((try? move.save(project)) == nil, "replaced: nor can one save to them")
    }
    try check(move.say(in: "personal/shop").contains("were another project's") && move.say(in: "work/shop").contains("aren't kept"), "replaced: and it's told why")
    for graph in ["work", "personal"] {
        let backup = try move.backup(graph)
        check(backup.notes.isEmpty && !backup.text.contains(words), "replaced: \(graph)'s backup has none of them")
        expectEqual(backup.leftOut.contains { $0.hasPrefix("shop: ") }, graph == "work", "replaced: and the one they were in says so")
    }
    expectEqual(move.unclaimed.map(\.state), [.unclaimed("shop", suggestion: "personal/shop")], "replaced: the page asks whose they are")
    let asked = move.unclaimed[0]
    check(NotesPage.whyUnclaimed(asked).hasPrefix("The settings of personal/shop lead to these notes now.") && NotesPage.askGive(asked, to: "personal/shop").contains("the rest of personal's")
          && !NotesPage.askGive(asked, to: "personal/shop").contains("come out") && NotesPage.askGive(asked, to: "work/shop").contains("come out of the personal settings file of shop"), "replaced: with why, and what an answer does")
    try move.keep("personal/kiln", "Fire it slowly.")
    try check(!move.say(in: "personal/kiln", all: true).contains("shop"), "replaced: a question about every project leaves them out")

    // The new one's notes stay the new one's, wherever it goes.
    try move.later("The new shop's.", move.claude("work/shop", "new.md"))
    expectEqual(move.mover.bringLateNotes().brought, 0, "replaced: the new repo's notes aren't taken")
    try move.mover.give("shop", to: "personal/shop")
    try check(move.say(in: "personal/shop").contains(words) && !move.say(in: "work/shop").contains(words), "replaced: once the owner says whose, that project has them")
    try check(move.backup("personal").notes.contains("notes/shop/deploy.md") && move.backup("work").notes.isEmpty, "replaced: and only its backup")
    for step in ["", "work/store"] {
        if !step.isEmpty { try move.drag("work/shop", to: step) }
        expectEqual(move.mover.bringLateNotes().brought, 0, "replaced: nor taken later\(step.isEmpty ? "" : ", when the new one has gone too")")
        try move.mover.removeOldCopies("shop")
        check(move.made.text(move.claude("work/shop", "new.md")) != nil && !manager.fileExists(atPath: move.kept("shop/new.md").path), "replaced: and they stay with Claude")
    }

    // A repo with notes of its own takes the place of one that's gone.
    let till = try move.keep("work/till", "Cash only."), menu = try move.keep("work/menu", "Lunch at noon.")
    try move.delete("work/till")
    try move.drag("work/menu", to: "work/till")
    try check(move.say(in: "work/till").contains(menu) && !move.say(in: "work/till").contains(till), "replaced: a repo that brings its own notes has only those")
    expectEqual(move.unclaimed.map(\.title), ["work/till"], "replaced: and the gone one's are asked about")

    // Moved in Graphitree onto the place of one that's gone, with a repo of the name that was once made up for it.
    let cafe = try move.keep("work/cafe", "Beans first.")
    try move.made.project("work/cafe-old")
    try move.made.project("work/bar")
    try move.delete("work/cafe")
    _ = try FolderMoves.perform(.rename("work/bar", to: "cafe"), root: move.made.root, outDirectory: move.made.data, arrangement: nil, notes: move.mover)
    for project in ["work/cafe", "work/cafe-old"] { try check(!move.say(in: project).contains(cafe), "replaced: \(project) isn't given the gone one's") }
    expectEqual(move.now("cafe")?.was, "work/cafe", "replaced: they're nobody's")
}

/// What follows by itself, and what a copy has.
private func notesFollowingChecks() throws {
    let move = try MadeUpMove.world(), words = try move.keep("work/Store")
    try move.drag("work/Store", to: "work/store.tmp")
    try move.drag("work/store.tmp", to: "work/STORE")
    try check(move.say(in: "work/STORE").contains(words), "follow: a rename that only changes capitals")
    expectEqual(move.mover.bringLateNotes().problems, [], "follow: without a problem")
    expectEqual(move.places["Store"]?.project, "work/STORE", "follow: and the record has the new name")

    // What Claude saved right before a move in Graphitree comes along.
    try move.later("Just now.", move.claude("work/Store", "late.md"))
    try move.later("At its own place.", move.claude("work/STORE", "late.md"))
    _ = try FolderMoves.perform(MoveRequest(item: "work/STORE", newParent: "personal"), root: move.made.root, outDirectory: move.made.data, arrangement: nil, notes: move.mover)
    expectEqual(move.places["Store"]?.project, "personal/STORE", "follow: moved in Graphitree, also to another main folder")
    // Something else looked between the move and its record.
    try move.drag("personal/STORE", to: "work/shop")
    _ = move.mover.bringLateNotes()
    try move.drag("work/shop", to: "personal/shop")
    try move.drag("personal/shop", to: "work/kiosk")
    expectEqual(move.now("Store")?.was, "personal/STORE", "follow: until then it's nobody's")
    expectEqual(try move.mover.followMove(from: "personal/STORE", to: "work/kiosk"), 1, "follow: and the record of the move settles it")
    expectEqual(move.places["Store"]?.project, "work/kiosk", "follow: where the repo is")

    // A copy.
    try FileManager.default.copyItem(atPath: move.at("work/kiosk"), toPath: move.at("personal/kiosk"))
    let row = move.rows.first { $0.title == "work/kiosk" }
    expectEqual(row?.holders, ["personal/kiosk"], "copy: the page names it")
    check(row.map { NotesPage.copy($0.holders[0]) }?.contains("personal/kiosk has the same settings") == true, "copy: in words, without saying which of the two is the copy")
    try move.mover.takeLine(outOf: "work/kiosk", to: "Store")
    check(NotesSetting.notesFolder(in: move.at("work/kiosk")) != nil, "copy: the project's own line stays")
    try move.mover.takeLine(outOf: "personal/kiosk", to: "Store")
    check(NotesSetting.notesFolder(in: move.at("personal/kiosk")) == nil && move.rows.first { $0.title == "work/kiosk" }?.holders == [], "copy: its line can go")
    try move.made.write("{\"autoMemoryDirectory\": \"~/elsewhere\"}", to: URL(fileURLWithPath: move.at("personal/kiosk") + "/.claude/settings.local.json"))
    expectEqual(NotesSetting.notesFolder(in: move.at("personal/kiosk")), NSHomeDirectory() + "/elsewhere", "setting: a path from ~ is read as Claude reads it")
}

private func notesPutBackWhereItIsChecks() throws {
    let move = try MadeUpMove.world(), words = try move.keep("work/shop")
    // Claude knows the new place already, from a repo that was there before. It goes by the true path.
    let there = FolderMoves.realPath(move.made.root) + "/personal/shop"
    try move.made.keep(["deploy.md": "Another's.", "own.md": "Its own."], for: there)
    try move.drag("work/shop", to: "personal/shop")
    try move.mover.putBack("shop")
    let texts = move.made.contents(move.made.claude(there)).values.map { String(decoding: $0, as: UTF8.self) }.joined()
    check([words, "Another's.", "Its own."].allSatisfy(texts.contains), "put back: beside what Claude has there")
    expectEqual(NotesIndex.read(in: move.made.claude(there)).notes.sorted(), ["deploy-2.md", "deploy.md", "own.md"], "put back: with a line for each")
    check(NotesSetting.notesFolder(in: move.at("personal/shop")) == nil && move.places.isEmpty, "put back: and the line is out where the repo is")

    // With another repo in its place and nobody who has the line, Claude would look in the other one's.
    try move.keep("work/till")
    try move.drag("work/till", to: "personal/till")
    try move.made.project("work/till")
    _ = move.mover.bringLateNotes()
    try move.delete("personal/till")
    check((try? move.mover.putBack("till")) == nil && move.places["till"] != nil, "put back: never into another repo's")
}

/// Claude saves in the kept folder while others join it.
private func notesDuringAMoveChecks() throws {
    let move = try MadeUpMove.world(), manager = FileManager.default
    try move.keep("work/shop")
    let old = move.at("older/shop"), kept = move.kept("shop"), partial = move.kept("shop.partial")
    try move.made.keep(Dictionary(uniqueKeysWithValues: (0..<250).map { ("n\($0).md", "Note \($0).") }), for: old)
    let done = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        while !manager.fileExists(atPath: partial.appendingPathComponent("n0.md").path) { usleep(200) }
        for (file, text) in [("during.md", "Said during it."), ("deploy.md", "Changed during it."), ("MEMORY.md", "- [deploy](deploy.md) — changed\n- [during](during.md) — during it\n")] {
            // Between the two renames the folder isn't there.
            while (try? Data(text.utf8).write(to: kept.appendingPathComponent(file))) == nil { usleep(200) }
        }
        done.signal()
    }
    _ = try move.mover.move(move.from(old), to: "work/shop")
    done.wait()
    expectEqual(move.made.text(move.kept("shop/during.md")), "Said during it.", "during: a note that Claude saved meanwhile is kept")
    expectEqual(move.made.text(move.kept("shop/deploy.md")), "Changed during it.", "during: and one that it changed")
    expectEqual(NotesIndex.read(in: kept).notes.count, 252, "during: each with its line")
}

/// A repo can go where Graphitree looks for no projects. Its line still says whose the notes are.
private func notesUnlistedChecks() throws {
    let move = try MadeUpMove.world(), manager = FileManager.default
    for (number, new) in ["clientb/shop", "work/archive/shop", "work/archive/2023/shop"].enumerated() {
        let old = "work/shop\(number)", place = "shop\(number)", words = try move.keep(old, "Words \(number).")
        try manager.createDirectory(atPath: (move.at(new) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try move.drag(old, to: new)
        try move.made.project(old)
        try check(!move.say(in: old).contains(words) && (try? move.save(old)) == nil, "unlisted: with a repo in \(new), the next one at its old place isn't given its notes")
        try move.later("The new one's.", move.claude(old, "new.md"))
        expectEqual(move.mover.bringLateNotes().brought, 0, "unlisted: nor are that one's taken")
        try check(!move.backup("work").text.contains(words), "unlisted: and no backup has them")
        let row = move.unclaimed.first { $0.title == old }
        check(row?.holders == [new] && row?.state == .unclaimed(place, suggestion: ""), "unlisted: the page asks, and can't suggest \(new): \(String(describing: row))")
        check(row.map { NotesPage.whyUnclaimed($0) }?.contains("\(new) isn't one of your projects in Graphitree") == true, "unlisted: it says why not")
        if number == 0 {
            var map = FolderFile.load(from: move.made.data)!
            map.folders.append(FolderLabel(path: "clientb", purpose: .client, holdsProjects: true))
            try FolderFile.save(map, to: move.made.data)
            expectEqual(move.unclaimed.first { $0.title == old }?.state, .unclaimed(place, suggestion: new), "unlisted: with a label on its folder it can be picked")
            try move.mover.give(place, to: new)
            try check(move.say(in: new).contains(words), "unlisted: and has them then")
        } else {
            try move.mover.putBack(place)
            check(move.made.text(move.made.claude(FolderMoves.realPath(move.at(new))).appendingPathComponent("deploy.md"))?.contains(words) == true && NotesSetting.notesFolder(in: move.at(new)) == nil, "unlisted: Put Back finds the repo where it is")
        }
    }

    // Every line leads to the old path once the projects folder has another name.
    let renamed = try MadeUpMove.world()
    for project in ["work/till", "work/menu"] { try renamed.keep(project) }
    try renamed.drag("work/till", to: "personal/till")
    try renamed.made.project("work/till")
    let root = renamed.made.home + "/Projects", data = URL(fileURLWithPath: root).appendingPathComponent(renamed.made.data.lastPathComponent, isDirectory: true)
    try manager.moveItem(atPath: renamed.made.root, toPath: root)
    let now = NotesPlaces.current(in: data, root: root)
    expectEqual(now.places["till"]?.was, "work/till", "renamed: a line that leads to where the notes were still says whose they are")
    expectEqual(now.places["menu"]?.project, "work/menu", "renamed: and the others keep theirs")

    // Only the capitals change, but Arrange had put the old name with work.
    let kiln = try MadeUpMove.world()
    var map = FolderFile.load(from: kiln.made.data)!
    map.placement["personal/Kiln"] = .area("work")
    try FolderFile.save(map, to: kiln.made.data)
    let fire = try kiln.keep("personal/Kiln", "Fire it slowly.")
    try check(kiln.backup("work").text.contains(fire) && !kiln.backup("personal").text.contains(fire), "capitals: to begin with they're in work's backup")
    try kiln.drag("personal/Kiln", to: "personal/tmp")
    try kiln.drag("personal/tmp", to: "personal/kiln")
    try check(!kiln.backup("personal").text.contains(fire), "capitals: a new name that Arrange doesn't know takes them to no other backup")
    expectEqual(kiln.now("Kiln")?.was, "personal/Kiln", "capitals: the page asks")
}

/// Another repo used a path while its first one was away. What Claude saved there is that one's.
private func notesReturningChecks() throws {
    for way in ["moved back", "undone", "dragged back"] {
        let move = try MadeUpMove.world(), log = move.made.data
        try move.keep("work/shop")
        func carry(_ project: String, to main: String) throws {
            _ = try FolderMoves.perform(MoveRequest(item: project, newParent: main), root: move.made.root, outDirectory: log, arrangement: nil, notes: move.mover)
        }
        if way == "dragged back" { try move.drag("work/shop", to: "personal/shop") } else { try carry("work/shop", to: "personal") }
        try move.made.project("work/shop")
        let theirs = move.claude("work/shop", "b.md")
        try move.later("Another repo's.", theirs)
        expectEqual(move.mover.bringLateNotes().brought, 0, "returning, \(way): to begin with, another repo's note stays its own")
        try move.drag("work/shop", to: "work/store")
        switch way {
        case "moved back": try carry("personal/shop", to: "work")
        case "undone": _ = try FolderMoves.undoLast(root: move.made.root, log: log, notes: move.mover)
        default: try move.drag("personal/shop", to: "work/shop")
        }
        expectEqual(move.mover.bringLateNotes().brought, 0, "returning, \(way): and isn't taken once the first is back")
        expectEqual(move.places["shop"]?.project, "work/shop", "returning, \(way): which has its own")
        try move.mover.removeOldCopies("shop")
        check(move.made.text(theirs) != nil, "returning, \(way): removing old copies leaves it")

        let row = move.rows.first { $0.title == "work/shop" }
        expectEqual(row?.sources.map(\.files), [["b.md"]], "returning, \(way): the page has it")
        check(row.map { NotesPage.moveAll([$0]).isEmpty && NotesPage.canMove($0) } == true, "returning, \(way): Move All leaves it, and its own button doesn't")
        check(row.map { NotesPage.askMove($0, to: "work/shop") }?.contains("another repo") == true, "returning, \(way): which says whose it can be")
        if let row { _ = try move.mover.move(row.sources, to: "work/shop") }
        check(move.made.text(move.kept("shop/b.md")) == "Another repo's.", "returning, \(way): the owner can say it's this one's")
        try move.later("Said later.", move.claude("work/shop", "later.md"))
        expectEqual(move.mover.bringLateNotes().brought, 1, "returning, \(way): and then what's saved there comes by itself again")
    }

    // At a path that the project left in Graphitree and nobody is at now.
    let move = try MadeUpMove.world()
    try move.keep("work/shop")
    _ = try FolderMoves.perform(MoveRequest(item: "work/shop", newParent: "personal"), root: move.made.root, outDirectory: move.made.data, arrangement: nil, notes: move.mover)
    try move.made.project("work/shop")
    try move.later("Another repo's.", move.claude("work/shop", "b.md"))
    try move.drag("work/shop", to: "work/store")
    let row = move.rows.first { $0.title == "personal/shop" }
    check(row.map { !$0.sources.isEmpty && NotesPage.moveAll([$0]).isEmpty } == true, "left: Move All doesn't take what's at a place that a project left")
    check(row.map { NotesPage.askMove($0, to: "personal/shop").contains("work-shop") && NotesPage.waiting($0)?.contains("work-shop") == true } == true, "left: and the row and its question name that place")
    // One that isn't kept yet can have only those.
    try move.made.project("work/till")
    try move.made.keep(["cash.md": "Cash only."], for: move.at("work/till"))
    _ = try FolderMoves.perform(MoveRequest(item: "work/till", newParent: "personal"), root: move.made.root, outDirectory: move.made.data, arrangement: nil, notes: move.mover)
    let all = NotesPage.moveAll(move.rows)
    expectEqual(all.map(\.title), ["personal/till"], "left: Move All still takes the notes of a project that isn't kept yet")
    check(NotesPage.askMoveAll(move.rows).contains("work-till"), "left: and says where they were saved")
}

/// The owner gives notes to a project that has some.
private func notesJoiningChecks() throws {
    let move = try MadeUpMove.world(), manager = FileManager.default
    let old = try move.keep("work/shop", "The first shop's."), new = try move.keep("work/shop-v2", "The second one's.")
    try move.later("---\nname: same\ndescription: The same in both\n---\nText", move.kept("shop/same.md"))
    try move.made.write(move.made.text(move.kept("shop/same.md"))!, to: move.kept("shop-v2/same.md"))
    try manager.copyItem(atPath: move.at("work/shop"), toPath: move.at("personal/shop-copy"))
    try move.delete("work/shop")
    try move.drag("work/shop-v2", to: "work/shop")
    try move.delete("personal/shop-copy/.git")
    try move.made.git(move.made.project("personal/shop-copy"), "add", "-f", ".claude/settings.local.json")
    let row = move.unclaimed.first { $0.title == "work/shop" }
    check(row.map { NotesPage.askGive($0, to: "work/shop", among: move.rows) }?.contains("join the ones that work/shop has here") == true, "joining: the question says that they join the others")

    // Stopped half-way, because a copy's settings file can't be changed. Pressed again, nothing comes twice.
    check((try? move.mover.give("shop", to: "work/shop")) == nil && move.now("shop")?.was == "work/shop", "joining: when a line can't go, it says so, and the page still asks")
    try move.delete("personal/shop-copy/.git")
    try move.mover.give("shop", to: "work/shop")
    let said = try move.say(in: "work/shop")
    check(said.contains(old) && said.contains(new), "joining: the project has both")
    expectEqual(ClaudeNotes.files(in: move.kept("shop-v2")), ["MEMORY.md", "deploy-2.md", "deploy.md", "same.md"], "joining: each once")
    expectEqual(NotesIndex.read(in: move.kept("shop-v2")).notes.sorted(), ["deploy-2.md", "deploy.md"], "joining: with the lines they had")
    check(move.now("shop") == nil && !manager.fileExists(atPath: move.kept("shop").path) && move.unclaimed.isEmpty, "joining: and nothing is left to ask")
    check(NotesSetting.notesFolder(in: move.at("personal/shop-copy")) == nil, "joining: a copy has no line to notes that are gone")
    check(manager.enumerator(atPath: move.trashed.path)?.contains { ($0 as? String)?.hasSuffix("shop/deploy.md") == true } == true, "joining: the folder they were in is in the Trash")
    // What the first one's Claude folder has by now can be the second one's, but what came from it isn't new.
    expectEqual(move.rows.first { $0.title == "work/shop" }?.sources.count, 0, "joining: what came before isn't offered again")

    // To a project whose own are still with Claude.
    let till = try move.keep("work/till", "Cash only.")
    try move.drag("work/till", to: "personal/till")
    try move.made.keep(["own.md": "Its own."], for: move.at("personal/till"))
    let asked = move.unclaimed.first { $0.title == "work/till" }
    check(asked.map { NotesPage.askGive($0, to: "personal/till", among: move.rows) }?.contains("The notes that Claude has for personal/till stay there") == true, "giving: the question says what Claude won't load until it's moved")
    try move.mover.give("till", to: "personal/till")
    try check(move.say(in: "personal/till").contains(till), "giving: it has them")

    // To a copy of another project's repo, which leads to that one's.
    let kiosk = try move.keep("work/kiosk", "Closed on Mondays.")
    try manager.copyItem(atPath: move.at("personal/till"), toPath: move.at("personal/copy"))
    try move.drag("work/kiosk", to: "personal/kiosk")
    check(move.unclaimed.first.map { NotesPage.askGive($0, to: "personal/copy", among: move.rows) }?.contains("personal/copy's settings lead to personal/till's notes now") == true, "giving: the question says that a copy's settings change")
    try move.made.keep(["old.md": "From an older place."], for: move.at("older/place"))
    do { _ = try move.mover.move(move.from(move.at("older/place")), to: "personal/copy"); check(false, "giving: Move doesn't take a copy's line") } catch {
        check(error.localizedDescription.contains("lead to personal/till's notes") && error.localizedDescription.hasSuffix("Take those settings out on the Notes page first."), "giving: Move says what to do first")
    }
    try move.mover.give("kiosk", to: "personal/copy")
    let copys = try move.say(in: "personal/copy"), tills = try move.say(in: "personal/till")
    check(copys.contains(kiosk) && !copys.contains(till) && tills.contains(till) && !tills.contains(kiosk), "giving: the copy has them instead, and the other project keeps its own")
    // Not to one whose own are still asked about, because then nobody would know that they were its.
    let bakery = try move.keep("work/bakery", "Bread at six.")
    for project in ["work/bakery", "personal/copy"] { try move.drag(project, to: project == "work/bakery" ? "personal/bakery" : "work/copy") }
    check((try? move.mover.give("kiosk", to: "personal/bakery")) == nil && move.unclaimed.map(\.holders) == [["work/copy"], ["personal/bakery"]], "giving: one question at a time")
    try move.mover.give("bakery", to: "personal/bakery")
    try move.mover.give("kiosk", to: "personal/bakery")
    try check([kiosk, bakery].allSatisfy(move.say(in: "personal/bakery").contains), "giving: then they join")

    // The place they were saved in can be where the project is now, and another repo's there in between.
    let next = try MadeUpMove.world()
    for project in ["work/bench", "personal/lamp"] { try next.keep(project) }
    try next.drag("work/bench", to: "personal/bench")
    try next.made.project("work/bench")
    try next.later("Another repo's.", next.claude("work/bench", "other.md"))
    _ = next.mover.bringLateNotes()
    try next.delete("work/bench")
    try next.drag("personal/lamp", to: "work/bench")
    _ = next.mover.bringLateNotes()
    try next.mover.give("lamp", to: "work/bench")
    try next.mover.give("bench", to: "work/bench")
    expectEqual(next.mover.bringLateNotes().brought, 0, "joining: what another repo saved where the project is now doesn't come with them")
    check(!FileManager.default.fileExists(atPath: next.kept("lamp/other.md").path), "joining: and isn't here")
}

private func notesLinkAndStrayChecks() throws {
    let move = try MadeUpMove.world(), manager = FileManager.default, words = try move.keep("work/shop")
    try manager.createSymbolicLink(atPath: move.at("personal/shop"), withDestinationPath: move.at("work/shop"))
    expectEqual(move.rows.first { $0.title == "work/shop" }?.holders, [], "link: a link to the repo isn't a copy of it")
    try move.mover.takeLine(outOf: "personal/shop", to: "shop")
    check(NotesSetting.notesFolder(in: move.at("work/shop")) != nil, "link: so its line isn't taken out that way")
    try manager.removeItem(atPath: move.at("personal/shop"))
    try move.drag("work/shop", to: "personal/shop")
    try manager.createSymbolicLink(atPath: move.at("personal/alias"), withDestinationPath: move.at("personal/shop"))
    expectEqual(move.unclaimed.first?.holders, ["personal/shop"], "link: the repo is named, and not the link")
    try move.mover.give("shop", to: "personal/alias")
    check(NotesSetting.notesFolder(in: move.at("personal/shop")) != nil && move.now("shop")?.was == nil, "link: giving them to the link leaves the line in the repo, and settles it")
    try check(move.backup("personal").text.contains(words), "link: and they're in its backup")

    // A session that was open saves at the kept place after Put Back.
    let place = move.kept("shop")
    expectEqual(NotesLook.read(move.mover).strays, [], "stray: nothing to begin with")
    try move.mover.putBack("shop")
    try move.later("Said after it.", place.appendingPathComponent("late.md"))
    expectEqual(NotesLook.read(move.mover).strays, ["shop"], "stray: a folder that the record doesn't know is named")
    check(NotesPage.stray("shop").contains("notes/shop"), "stray: in words")

    // Before any label is saved, the main folders are the ones that have repos in them.
    let bare = try MadeUpMove()
    for project in ["clients/acme", "clients/beta"] {
        try bare.made.project(project)
        try bare.made.keep(["deploy.md": "For \(project)."], for: bare.made.root + "/" + project)
    }
    expectEqual(NotesLook.read(bare.mover).rows.map(\.state), [.withClaude("clients/acme"), .withClaude("clients/beta")], "no labels: each repo is a project of its own")
    for row in NotesPage.moveAll(NotesLook.read(bare.mover).rows) { _ = try bare.mover.move(row.sources, to: NotesPage.project(of: row)!) }
    expectEqual(bare.places.values.map(\.project).sorted(), ["clients/acme", "clients/beta"], "no labels: and keeps notes of its own")
    check(NotesSetting.notesFolder(in: bare.made.root + "/clients/acme") != nil && NotesLook.read(bare.mover).brokenLines.isEmpty, "no labels: with its line")
}

// MARK: - Random stories

/// Repos come, move, get copied and go, Claude saves in them, and the owner presses what the page
/// offers. After each step, by the rule: a project has the notes that its own settings lead to, or that
/// nobody's do; only the owner takes them to another main folder, or somewhere else in Arrange; no note
/// comes by itself to a repo that didn't write it; none is in two places or lost; and the owner can
/// always say whose the ones are that nobody has. A repo is known by a number in it, never by its path.
private func notesRandomChecks(seeds: Range<UInt64>, steps: Int) throws {
    // `attic` has no label, and `personal/c` is with work in Arrange.
    let paths = ["work", "personal"].flatMap { main in ["a", "b", "c"].map { main + "/" + $0 } } + ["attic/a"], manager = FileManager.default
    func main(_ project: String) -> String { String(project.prefix { $0 != "/" }) }

    for seed in seeds {
        var dice = Dice(state: seed), story: [String] = [], wrong: [String] = []
        let move = try MadeUpMove.world(), made = move.made
        var map = FolderFile.load(from: made.data)!
        map.placement["personal/c"] = .area("work")
        try FolderFile.save(map, to: made.data)
        try manager.createDirectory(atPath: move.at("attic"), withIntermediateDirectories: true)

        // Where the owner last had each place, the repos they said it's for, and who wrote each note where.
        var areas: [String: String] = [:], owners: [String: Set<Int>] = [:], seen: [String: Set<String>] = [:], count = 0
        var written: [String: (path: String, repo: Int)] = [:], returned: Set<String> = []
        func area(_ project: String) -> String { FolderFile.load(from: made.data)?.placement[project]?.areaID ?? main(project) }
        func repo(_ project: String) -> Int? { made.text(URL(fileURLWithPath: move.at(project) + "/number.txt")).flatMap(Int.init) }
        func leadsTo(_ project: String) -> String? { NotesSetting.notesFolder(in: move.at(project)).map { ($0 as NSString).lastPathComponent } }
        func notes(in folder: URL) -> Set<String> {
            Set(ClaudeNotes.files(in: folder).filter(Note.isNote).flatMap { file in (made.text(folder.appendingPathComponent(file)) ?? "").split(separator: " ").filter { $0.hasPrefix("note#") }.map(String.init) })
        }
        func new(_ project: String) throws {
            try made.project(project, isRepo: false)
            try made.write("\(count)", to: URL(fileURLWithPath: move.at(project) + "/number.txt"))
            count += 1
        }
        /// The owner said that a project's notes are its.
        func said(_ project: String) -> String? {
            guard let name = move.places.first(where: { $0.value.project == project })?.key else { return nil }
            areas[name] = area(project)
            owners[name, default: []].insert(repo(project)!)
            return name
        }
        /// A move in Graphitree takes the places that lead to the repo, or that nobody's settings lead to.
        func carry(_ old: String, to new: String, _ work: () throws -> Void) rethrows {
            let moving = NotesPlaces.current(in: made.data, root: made.root).places.filter { name, place in
                place.was == nil && place.project == old && (leadsTo(old) == name || !paths.contains { leadsTo($0) == name })
            }
            try work()
            for name in moving.keys { areas[name] = area(new) }
        }

        for project in ["work/a", "work/b", "personal/a"] {
            try new(project)
            try made.keep(["first.md": "note#first\(count) "], for: move.at(project))
            _ = try move.mover.move(move.from(move.at(project)), to: project)
            seen[said(project)!] = ["note#first\(count)"]
        }
        for step in 0..<steps {
            let here = paths.filter { repo($0) != nil }, free = paths.filter { repo($0) == nil }.randomElement(using: &dice), some = here.randomElement(using: &dice)
            let page = NotesLook.read(move.mover)
            // Places the owner did something with, where anything can come.
            var pressed: Set<String> = []
            func rows(_ isOne: (NotesRow.State) -> Bool) -> NotesRow? { page.rows.filter { isOne($0.state) }.randomElement(using: &dice) }
            switch Int.random(in: 0..<26, using: &dice) {
            case 0, 1:
                guard let free else { continue }
                try new(free)
                story.append("new \(free)")
            case 2, 3, 4, 5, 6:
                guard let free, let some else { continue }
                try move.drag(some, to: free)
                story.append("drag \(some) \(free)")
            case 7:
                guard let free, let some else { continue }
                try manager.copyItem(atPath: move.at(some), toPath: move.at(free))
                story.append("copy \(some) \(free)")
            case 8:
                guard let some else { continue }
                try move.delete(some)
                story.append("delete \(some)")
            case 9, 10:
                guard let free, let some, main(free) != "attic", main(some) != "attic" else { continue }
                try carry(some, to: free) {
                    _ = try FolderMoves.perform(MoveRequest(item: some, newParent: main(free), newName: (free as NSString).lastPathComponent), root: made.root, outDirectory: made.data, arrangement: nil, notes: move.mover)
                }
                story.append("move \(some) \(free)")
            case 11, 12:
                guard let last = FolderMoves.load(from: made.data).last, repo(last.to) != nil, repo(last.from) == nil else { continue }
                try carry(last.to, to: last.from) { _ = try FolderMoves.undoLast(root: made.root, log: made.data, notes: move.mover) }
                story.append("undo \(last.to) \(last.from)")
            case 13, 14, 15, 16:
                guard let some else { continue }
                let id = "note#\(step < 10 ? "0" : "")\(step)", folder = leadsTo(some).map { move.kept($0) } ?? made.claude(move.at(some))
                try move.later("---\nname: n\(step)\ndescription: \(id) \n---\nText", folder.appendingPathComponent("n\(Int.random(in: 0..<3, using: &dice))-\(step).md"))
                written[id] = (leadsTo(some) == nil ? some : "", repo(some)!)
                story.append("write \(id) in \(some)")
            case 17:
                guard let row = page.rows.filter({ NotesPage.canMove($0) && NotesPage.project(of: $0).map { repo($0) != nil } == true }).randomElement(using: &dice), let project = NotesPage.project(of: row) else { continue }
                // Refused for a copy of another project's repo, until its line is out.
                do { _ = try move.mover.move(row.sources, to: project) } catch where error.localizedDescription.hasSuffix(" first.") { continue }
                if let name = said(project) { pressed.insert(name) }
                story.append("press move \(row.title) \(project)")
            case 18:
                // Nothing comes to one that's kept unless it was written where its project is.
                for row in NotesPage.moveAll(page.rows) {
                    guard let project = NotesPage.project(of: row), repo(project) != nil else { continue }
                    _ = try move.mover.move(row.sources, to: project)
                    guard let name = said(project) else { continue }
                    if case .kept = row.state {
                        for id in notes(in: move.kept(name)).subtracting(seen[name] ?? []) where written[id].map({ !$0.path.isEmpty && $0.path != project }) == true { wrong.append("Move All took \(id) of \(written[id]!) from \(row.sources.map { "\($0.path) \($0.isHere) \($0.files)" }) to \(project), after \(story.joined(separator: ", "))") }
                    }
                    pressed.insert(name)
                }
                story.append("move all")
            case 19, 20, 21:
                guard let row = rows({ if case .unclaimed = $0 { true } else { false } }), case .unclaimed(let place, _) = row.state, let project = page.projects.filter({ repo($0) != nil }).randomElement(using: &dice) else { continue }
                // Refused while the notes that project's settings lead to are asked about too.
                do { try move.mover.give(place, to: project) } catch where error.localizedDescription.hasSuffix(" first.") { continue }
                owners[place] = nil
                if let name = said(project) { pressed.insert(name) }
                story.append("give \(place) \(project)")
            case 22:
                guard let row = rows({ if case .outside = $0 { false } else { true } }), row.id.hasPrefix("kept:") else { continue }
                let place = String(row.id.dropFirst(5)), inIt = notes(in: move.kept(place)), to = row.holders.count == 1 && row.state != .kept(place) ? row.holders[0] : row.title
                do { try move.mover.putBack(place) } catch {
                    // Only while another repo is in the place of one that's gone.
                    if row.state == .kept(place) || row.holders.count == 1 || repo(row.title) == nil { wrong.append("\(place) can't be put back: \(error.localizedDescription), after \(story.joined(separator: ", "))") }
                    continue
                }
                for id in inIt { written[id] = (to, repo(to) ?? -1) }
                returned.formUnion(inIt)
                (owners[place], areas[place], seen[place]) = (nil, nil, nil)
                story.append("put back \(place)")
            case 23:
                guard let some else { continue }
                try NotesSetting.remove(from: move.at(some), isOurs: { _ in true }, madeFile: false, excluded: false, copies: made.copies, now: move.time)
                story.append("line out of \(some)")
            case 24:
                let problems = move.mover.fixLines()
                if !problems.isEmpty { wrong.append("Fix says \(problems), after \(story.joined(separator: ", "))") }
                for project in here where leadsTo(project) != nil { _ = said(project) }
                story.append("fix")
            default:
                guard let row = rows({ if case .kept = $0 { true } else { false } }), case .kept(let place) = row.state else { continue }
                if let copy = row.holders.first { try move.mover.takeLine(outOf: copy, to: place) } else { try move.mover.removeOldCopies(place) }
                story.append("tidy \(place)")
            }

            func say(_ what: String) { if !wrong.contains(what) { wrong.append("\(what), after \(story.joined(separator: ", "))") } }
            let read = NotesPlaces.current(in: made.data, root: made.root).places
            let problems = move.mover.bringLateNotes().problems
            if !problems.isEmpty { say("problems \(problems)") }
            if read.mapValues(\.project) != move.places.mapValues(\.project) { say("reading and saving tell differently") }
            var all: [String] = []
            for (name, place) in move.places {
                let holders = paths.filter { leadsTo($0) == name }, inIt = notes(in: move.kept(name)), hasLine = holders.contains(place.project)
                all += inIt
                if place.was == nil {
                    if !holders.isEmpty && !hasLine { say("\(name) is \(place.project)'s, but \(holders) have the line") }
                    if let other = leadsTo(place.project), other != name { say("\(name) is \(place.project)'s, whose line leads to \(other)") }
                    if areas[name] != area(place.project) { say("\(name) went to \(place.project) by itself") }
                    if hasLine, owners[name]?.contains(repo(place.project)!) != true { say("\(name) is another repo's") }
                } else if holders.contains(place.lastProject) { say("\(name) is nobody's, though its repo is where it was") }
                for id in inIt.subtracting(seen[name] ?? []) where !pressed.contains(name) {
                    guard let from = written[id], !from.path.isEmpty else { continue }
                    if from.path != place.project { say("\(id) of \(from.path) came to \(name) by itself") }
                    // Without the line there's no telling one repo at a path from the next.
                    if hasLine, from.repo != repo(place.project) { say("\(id) of another repo came to \(name) by itself") }
                }
                seen[name] = inIt
            }
            // Of one that was put back, the owner can move Claude's older copy as well.
            let once = all.filter { !returned.contains($0) }
            if Set(once).count != once.count { say("a note is in two places") }
            let settledNow = move.places.values.filter { $0.was == nil }.map(\.project)
            if Set(settledNow).count != settledNow.count { say("two places are one project's") }
        }

        // What sessions and backups have at the end.
        let last = move.places, after = ", after \(story.joined(separator: ", "))"
        for project in paths where repo(project) != nil {
            let own = last.first { $0.value.project == project }?.key, said = try move.say(in: project), its = own.map { notes(in: move.kept($0)) } ?? []
            for name in last.keys where name != own && notes(in: move.kept(name)).subtracting(its).contains(where: said.contains) { wrong.append("\(project) is given \(name)'s\(after)") }
        }
        for graph in ["work", "personal"] {
            let text = try move.backup(graph).text
            for (name, place) in last where (place.was != nil || area(place.project) != graph) && notes(in: move.kept(name)).subtracting(returned).contains(where: { text.contains($0) }) { wrong.append("\(graph)'s backup has \(name)'s\(after)") }
        }
        let looked = NotesLook.read(move.mover)
        if !looked.strays.isEmpty { wrong.append("\(looked.strays) aren't in the record\(after)") }
        // Any answer will do, if not at first then after another one.
        var asked = move.unclaimed.count + 1
        while asked > move.unclaimed.count, let project = looked.projects.filter({ repo($0) != nil }).randomElement(using: &dice) {
            asked = move.unclaimed.count
            for row in move.unclaimed { if case .unclaimed(let place, _) = row.state { try? move.mover.give(place, to: row.holders.first { looked.projects.contains($0) } ?? project) } }
            if asked > 0, asked == move.unclaimed.count { wrong.append("\(move.unclaimed.map(\.title)) can't be given to anyone\(after)") }
        }
        var everywhere = ""
        for case let file as String in manager.enumerator(atPath: made.base.path) ?? .init() where file.hasSuffix(".md") && !file.hasPrefix("Trash/") { everywhere += made.text(made.base.appendingPathComponent(file)) ?? "" }
        for id in written.keys where !everywhere.contains(id) { wrong.append("\(id) is lost\(after)") }
        check(wrong.isEmpty, "whose, random story \(seed)\(wrong.isEmpty ? "" : ": \(wrong[0])")")
    }
}
