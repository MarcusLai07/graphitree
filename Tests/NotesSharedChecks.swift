import Foundation

// Checks for the one rule about whose a folder of Claude's notes is. Claude names it after a path with `/`
// and `-` written the same, so more than one place can have it. It's surely a project's only when that
// project, or its worktree, is the only place on the disk with that name. Everything that happens without
// the owner asks this: serving, late notes and restoring. Called from main.swift.

private func labels(_ folders: String...) -> FolderMap { FolderMap(folders: folders.map { FolderLabel(path: $0, purpose: .work, holdsProjects: true) }) }

private func words(_ move: MadeUpMove, _ project: String) -> NotesWhenServed { NotesPage.whenServed(NotesLook.read(move.mover, isForServing: true), project: project) }

func notesSharedChecks() throws {
    let manager = FileManager.default
    func fresh(_ folders: String...) throws -> (move: MadeUpMove, at: (String) -> String) {
        let move = try MadeUpMove()
        try FolderFile.save(FolderMap(folders: folders.map { FolderLabel(path: $0, purpose: .work, holdsProjects: true) }), to: move.made.data)
        return (move, { move.made.root + "/" + $0 })
    }
    func said(_ move: MadeUpMove, _ row: String) -> NotesRow? { NotesLook.read(move.mover).rows.first { $0.title == row } }

    // Another project comes later, and Claude keeps its notes in the same folder.
    let (late, at) = try fresh("home", "home-acme")
    try late.made.project("home/acme-shop")
    try late.made.keep(["paint.md": "Blue."], for: at("home/acme-shop"))
    expectEqual(try late.mover.moveForServing("home/acme-shop"), 1, "shared: a project that has the name to itself is served with its notes")
    try late.later("Fridays.", late.made.claude(at("home/acme-shop")).appendingPathComponent("late.md"))
    expectEqual(late.mover.bringLateNotes().brought, 1, "shared: and what a running session saves there comes too")
    try late.made.project("home-acme/shop")
    try late.later("The client's prices.", late.made.claude(at("home-acme/shop")).appendingPathComponent("prices.md"))
    expectEqual(late.mover.bringLateNotes().brought, 0, "shared: once another project has the name too, nothing comes by itself")
    check(late.made.text(late.kept("acme-shop/prices.md")) == nil, "shared: so the client's note isn't in the personal place")
    if let row = said(late, "home-acme/shop") {
        expectEqual(row.count, 1, "shared: it waits on the page")
        for (what, text) in [("Move", NotesPage.askMove(row, to: "home-acme/shop")), ("Move All", NotesPage.askMoveAll([row]))] {
            check(text.contains("home-acme/shop and home/acme-shop") && !text.contains("If another repo was there"), "shared: \(what) says that both save there now: \(text)")
        }
    } else { check(false, "shared: it waits on the page") }
    // The doubt stays when the other one goes, because its note is still there.
    try manager.removeItem(atPath: at("home-acme"))
    expectEqual(late.mover.bringLateNotes().brought, 0, "shared: nor does it come once the other project is gone")
    check(said(late, "home/acme-shop").flatMap { NotesPage.waiting($0) }?.hasPrefix("1 more with Claude") == true, "shared: it still waits")

    // The owner's Move takes what's there, and says nothing about what comes after.
    let (pressed, on) = try fresh("home", "home-acme")
    try pressed.made.project("home/acme-shop"); try pressed.made.project("home-acme/shop")
    try pressed.made.keep(["paint.md": "Blue."], for: on("home/acme-shop"))
    expectEqual(try pressed.mover.move(pressed.from(on("home/acme-shop")), to: "home/acme-shop"), 1, "shared: Move takes them where the owner says")
    try pressed.later("The client's prices.", pressed.made.claude(on("home-acme/shop")).appendingPathComponent("prices.md"))
    expectEqual(pressed.mover.bringLateNotes().brought, 0, "shared: and later ones wait again")

    // A backup.
    let saved = { (project: String) in NotesBackup.Saved(project: project, files: ["old.md": Data("From the backup.\n".utf8)]) }
    let (back, to) = try fresh("home", "home-acme")
    try back.made.project("home/acme-shop"); try back.made.project("home-acme/shop")
    try back.made.keep(["prices.md": "The client's."], for: to("home-acme/shop"))
    expectEqual(try back.mover.restore([saved("home/acme-shop")]).added, 1, "shared: a backup's notes come back")
    check(back.made.text(back.kept("acme-shop/old.md")) != nil && back.made.text(back.kept("acme-shop/prices.md")) == nil, "shared: without what's in the folder that another project has too")
    let (moved, there) = try fresh("work", "personal")
    try moved.made.project("work/shop"); try manager.createDirectory(atPath: there("personal"), withIntermediateDirectories: true)
    try moved.made.keep(["mine.md": "The first shop's."], for: there("work/shop"))
    _ = try FolderMoves.perform(MoveRequest(item: "work/shop", newParent: "personal"), root: moved.made.root, outDirectory: moved.made.data, arrangement: nil)
    try moved.made.project("work/shop")
    expectEqual(try moved.mover.restore([saved("work/shop")]).added, 1, "shared: a backup's notes come back where another repo was")
    check(moved.made.text(moved.kept("shop/mine.md")) == nil, "shared: without that one's")

    // A subfolder has the name of a repo that's gone. Sessions in a repo's subfolder save under the repo's own.
    let (gone, was) = try fresh("home", "home-acme", "work")
    try gone.made.project("home/acme")
    try manager.createDirectory(atPath: was("home/acme/api"), withIntermediateDirectories: true)
    try gone.made.keep(["prices.md": "The client's."], for: was("home-acme/api"))
    try gone.made.keep(["paint.md": "Blue."], for: was("home/acme"))
    expectEqual(words(gone, "home/acme"), .moves(1), "shared: a subfolder's name isn't enough to count its notes")
    expectEqual(try gone.mover.moveForServing("home/acme"), 1, "shared: nor to move them")
    expectEqual(said(gone, "home/acme").flatMap { NotesPage.waiting($0) }, "1 more with Claude, from home/acme/api", "shared: they wait, with where they seem to be from")

    // A repo in another project, or a folder in one that's in no git at all: Claude saves under its own path.
    for nested in [true, false] {
        let (two, of) = try fresh("acme", "acme-web"), what = nested ? "a repo in a project" : "a folder that's in no git"
        try two.made.project("acme/web", isRepo: false)
        try two.made.project("acme/web/app", isRepo: nested)
        try two.made.project("acme-web/app")
        try two.made.keep(["rates.md": "What acme pays."], for: of("acme/web/app"))
        guard case .stays(let why) = words(two, "acme-web/app") else { check(false, "shared: \(what) has the name too: \(words(two, "acme-web/app"))"); continue }
        check(why.contains("acme/web/app and acme-web/app") || why.contains("acme-web/app and acme/web/app"), "shared: \(what) has the name too, and it's said: \(why)")
        check((try? two.mover.moveForServing("acme-web/app")) == nil && two.places.isEmpty, "shared: so serving doesn't take the notes of \(what)")
    }
    // In a repo, it's the repo's.
    let (mono, its2) = try fresh("acme", "acme-web")
    try mono.made.project("acme/web"); try mono.made.project("acme/web/app", isRepo: false); try mono.made.project("acme-web/app")
    try mono.made.keep(["rates.md": "What acme-web pays."], for: its2("acme-web/app"))
    expectEqual(try mono.mover.moveForServing("acme-web/app"), 1, "shared: a folder in a repo saves under the repo's name, so it's in nobody's way")

    // The disk takes `Web-App` and `web-app` for one.
    let (capitals, by2) = try fresh("Acme", "acme-web")
    try capitals.made.project("acme-web/app"); try capitals.made.project("Acme/Web-App")
    try capitals.made.keep(["rates.md": "What acme-web pays."], for: by2("acme-web/app"))
    for project in ["Acme/Web-App", "acme-web/app"] {
        guard case .stays = words(capitals, project) else { check(false, "shared: names that differ in capitals are one to the disk: \(project) \(words(capitals, project))"); continue }
        check((try? capitals.mover.moveForServing(project)) == nil && capitals.places.isEmpty, "shared: names that differ in capitals are one to the disk: \(project)")
    }

    // What Graphitree moved away had a repo in it, whose notes are still in the folder of that name.
    let (away, from) = try fresh("acme", "acme-web", "past")
    try away.made.project("acme/web", isRepo: false); try away.made.project("acme/web/app"); try away.made.project("past/x")
    try away.made.project("acme/shop"); try away.made.project("acme/shop-app")
    try away.made.keep(["rates.md": "What acme pays."], for: from("acme/web/app"))
    try away.made.keep(["paint.md": "Blue."], for: from("acme/shop-app"))
    for item in ["acme/web", "acme/shop"] { _ = try FolderMoves.perform(MoveRequest(item: item, newParent: "past"), root: away.made.root, outDirectory: away.made.data, arrangement: nil) }
    try away.made.project("acme-web/app")
    _ = try? away.mover.moveForServing("acme-web/app")
    check(away.made.text(away.kept("app/rates.md")) == nil, "shared: the notes of a repo that moved along with its folder aren't taken")
    expectEqual(try away.mover.moveForServing("acme/shop-app"), 1, "shared: and a project isn't held up because one with a shorter name moved")

    // A link to another project is that one by another name.
    let (link, of) = try fresh("home", "work")
    try link.made.project("work/till")
    try link.made.keep(["cash.md": "Cash only."], for: of("work/till"))
    try manager.createDirectory(atPath: of("home"), withIntermediateDirectories: true)
    try manager.createSymbolicLink(atPath: of("home/till"), withDestinationPath: of("work/till"))
    expectEqual([words(link, "home/till"), words(link, "work/till")], [.here, .moves(1)], "shared: a link's notes are those of the project it leads to")
    expectEqual(try link.mover.moveForServing("home/till"), 0, "shared: so serving the link takes none")
    check(link.places.isEmpty, "shared: and makes no place for it")
    try check(link.mover.restore([saved("home/till")]).problems.count == 1 && link.places.isEmpty, "shared: nor does a backup")
    expectEqual(try link.mover.moveForServing("work/till"), 1, "shared: then the project gets its own")

    // A folder of projects can have a project's name, and so can a repo beside the projects folder.
    let (group, by) = try fresh("home", "home-acme")
    try group.made.project("home/acme"); try manager.createDirectory(atPath: by("home-acme"), withIntermediateDirectories: true)
    try group.made.keep(["plan.md": "From a session in the client's folder."], for: by("home-acme"))
    guard case .stays(let why) = words(group, "home/acme") else { check(false, "shared: a folder of projects with the same name is said"); return }
    check(why.contains("home-acme and home/acme"), "shared: a folder of projects with the same name is said: \(why)")
    check((try? group.mover.moveForServing("home/acme")) == nil && group.places.isEmpty, "shared: and nothing moves")
    let (beside, inside) = try fresh("old")
    try beside.made.project("old/shop")
    try manager.createDirectory(atPath: beside.made.root + "-old/shop/.git", withIntermediateDirectories: true)
    try beside.made.keep(["secret.md": "The other one's."], for: beside.made.root + "-old/shop")
    guard case .stays(let other) = words(beside, "old/shop") else { check(false, "shared: a repo beside the projects folder is said"); return }
    check(other.contains("old/shop") && other.contains("-old/shop"), "shared: a repo beside the projects folder is said: \(other)")
    check((try? beside.mover.moveForServing("old/shop")) == nil && NotesSetting.notesFolder(in: inside("old/shop")) == nil, "shared: and nothing moves there either")

    // What a row suggests for notes from a folder that's gone hides no problem of that project's.
    let (asked, its) = try fresh("work", "past")
    let shop = try asked.made.project("work/shop")
    try asked.made.keep(["old.md": "Old."], for: its("past/shop"))
    try asked.made.write("{}", to: URL(fileURLWithPath: shop + "/.claude/settings.local.json"))
    try asked.made.git(shop, "add", "-f", ".claude/settings.local.json")
    guard case .stays = words(asked, "work/shop") else { check(false, "shared: a project that a gone folder's notes may go to has its problem said: \(words(asked, "work/shop"))"); return }
    check((try? asked.mover.moveForServing("work/shop")) == nil, "shared: as serving says")

    // Whatever fails, a first time leaves no folder behind that would look like lost notes.
    let (broken, of2) = try fresh("work")
    try broken.made.project("work/shop")
    try broken.made.keep(["a.md": "A."], for: of2("work/shop"))
    try manager.createSymbolicLink(atPath: broken.made.claude(of2("work/shop")).appendingPathComponent("b.md").path, withDestinationPath: "/nowhere/b.md")
    check((try? broken.mover.moveForServing("work/shop")) == nil, "shared: a note that can't be read stops it")
    check(!manager.fileExists(atPath: NotesPlaces.folder(in: broken.made.data).path), "shared: and leaves no notes folder")

    try notesSharedRandomChecks(seeds: 1..<120, steps: 30)
}

