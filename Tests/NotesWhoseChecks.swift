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
    // While changing the rule, more of them: 1200 take about a minute.
    try notesRandomChecks(seeds: 0..<64, steps: 16)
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
          && !NotesPage.askGive(asked, to: "personal/shop").contains("comes out") && NotesPage.askGive(asked, to: "work/shop").contains("comes out of the personal settings file of shop"), "replaced: with why, and what an answer does")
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
    check(row.map { NotesPage.copy($0.holders[0]) }?.contains("personal/kiosk is a copy") == true, "copy: in words")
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

// MARK: - Random stories

/// Repos come, move, get copied and go, Claude saves in them, and the owner presses what the page
/// offers. After each step, by the rule: a project has the notes that its own settings lead to, or that
/// nobody's do; only the owner takes them to another main folder; and no note is in two places or lost.
private func notesRandomChecks(seeds: Range<UInt64>, steps: Int) throws {
    let paths = ["work", "personal"].flatMap { main in ["a", "b", "c"].map { main + "/" + $0 } }, manager = FileManager.default
    func main(_ project: String) -> String { String(project.prefix { $0 != "/" }) }

    for seed in seeds {
        var dice = Dice(state: seed), story: [String] = [], wrong: [String] = []
        let move = try MadeUpMove.world(), made = move.made
        // Which repo is where, a copy by the number of its first, and what the owner has said.
        var repos: [String: Int] = [:], count = 0, writtenAt: [String: String] = [:]
        var mains: [String: String] = [:], owners: [String: Set<Int>] = [:], seen: [String: Set<String>] = [:]
        func leadsTo(_ project: String) -> String? { NotesSetting.notesFolder(in: move.at(project)).map { ($0 as NSString).lastPathComponent } }
        func notes(in folder: URL) -> Set<String> {
            Set(ClaudeNotes.files(in: folder).filter(Note.isNote).flatMap { file in (made.text(folder.appendingPathComponent(file)) ?? "").split(separator: " ").filter { $0.hasPrefix("note#") }.map(String.init) })
        }

        for (id, project) in ["work/a", "work/b", "personal/a"].enumerated() {
            try made.project(project, isRepo: false)
            try made.keep(["first.md": "note#first\(id) "], for: move.at(project))
            _ = try move.mover.move(move.from(move.at(project)), to: project)
            let place = move.places.first { $0.value.project == project }!.key
            (repos[project], mains[place], owners[place], seen[place], count) = (id, main(project), [id], notes(in: move.kept(place)), id + 1)
        }
        for step in 0..<steps {
            let free = paths.filter { repos[$0] == nil }.randomElement(using: &dice), here = repos.keys.sorted().randomElement(using: &dice)
            let page = NotesLook.read(move.mover), settled = NotesPlaces.current(in: made.data, root: made.root).places.filter { $0.value.was == nil }
            var pressed: String?
            switch Int.random(in: 0..<20, using: &dice) {
            case 0, 1:
                guard let free else { continue }
                try made.project(free, isRepo: false)
                (repos[free], count) = (count, count + 1)
                story.append("new \(free)")
            case 2, 3, 4, 5:
                guard let free, let here else { continue }
                try move.drag(here, to: free)
                (repos[free], repos[here]) = (repos[here], nil)
                story.append("drag \(here) \(free)")
            case 6:
                guard let free, let here else { continue }
                try manager.copyItem(atPath: move.at(here), toPath: move.at(free))
                repos[free] = repos[here]
                story.append("copy \(here) \(free)")
            case 7:
                guard let here else { continue }
                try move.delete(here)
                repos[here] = nil
                story.append("delete \(here)")
            case 8, 9:
                guard let free, let here else { continue }
                let moving = settled.filter { name, place in place.project == here && (leadsTo(here) == name || !repos.keys.contains { leadsTo($0) == name }) }
                _ = try FolderMoves.perform(MoveRequest(item: here, newParent: main(free), newName: (free as NSString).lastPathComponent), root: made.root, outDirectory: made.data, arrangement: nil, notes: move.mover)
                (repos[free], repos[here]) = (repos[here], nil)
                for name in moving.keys { mains[name] = main(free) }
                story.append("move \(here) \(free)")
            case 10, 11, 12:
                guard let here else { continue }
                let id = "note#\(step < 10 ? "0" : "")\(step)", folder = leadsTo(here).map { move.kept($0) } ?? made.claude(move.at(here))
                try move.later("---\nname: n\(step)\ndescription: \(id) \n---\nText", folder.appendingPathComponent("n\(Int.random(in: 0..<3, using: &dice))-\(step).md"))
                writtenAt[id] = leadsTo(here) == nil ? here : ""
                story.append("write \(id) in \(here)")
            case 13, 14:
                let choices = page.rows.filter { NotesPage.canMove($0) && NotesPage.project(of: $0).map { repos[$0] != nil } == true }
                guard let row = choices.randomElement(using: &dice), let project = NotesPage.project(of: row) else { continue }
                _ = try move.mover.move(row.sources, to: project)
                pressed = move.places.first { $0.value.project == project }?.key
                if let pressed { (mains[pressed], owners[pressed]) = (main(project), (owners[pressed] ?? []).union([repos[project]!])) }
                story.append("press move \(row.title) \(project)")
            case 15, 16, 17:
                guard let row = page.rows.filter({ if case .unclaimed = $0.state { true } else { false } }).randomElement(using: &dice), case .unclaimed(let place, _) = row.state,
                      let project = page.projects.randomElement(using: &dice) else { continue }
                // Refused for one that has notes of its own.
                guard (try? move.mover.give(place, to: project)) != nil else { continue }
                (mains[place], owners[place]) = (main(project), [repos[project]!])
                story.append("give \(place) \(project)")
            default:
                guard let row = page.rows.filter({ if case .kept = $0.state { true } else { false } }).randomElement(using: &dice), case .kept(let place) = row.state else { continue }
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
                let holders = repos.keys.filter { leadsTo($0) == name }, inIt = notes(in: move.kept(name))
                all += inIt
                if place.was == nil {
                    if !holders.isEmpty && !holders.contains(place.project) { say("\(name) is \(place.project)'s, but \(holders) have the line") }
                    if let other = leadsTo(place.project), other != name { say("\(name) is \(place.project)'s, whose line leads to \(other)") }
                    if mains[name] != main(place.project) { say("\(name) went to \(place.project) by itself") }
                    if holders.contains(place.project), owners[name]?.contains(repos[place.project]!) != true { say("\(name) is another repo's") }
                } else if holders.contains(place.lastProject) { say("\(name) is nobody's, though its repo is where it was") }
                for id in inIt.subtracting(seen[name] ?? []) where pressed != name {
                    if let path = writtenAt[id], !path.isEmpty, path != place.project { say("\(id) of \(path) came to \(name) by itself") }
                }
                seen[name] = inIt
            }
            if Set(all).count != all.count { say("a note is in two places") }
            let settledNow = move.places.values.filter { $0.was == nil }.map(\.project)
            if Set(settledNow).count != settledNow.count { say("two places are one project's") }
        }

        // What sessions and backups have at the end.
        let last = move.places
        for project in repos.keys.sorted() {
            let own = last.first { $0.value.project == project }?.key, said = try move.say(in: project)
            for name in last.keys where name != own {
                if notes(in: move.kept(name)).contains(where: said.contains) { wrong.append("\(project) is given \(name)'s, after \(story.joined(separator: ", "))") }
            }
        }
        for graph in ["work", "personal"] {
            let text = try move.backup(graph).text
            for (name, place) in last where place.was != nil || main(place.project) != graph {
                if notes(in: move.kept(name)).contains(where: { text.contains($0) }) { wrong.append("\(graph)'s backup has \(name)'s, after \(story.joined(separator: ", "))") }
            }
        }
        var everywhere = ""
        for case let file as String in manager.enumerator(atPath: made.base.path) ?? .init() where file.hasSuffix(".md") { everywhere += made.text(made.base.appendingPathComponent(file)) ?? "" }
        for id in writtenAt.keys where !everywhere.contains(id) { wrong.append("\(id) is lost, after \(story.joined(separator: ", "))") }
        check(wrong.isEmpty, "whose, random story \(seed)\(wrong.isEmpty ? "" : ": \(wrong[0])")")
    }
}
