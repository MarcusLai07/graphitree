import Foundation

// What's remembered of a project whose notes were put back with Claude: by its folder on the disk, whatever
// it's called and wherever it is, and never by what's at its path now. Made-up repos and a made-up home.
// Called from main.swift.

private let manager = FileManager.default
private func note(_ text: String) -> String { "---\nname: x\ndescription: X\n---\n\n\(text)\n" }

private extension MadeUpMove {
    func at(_ project: String) -> String { made.root + "/" + project }
    /// Where Claude saves a project's notes by itself.
    func claudes(_ project: String) -> URL { made.claude(FolderMoves.realPath(made.root) + "/" + project) }
    func go(_ project: String, to new: String) throws {
        try manager.createDirectory(atPath: (at(new) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // The disk takes `Shop` for `shop`.
        try manager.moveItem(atPath: at(project), toPath: at(new) + "-going")
        try manager.moveItem(atPath: at(new) + "-going", toPath: at(new))
        FolderScan.forgetDetectedGroups(root: made.root)
    }
    func add(_ project: String) throws { try made.project(project); FolderScan.forgetDetectedGroups(root: made.root) }
    func row(_ title: String) -> NotesRow? { NotesLook.read(mover).rows.first { $0.title == title } }
    func moveOnPage(_ title: String) throws { _ = try mover.move(row(title)?.sources ?? [], to: title) }
    /// The project that has a word in its notes here.
    func has(_ word: String) -> [String] { places.filter { place in made.contents(kept(place.key)).values.contains { String(decoding: $0, as: UTF8.self).contains(word) } }.map(\.value.project).sorted() }
    func isWithClaude(_ word: String, _ project: String) -> Bool { made.contents(claudes(project)).values.contains { String(decoding: $0, as: UTF8.self).contains(word) } }
    func past() -> [String: NotesPlaces.Past] { NotesPlaces.load(from: made.data).past ?? [:] }
}

func notesPutBackChecks() throws {
    try anotherAtItsPathChecks()
    try sharedFolderChecks()
    try onlyCopyChecks()
    try again()
}

/// Another repo is made where the one was that was put back.
private func anotherAtItsPathChecks() throws {
    for (how, new, hasNotes) in [("moved in Graphitree", "home/shop", true), ("moved in Graphitree, without notes", "home/shop", false), ("renamed in Finder", "work/papers", true)] {
        let move = try MadeUpMove()
        try move.add("work/shop"); try move.add("home/x")
        if hasNotes { try move.made.keep(["deploy.md": "On Fridays."], for: FolderMoves.realPath(move.at("work/shop"))) }
        _ = try move.mover.moveForServing("work/shop")
        let open = URL(fileURLWithPath: NotesSetting.notesFolder(in: move.at("work/shop"))!)
        move.time += 60
        try move.mover.markCleaned("shop")
        let cleaned = move.places["shop"]!.cleanedAt
        try move.mover.putBack("shop")
        if new.hasPrefix("home") {
            _ = try FolderMoves.perform(MoveRequest(item: "work/shop", newParent: "home"), root: move.made.root, outDirectory: move.made.data, arrangement: nil, notes: move.mover)
            FolderScan.forgetDetectedGroups(root: move.made.root)
        } else {
            try move.go("work/shop", to: new)
        }
        try move.add("work/shop")
        move.time += 60
        expectEqual((try? move.mover.moveForServing("work/shop")) == nil, hasNotes, "put back, \(how): what's with Claude for another repo at its path is asked about")
        if hasNotes { try move.moveOnPage("work/shop") }
        check(move.places["shop"] == nil && move.places.values.contains { $0.project == "work/shop" && $0.cleanedAt == nil }, "put back, \(how): that one gets neither its name nor its record: \(move.places.mapValues(\.project))")
        try move.later(note("From the first one."), open.appendingPathComponent("first.md"))
        _ = move.mover.bringLateNotes()
        expectEqual(move.has("From the first one."), [], "put back, \(how): nor what its open session saves")
        check(move.isWithClaude("From the first one.", "work/shop"), "put back, \(how): which goes where its notes are")
        _ = try move.mover.moveForServing(new)
        check(move.places["shop"]?.project == new && move.places["shop"]?.cleanedAt == cleaned, "put back, \(how): the first one gets both again: \(move.places.mapValues(\.project))")
        try move.later(note("And later."), open.appendingPathComponent("later.md"))
        _ = move.mover.bringLateNotes()
        expectEqual(move.has("And later."), [new], "put back, \(how): and then its session is right again")
    }

    // It's deleted, and another one is made there.
    let gone = try MadeUpMove()
    try gone.add("work/shop")
    try gone.made.keep(["deploy.md": "On Fridays."], for: FolderMoves.realPath(gone.at("work/shop")))
    _ = try gone.mover.moveForServing("work/shop")
    try gone.mover.putBack("shop")
    try manager.removeItem(atPath: gone.at("work/shop"))
    try gone.add("work/shop")
    check((try? gone.mover.moveForServing("work/shop")) == nil && gone.places.isEmpty, "put back, deleted: another one that's made there is asked about: \(gone.places.mapValues(\.project))")

    // Its notes joined another project's, which is then renamed, and another repo is made there.
    let move = try MadeUpMove()
    for name in ["work/shop", "jobs/shop", "home/x"] { try move.add(name) }
    try move.made.keep(["deploy.md": "On Fridays."], for: FolderMoves.realPath(move.at("work/shop")))
    try move.made.keep(["jobs.md": "The client's."], for: FolderMoves.realPath(move.at("jobs/shop")))
    _ = try move.mover.moveForServing("work/shop"); _ = try move.mover.moveForServing("jobs/shop")
    let open = URL(fileURLWithPath: NotesSetting.notesFolder(in: move.at("work/shop"))!)
    try move.go("work/shop", to: "home/shop")
    _ = move.mover.bringLateNotes()
    try move.mover.give("shop", to: "jobs/shop")
    try move.go("jobs/shop", to: "jobs/store")
    _ = move.mover.bringLateNotes()
    try move.add("jobs/shop")
    _ = try? move.mover.moveForServing("jobs/shop")
    if !move.places.values.contains(where: { $0.project == "jobs/shop" }) { try move.moveOnPage("jobs/shop") }
    try move.later(note("From the first one."), open.appendingPathComponent("first.md"))
    _ = move.mover.bringLateNotes()
    expectEqual(move.has("From the first one."), [], "put back, joined another's: nobody gets the name of a folder that a session can still save in")

    // Renamed in its capitals only.
    let capitals = try MadeUpMove()
    try capitals.add("work/Shop")
    try capitals.made.keep(["deploy.md": "On Fridays."], for: FolderMoves.realPath(capitals.at("work/Shop")))
    _ = try capitals.mover.moveForServing("work/Shop")
    try capitals.mover.putBack("Shop")
    try capitals.go("work/Shop", to: "work/shop")
    _ = try? capitals.mover.moveForServing("work/shop")
    expectEqual(capitals.places.mapValues(\.project), ["Shop": "work/shop"], "put back, renamed in its capitals: it's the same one")
}

/// Whose a folder of Claude's is, once it had the notes of two.
private func sharedFolderChecks() throws {
    // `shop` is renamed `shop-old` and its rewrite `shop`. Both are put back.
    for isServedFirst in [true, false] {
        let move = try MadeUpMove()
        try move.add("work/shop"); try move.add("work/shop2")
        try move.made.keep(["deploy.md": "The old one's."], for: FolderMoves.realPath(move.at("work/shop")))
        try move.made.keep(["rewrite.md": "The rewrite's."], for: FolderMoves.realPath(move.at("work/shop2")))
        _ = try move.mover.moveForServing("work/shop"); _ = try move.mover.moveForServing("work/shop2")
        move.time += 60
        try move.go("work/shop", to: "work/shop-old")
        _ = move.mover.bringLateNotes()
        try move.go("work/shop2", to: "work/shop")
        _ = move.mover.bringLateNotes()
        move.time += 60
        try move.mover.putBack("shop"); try move.mover.putBack("shop2")
        move.time += 60
        _ = try move.mover.moveForServing("work/shop-old")
        check(move.row("work/shop")?.sources.contains { $0.files.contains("rewrite.md") } == true, "put back, a rewrite: its notes are still on the page")
        if isServedFirst {
            _ = try? move.mover.moveForServing("work/shop")
            if !move.places.values.contains(where: { $0.project == "work/shop" }) { try move.moveOnPage("work/shop") }
            expectEqual(move.has("The rewrite's."), ["work/shop"], "put back, a rewrite: and they can come here")
        } else {
            try move.mover.removeOldCopies(move.places.first { $0.value.project == "work/shop-old" }!.key)
            check(move.isWithClaude("The rewrite's.", "work/shop"), "put back, a rewrite: they're no old copies of the other one's")
        }
    }

    // `work-shop/docs` has the same name to Claude as `work/shop-docs`, which was put back and renamed.
    let move = try MadeUpMove()
    try move.add("work/shop-docs")
    try move.made.keep(["rates.md": "What work pays."], for: FolderMoves.realPath(move.at("work/shop-docs")))
    _ = try move.mover.moveForServing("work/shop-docs")
    let open = URL(fileURLWithPath: NotesSetting.notesFolder(in: move.at("work/shop-docs"))!)
    try move.mover.putBack("shop-docs")
    try move.go("work/shop-docs", to: "work/papers")
    try move.add("work-shop/docs")
    _ = move.mover.bringLateNotes()
    try move.moveOnPage("work-shop/docs")
    try move.later(note("From the first one."), open.appendingPathComponent("first.md"))
    _ = move.mover.bringLateNotes()
    expectEqual(move.has("From the first one."), [], "put back, a shared folder: what the first one's session saves is asked about, also once the other one has the rest")

    // The first one came back from a backup in between.
    let again = try MadeUpMove()
    try again.add("work/shop-docs")
    try again.made.keep(["rates.md": "What work pays."], for: FolderMoves.realPath(again.at("work/shop-docs")))
    _ = try again.mover.moveForServing("work/shop-docs")
    try again.mover.putBack("shop-docs")
    try again.add("work-shop/docs")
    _ = again.mover.bringLateNotes()
    _ = try again.mover.restore([.init(project: "work/shop-docs", files: ["saved.md": Data(note("From a backup.").utf8)])])
    for isPutBackAgain in [false, true] {
        if isPutBackAgain { try again.mover.putBack("shop-docs") } else { try again.go("work/shop-docs", to: "work/papers") }
        _ = again.mover.bringLateNotes()
        _ = try? again.mover.moveForServing("work-shop/docs")
        expectEqual(again.has("What work pays."), [], "put back, a shared folder: it's still asked about when the first one came from a backup\(isPutBackAgain ? " and was put back again" : "")")
    }

    // Its repo came to where another one had been, whose notes are still with Claude.
    let came = try MadeUpMove()
    try came.add("work/till")
    try came.made.keep(["deploy.md": "On Fridays."], for: FolderMoves.realPath(came.at("work/till")))
    _ = try came.mover.moveForServing("work/till")
    try came.later(note("Another one's."), came.claudes("work/shop").appendingPathComponent("rates.md"))
    try came.go("work/till", to: "work/shop")
    _ = came.mover.bringLateNotes()
    check(came.row("work/shop")?.sources.contains { !$0.isHere } == true, "put back, a doubt: the page asks")
    try came.mover.putBack("till")
    check(came.row("work/shop")?.sources.contains { !$0.isHere } == true, "put back, a doubt: and still does after Put Back")
    _ = try? came.mover.moveForServing("work/shop")
    expectEqual(came.has("Another one's."), [], "put back, a doubt: so serving takes none of them")

    // One that was never in doubt isn't after it: moved by the page from an old path, with a new note of its own.
    let sure = try MadeUpMove()
    try sure.add("work/shop")
    try sure.made.keep(["old.md": "From before."], for: FolderMoves.realPath(sure.made.root) + "/past/shop")
    _ = try sure.mover.move(sure.from(FolderMoves.realPath(sure.made.root) + "/past/shop"), to: "work/shop")
    try sure.later(note("Its own."), sure.claudes("work/shop").appendingPathComponent("own.md"))
    try sure.mover.putBack("shop")
    _ = try? sure.mover.moveForServing("work/shop")
    expectEqual(sure.has("Its own."), ["work/shop"], "put back, no doubt: its own are still its own")
}

/// What Put Back does with files that there's one of.
private func onlyCopyChecks() throws {
    // The folder was deleted by hand, and a backup that left a note out is restored later.
    let move = try MadeUpMove()
    try move.add("work/shop")
    try move.made.keep(["deploy.md": "On Fridays.", "held.md": "Left out of the backup."], for: FolderMoves.realPath(move.at("work/shop")))
    _ = try move.mover.moveForServing("work/shop")
    try manager.removeItem(at: move.kept("shop"))
    move.time += 60
    try move.mover.putBack("shop")
    move.time += 60
    _ = try move.mover.restore([.init(project: "work/shop", files: ["deploy.md": move.made.contents(move.claudes("work/shop"))["deploy.md"]!])])
    expectEqual(move.places.mapValues(\.project), ["shop": "work/shop"], "put back, a deleted folder: a backup brings it back under its name")
    try move.mover.removeOldCopies("shop")
    expectEqual(move.has("Left out of the backup."), ["work/shop"], "put back, a deleted folder: with what only Claude had")

    // It stops at a settings file that git tracks, and is tried again once that's over.
    let stopped = try MadeUpMove()
    try stopped.add("work/shop")
    try stopped.made.keep(["deploy.md": "On Fridays."], for: FolderMoves.realPath(stopped.at("work/shop")))
    _ = try stopped.mover.moveForServing("work/shop")
    try stopped.later(note("On Mondays."), stopped.kept("shop/deploy.md"))
    let before = stopped.made.contents(stopped.claudes("work/shop"))
    try stopped.made.git(stopped.at("work/shop"), "add", "-f", ".claude/settings.local.json")
    check((try? stopped.mover.putBack("shop")) == nil, "put back, stopped: git's file isn't changed")
    expectEqual(stopped.made.contents(stopped.claudes("work/shop")), before, "put back, stopped: then Claude's folder is as it was")
    check(stopped.made.contents(stopped.claudes("work/shop").appendingPathExtension("partial")).isEmpty, "put back, stopped: with nothing beside it")
    try stopped.later(note("On Tuesdays."), stopped.kept("shop/deploy.md"))
    try stopped.made.git(stopped.at("work/shop"), "rm", "-q", "--cached", ".claude/settings.local.json")
    try stopped.mover.putBack("shop")
    expectEqual(stopped.made.contents(stopped.claudes("work/shop")).keys.sorted(), ["MEMORY.md", "deploy.md"], "put back, stopped: and the next try makes no second note")

    // It stops right after Claude's own folder went to the Trash.
    let late = try MadeUpMove()
    try late.add("work/till")
    try late.made.keep(["deploy.md": "On Fridays."], for: FolderMoves.realPath(late.at("work/till")))
    _ = try late.mover.moveForServing("work/till")
    try late.later(note("Another one's."), late.claudes("work/shop").appendingPathComponent("rates.md"))
    try late.go("work/till", to: "work/shop")
    var failing = late.mover
    failing.trash = { [trash = failing.trash, there = late.claudes("work/shop").path] url in
        try trash(url)
        if url.path == there { throw PlaybookError(message: "Made up.") }
    }
    check((try? failing.putBack("till")) == nil, "put back, stopped late: it says so")
    check(late.isWithClaude("Another one's.", "work/shop"), "put back, stopped late: what only Claude had is still there")
    check(NotesSetting.notesFolder(in: late.at("work/shop")) != nil && late.has("On Fridays.") == ["work/shop"], "put back, stopped late: and the rest is still here")

    // Old copies at an earlier path, after Put Back at the new one.
    let old = try MadeUpMove()
    try old.add("work/shop"); try old.add("home/x")
    try old.made.keep(["deploy.md": "On Fridays.", "gone.md": "No longer true."], for: FolderMoves.realPath(old.at("work/shop")))
    _ = try old.mover.moveForServing("work/shop")
    _ = try FolderMoves.perform(MoveRequest(item: "work/shop", newParent: "home"), root: old.made.root, outDirectory: old.made.data, arrangement: nil, notes: old.mover)
    FolderScan.forgetDetectedGroups(root: old.made.root)
    try old.later(note("On Mondays."), old.kept("shop/deploy.md"))
    try old.mover.delete(old.kept("shop/gone.md"), from: "shop")
    old.time += 60
    try old.mover.putBack("shop")
    try old.moveOnPage("home/shop")
    expectEqual(old.made.contents(old.kept("shop")).keys.sorted(), ["MEMORY.md", "deploy.md"], "put back, an earlier path: its old copies don't come back as new")

    // Renamed in its capitals while it was here. Claude has one folder for both.
    let capitals = try MadeUpMove()
    try capitals.add("work/Shop")
    try capitals.made.keep(["deploy.md": "On Fridays.", "gone.md": "No longer true."], for: FolderMoves.realPath(capitals.at("work/Shop")))
    _ = try capitals.mover.moveForServing("work/Shop")
    try capitals.go("work/Shop", to: "work/shop")
    _ = capitals.mover.bringLateNotes()
    try capitals.later(note("On Mondays."), capitals.kept("Shop/deploy.md"))
    try capitals.mover.delete(capitals.kept("Shop/gone.md"), from: "Shop")
    capitals.time += 60
    try capitals.mover.putBack("Shop")
    expectEqual(capitals.made.contents(capitals.claudes("work/shop")).keys.sorted(), ["MEMORY.md", "deploy.md"], "put back, renamed in its capitals: nothing comes back or doubles")
}

private func again() throws {
    // A session made the folder again and saved nothing.
    for file in [nil, ".DS_Store"] {
        let move = try MadeUpMove()
        try move.add("work/shop")
        try move.made.keep(["deploy.md": "On Fridays."], for: FolderMoves.realPath(move.at("work/shop")))
        _ = try move.mover.moveForServing("work/shop")
        try move.mover.putBack("shop")
        try manager.createDirectory(at: move.kept("shop"), withIntermediateDirectories: true)
        if let file { try move.made.write("x", to: move.kept("shop/" + file)) }
        _ = try? move.mover.moveForServing("work/shop")
        expectEqual(move.has("On Fridays."), ["work/shop"], "put back, \(file ?? "an empty folder"): doesn't stop it from coming here again")
    }

    // Everything is put back, a session saves once more, and then Graphitree is uninstalled.
    let leaving = try MadeUpMove()
    try leaving.add("work/shop")
    func plan() -> UninstallPlan { UninstallPlan.make(appURL: leaving.made.base.appendingPathComponent("Graphitree.app"), bundleIdentifier: "com.example.none", home: leaving.made.home, dataFolders: [leaving.made.data], customFiles: [], keyCount: 0) }
    _ = try leaving.mover.moveForServing("work/shop")
    try leaving.mover.putBack("shop")
    check(plan().notes.isEmpty, "put back, uninstalling: nothing is left to put back")
    try leaving.later(note("Later."), leaving.kept("shop/later.md"))
    expectEqual(plan().notes, [leaving.made.data], "put back, uninstalling: until a session saves again")

    // A record that someone changed leads nowhere else.
    for (name, folder) in [("", nil), (".", nil), ("..", nil), ("../../../Papers", nil), ("shop", "../../Papers")] as [(String, String?)] {
        let move = try MadeUpMove()
        try move.add("work/shop"); try move.add("work/menu")
        try move.made.keep(["menu.md": "Lunch."], for: FolderMoves.realPath(move.at("work/menu")))
        _ = try move.mover.moveForServing("work/menu")
        let letter = URL(fileURLWithPath: move.made.home + "/Papers/letter.txt")
        try move.made.write("Mine.", to: letter)
        if folder != nil { try move.made.write("Later.", to: move.kept("shop/later.md")) }
        var record = NotesPlaces.load(from: move.made.data)
        record.past = [name: .init(place: .init(project: "work/shop"), backIn: [folder ?? ClaudeNotes.folderName(for: move.at("work/shop"))], repo: NotesPlaces.repo(at: move.at("work/shop")))]
        try record.save(to: move.made.data)
        let all = move.made.contents(URL(fileURLWithPath: move.made.home))
        expectEqual(move.mover.bringLateNotes().problems, [], "put back, a changed record (\(name), \(folder ?? "")): nothing goes wrong")
        check(move.made.contents(URL(fileURLWithPath: move.made.home)) == all, "put back, a changed record (\(name), \(folder ?? "")): and no file moves")
    }

    // One that wasn't there when it was put back isn't known by anything.
    let missing = try MadeUpMove()
    try missing.add("work/shop")
    _ = try missing.mover.moveForServing("work/shop")
    try missing.go("work/shop", to: "elsewhere/shop"); try manager.moveItem(atPath: missing.at("elsewhere/shop"), toPath: missing.made.home + "/shop")
    try missing.mover.putBack("shop")
    expectEqual(missing.past()["shop"]?.repo, nil, "put back, a repo that's gone: nothing says which one it was")
    try missing.add("work/shop")
    _ = try? missing.mover.moveForServing("work/shop")
    check(missing.places["shop"] == nil, "put back, a repo that's gone: so what's made there gets another name")
}