/// Places that share one of Claude's names come and go, sessions save in them, and projects are served and
/// restored. By who wrote each note, which nothing in Graphitree knows: none comes to a project by itself
/// that another one wrote, except from one that was gone before the project was served, which leaves no
/// trace. A project that has its name to itself gets all of its own, and is never refused.
private func notesSharedRandomChecks(seeds: Range<UInt64>, steps: Int) throws {
    let manager = FileManager.default
    var wrong: [String] = [], served = 0, refused = 0, waited = 0
    for seed in seeds {
        var dice = Dice(state: seed), story: [String] = []
        let move = try MadeUpMove(), made = move.made, root = made.root
        try FolderFile.save(labels("a", "a-b", "z"), to: made.data)
        // The first three and the last are all `a-b-c` to Claude. In half of them `a/b` is a repo, and then
        // sessions in a folder of it save under `a-b`, unless that folder is a repo too.
        let one = "a/b-c", two = "a-b/c", sub = "a/b/c", outside = "~/Code-a/b-c"
        func at(_ place: String) -> String { place == outside ? root + "-a/b-c" : root + "/" + place }
        let isInRepo = seed.isMultiple(of: 2)
        try made.project("a/b", isRepo: isInRepo); try made.project("z/d", isRepo: false)
        /// What's at `one`: a project, or a worktree or link of another.
        enum Kind: Equatable { case project, worktree(String), link }
        var kind: Kind?, writers: [String: (project: String, step: Int, place: String, made: Int)] = [:], madeAt: [String: Int] = [:], since: [String: Int] = [:], seen: [String: Set<String>] = [:], shared: Set<String> = [], cameHere: [String: Set<String>] = [:]
        /// Which repo is at a path. One that's made there again is another one.
        func which(_ project: String) -> String { "\(project), made at \(madeAt[project] ?? 0)" }
        func isThere(_ place: String) -> Bool { manager.fileExists(atPath: at(place)) }
        func savesInSub() -> Bool { isThere(sub) && (!isInRepo || isThere(sub + "/.git")) }
        /// Whose sessions can save in the folder of a place's name now.
        func owners(_ place: String) -> Set<String> {
            var all: Set<String> = []
            if ClaudeNotes.folderName(for: at(place)) == ClaudeNotes.folderName(for: at(one)) {
                if kind == .project { all.insert(one) } else if case .worktree(let repo) = kind { all.insert(repo) }
                for other in [two, outside] where isThere(other) { all.insert(other) }
                if savesInSub() { all.insert(sub) }
            } else {
                all.insert(place)
                if place == "a/b", isThere("a-b") { all.insert("a-b") }
            }
            return all
        }
        /// A worktree or a link that has the name too: whose the notes are is asked, and nothing comes by itself.
        func isAsked(_ project: String) -> Bool {
            let all = owners(one).union(kind == .link ? [one] : [])
            return all.count > 1 && all.contains(project)
        }
        func ids(_ folder: URL) -> Set<String> { Set(ClaudeNotes.files(in: folder).filter(Note.isNote).compactMap { file in made.text(folder.appendingPathComponent(file))?.split(separator: " ").first { $0.hasPrefix("note#") }.map(String.init) }) }

        for step in 0..<steps {
            let projects = ["a/b", "z/d"] + (kind == nil ? [] : [one]) + (isThere(two) ? [two] : [])
            func say(_ what: String) { wrong.append("\(seed): \(what), after \(story.joined(separator: ", "))") }
            switch Int.random(in: 0..<20, using: &dice) {
            case 0, 1, 2:
                if kind != nil { try manager.removeItem(atPath: at(one)); (kind, story) = (nil, story + ["remove \(one)"]); break }
                kind = [Kind.project, .project, .worktree("a/b"), .worktree("z/d"), .link].randomElement(using: &dice)!
                if kind == .link { try manager.createSymbolicLink(atPath: at(one), withDestinationPath: at("z/d")) } else { try made.project(one, isRepo: false) }
                if case .worktree(let repo) = kind { try made.write("gitdir: \(at(repo))/.git/worktrees/b-c\n", to: URL(fileURLWithPath: at(one) + "/.git")) }
                madeAt[one] = step
                story.append("\(kind!) at \(one)")
            case 3, 4:
                if isThere(two) { try manager.removeItem(atPath: at("a-b")) } else { try made.project(two, isRepo: false) }
                madeAt[two] = step
                story.append("\(isThere(two) ? "make" : "remove") \(two)")
            case 5, 6:
                let place = Bool.random(using: &dice) ? sub : outside
                if isThere(place) { try manager.removeItem(atPath: at(place)) } else { try manager.createDirectory(atPath: at(place) + (place == outside || Bool.random(using: &dice) ? "/.git" : ""), withIntermediateDirectories: true) }
                madeAt[place] = step
                story.append("\(isThere(place) ? "make" : "remove") \(place)")
            case 7, 8, 9, 10, 11:
                let place = (projects + (isThere(outside) ? [outside] : []) + (savesInSub() ? [sub] : [])).filter { $0 != one || kind != .link }.randomElement(using: &dice)!
                var writer = place
                if place == one, case .worktree(let repo) = kind { writer = repo }
                // With its line, it saves in Graphitree.
                guard NotesSetting.notesFolder(in: at(place)) == nil else { continue }
                writers["note#\(step)"] = (writer, step, place, madeAt[place] ?? 0)
                try move.later("note#\(step) \n", made.claude(at(place)).appendingPathComponent("n\(step).md"))
                story.append("\(place) writes note#\(step)")
            case 12, 13, 14, 15, 16:
                let project = projects.randomElement(using: &dice)!, isGuest = project == one && kind != .project
                let had = move.places.values.contains { $0.project == project }, waiting = ids(made.claude(at(project))).subtracting(seen.values.flatMap { $0 })
                let isKnown = cameHere[ClaudeNotes.folderName(for: at(project))]?.subtracting([which(project)]).isEmpty == false
                story.append("serve \(project)")
                do {
                    _ = try move.mover.moveForServing(project)
                    let place = move.places.first { $0.value.project == project }
                    if isGuest { if !had, place != nil { say("\(project) has a place of its own") }; break }
                    guard let place else { say("\(project) has no place"); break }
                    guard !had else { break }
                    (since[project], served) = (step, served + 1)
                    let got = ids(move.kept(place.key))
                    if owners(project) == [project], !isKnown, !waiting.isSubset(of: got) { say("\(project) didn't get \(waiting.subtracting(got))") }
                    // The line hides what stays in its own folder.
                    if !waiting.isSubset(of: got) { say("\(waiting.subtracting(got)) are hidden from Claude") }
                } catch {
                    refused += 1
                    if owners(project) == [project], !isKnown, !isAsked(project), !shared.contains(project) { say("\(project) is refused: \(error.localizedDescription)") }
                    if NotesSetting.notesFolder(in: at(project)) != nil { say("\(project) has the line, though it was refused") }
                }
            case 17:
                guard let project = projects.filter({ project in !move.places.values.contains { $0.project == project } }).randomElement(using: &dice) else { continue }
                _ = try move.mover.restore([.init(project: project, files: ["saved.md": Data("From a backup.\n".utf8)])])
                if move.places.values.contains(where: { $0.project == project }) { since[project] = step }
                story.append("restore \(project)")
            case 18:
                guard let (name, place) = move.places.sorted(by: { $0.key < $1.key }).randomElement(using: &dice) else { continue }
                // Refused when another repo is in its place, until the owner says whose they are.
                guard (try? move.mover.putBack(name)) != nil else { continue }
                (since[place.project], seen[name]) = (nil, nil)
                // Claude has them under that name now.
                cameHere[ClaudeNotes.folderName(for: at(place.project)), default: []].insert(which(place.project))
                story.append("put back \(place.project)")
            default: story.append("look")
            }
            _ = move.mover.bringLateNotes()
            for (name, place) in move.places {
                for folder in place.cameFrom.keys { cameHere[folder, default: []].insert(which(place.project)) }
                let inIt = ids(move.kept(name))
                for id in inIt.subtracting(seen[name] ?? []) {
                    guard let writer = writers[id], writer.project != place.project else { continue }
                    let isGone = !isThere(writer.place) || madeAt[writer.place] ?? 0 != writer.made
                    if !isGone || writer.step > since[place.project] ?? .max { say("\(id) of \(writer.project) came to \(place.project)") }
                }
                seen[name] = inIt
                if owners(place.project) != [place.project] { shared.insert(place.project) }
                if !ids(made.claude(at(place.project))).subtracting(seen.values.flatMap { $0 }).isEmpty { waited += 1 }
            }
        }
    }
    check(served > 100 && refused > 20 && waited > 20, "shared, at random: enough was served, refused and left waiting: \(served), \(refused), \(waited)")
    check(wrong.isEmpty, "shared, at random: no project gets another's notes by itself, and each gets its own: \(wrong.count) wrong, such as \(wrong.min { $0.count < $1.count } ?? "")")
}
