import Foundation

// Checks for which notes go in which graph's backup, and for bringing them back. Called from main.swift.

func notesBackupChecks() throws {
    let kept = try KeptNotes(), made = kept.made
    func set(_ ticks: [String: [String]]) throws {
        try GraphPlans.save([("h", "Home", ["home"]), ("w", "Work", ["work", "jobs"])].map { id, name, folders in
            GraphPlan(id: id, name: name, areaIDs: folders, backup: BackupPlan(destination: .local, notesFrom: ticks[id] ?? []), isHome: id == "h")
        }, to: made.data)
    }
    func bundle(_ graph: String) throws -> BackupBundle {
        try BackupContents.build(graphID: graph, arrangement: BackupJob.arrangement(outDirectory: made.data), outDirectory: made.data)
    }
    func notes(_ graph: String) throws -> [String] { try bundle(graph).files.keys.filter { $0.hasPrefix("notes/") }.sorted() }
    func whole(_ bundle: BackupBundle) -> String { bundle.files.values.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") }

    // MARK: Nothing until it's ticked

    try set([:])
    let without = try ["h", "w"].map { try bundle($0) }
    try check(notes("h").isEmpty && notes("w").isEmpty, "notes backup: with no tick, no notes go in")
    let record = NotesPlaces.url(made.data), parked = made.base.appendingPathComponent("places.json")
    try FileManager.default.moveItem(at: record, to: parked)
    expectEqual(try ["h", "w"].map { try bundle($0).files }, without.map(\.files), "notes backup: and every byte is as when none are kept")
    try FileManager.default.moveItem(at: parked, to: record)
    check(!without.contains { whole($0).contains("notesFrom") || whole($0).contains("notes/") }, "notes backup: also in graphs.json and the README")

    // MARK: A ticked folder

    try set(["h": ["home"]])
    expectEqual(try notes("h"), ["notes/blog/MEMORY.md", "notes/blog/blog-deploy.md", "notes/garden/MEMORY.md", "notes/garden/garden-deploy.md", "notes/places.json"], "notes backup: a ticked folder's projects go in")
    expectEqual(try notes("w"), [], "notes backup: and only in its own graph's")
    let home = try bundle("h"), places = try NotesPlaces.read(home.files["notes/places.json"]!)
    expectEqual(places.places, ["blog": .init(project: "home/blog"), "garden": .init(project: "home/garden")], "notes backup: the record has only those, and nothing of this Mac's")
    check(text(home, "README.md").contains("`notes/`") && home.items.contains { $0.isSaved && $0.title == "Notes" && $0.detail.contains("2 notes") }, "notes backup: the README and the page say so")
    check(text(home, GraphPlans.fileName).contains("\"notesFrom\"") && home.fingerprint != without[0].fingerprint, "notes backup: the tick is in the backup too")
    let garden = kept.folder("home/garden")
    try made.write("---\nname: roses\ndescription: Cut in March\n---\nHard.", to: garden.appendingPathComponent("roses.md"))
    let grown = try bundle("h")
    check(grown.fingerprint != home.fingerprint && grown.files["notes/garden/roses.md"] != nil, "notes backup: a new note changes what a backup holds, so one is due")
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_900_000_000)], ofItemAtPath: garden.appendingPathComponent("roses.md").path)
    expectEqual(QuietBackups.lastSaved(in: made.data), Date(timeIntervalSince1970: 1_900_000_000), "notes backup: and the quiet look sees it")

    // MARK: What Review shows

    let mirror = made.base.appendingPathComponent("mirror", isDirectory: true)
    try FileManager.default.createDirectory(at: mirror.appendingPathComponent(".git"), withIntermediateDirectories: true)
    func review(_ bundle: BackupBundle) -> [String] { BackupDiff.lines(bundle: bundle, mirror: mirror).filter { $0.path.hasPrefix("notes/") }.map { "\($0.status) \($0.path) \($0.detail.components(separatedBy: " · ")[0])" } }
    expectEqual(review(home).prefix(2), ["A notes/blog/ 2 new", "A notes/garden/ 2 new"], "notes backup: Review has a line for each project's notes")
    for (file, data) in home.files {
        try FileManager.default.createDirectory(at: mirror.appendingPathComponent(file).deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: mirror.appendingPathComponent(file))
    }
    try made.write("Old.", to: mirror.appendingPathComponent("notes/garden/old.md"))
    expectEqual(review(grown), ["A notes/garden/ 1 new, 1 no longer saved"], "notes backup: with what's new and what goes")
    expectEqual(review(without[0]).first, "D notes/blog/ 2 files, no longer saved. The repo's history keeps them.", "notes backup: and says that the history keeps what's unticked")

    // MARK: What's left out of a ticked folder

    let key = "sk-" + "ant-api03-" + String(repeating: "aB3", count: 14)
    try made.write("# Garden\nThe portal's in work/shop too.\n- [garden-deploy](garden-deploy.md) — on Sundays\n- [key](key.md) — the key\n- [other](other.md) — another's\n- [gone](gone.md) — not there\n", to: garden.appendingPathComponent(NotesIndex.fileName))
    try made.write("---\nname: key\ndescription: the key\n---\nUse \(key).", to: garden.appendingPathComponent("key.md"))
    try made.write("---\nname: other\ndescription: another's\n---\nCopied from work/shop.", to: garden.appendingPathComponent("other.md"))
    try made.write("The same as Acme-Portal has.", to: garden.appendingPathComponent("bare.md"))
    try made.write("Go to the shop, and mind the till.", to: garden.appendingPathComponent("plain.md"))
    try made.project("jobs/acme-portal")
    try FileManager.default.createSymbolicLink(at: garden.appendingPathComponent("link.md"), withDestinationURL: kept.folder("work/shop").appendingPathComponent("rounding.md"))
    try Data([0xff, 0xfe, 0x00]).write(to: garden.appendingPathComponent("photo.png"))
    let careful = try bundle("h"), left = careful.notesLeftOut
    expectEqual(careful.files.keys.filter { $0.hasPrefix("notes/garden/") }.sorted(), ["MEMORY.md", "garden-deploy.md", "plain.md", "roses.md"].map { "notes/garden/" + $0 }, "notes backup: a key, another graph's project, a link and a picture stay out")
    check(left.contains { $0.hasPrefix("garden/key.md") && $0.contains("key or password") } && left.contains { $0.hasPrefix("garden/other.md") && $0.contains("another graph") } && left.contains { $0.hasPrefix("garden/bare.md") } && left.contains { $0.hasPrefix("garden/link.md") } && left.contains { $0.hasPrefix("garden/photo.png") }, "notes backup: each is named, with why: \(left)")
    expectEqual(text(careful, "notes/garden/MEMORY.md"), "# Garden\n- [garden-deploy](garden-deploy.md) — on Sundays\n", "notes backup: the list has only the lines of what's in it")
    check(!whole(careful).contains(key) && !whole(careful).contains("work/shop") && !left.joined().contains(key), "notes backup: nothing of those is anywhere in it")
    try made.write("1. [key](key.md) the title of it\n| [other](other.md) | its title |\n- [plain](plain.md), and see [bare](bare.md)\n- [roses](roses.md) after [[other]]\n- [garden-deploy](garden-deploy.md)\n", to: garden.appendingPathComponent(NotesIndex.fileName))
    expectEqual(text(try bundle("h"), "notes/garden/MEMORY.md"), "- [garden-deploy](garden-deploy.md)\n", "notes backup: no line that leads to one left out goes in, whatever its shape")
    try made.write("---\nname: deploy\ndescription: the key\n---\nUse \(key).", to: garden.appendingPathComponent("deploy.md"))
    try made.write("- [deploy](./deploy.md)\n- [garden-deploy](garden-deploy.md), not deploy.md\n- [garden-deploy](garden-deploy.md)\n", to: garden.appendingPathComponent(NotesIndex.fileName))
    expectEqual(text(try bundle("h"), "notes/garden/MEMORY.md"), "- [garden-deploy](garden-deploy.md)\n", "notes backup: a note whose name only ends like one left out keeps its line")
    for file in ["deploy.md", "key.md", "other.md", "bare.md", "link.md", "photo.png"] { try FileManager.default.removeItem(at: garden.appendingPathComponent(file)) }

    // MARK: Whose

    try set(["h": ["home", NotesBackup.general], "w": ["work"]])
    expectEqual(try notes("w").filter { !$0.hasSuffix("MEMORY.md") }, ["notes/places.json", "notes/shop/crash-after-deploy.md", "notes/shop/rounding.md", "notes/till/till-deploy.md"], "notes backup: work's go to work's, without the client's")
    try check(notes("h").contains("notes/general/general-deploy.md"), "notes backup: the general ones where they're ticked")
    try check(!(notes("h") + notes("w")).contains { $0.contains("lab") }, "notes backup: a project in no graph is in neither")
    try made.project("home/general")
    try kept.keep("home/general", [("general-repo", "A repo called general", "Its own words.")])
    try set(["h": ["home"]])
    try check(!notes("h").contains { $0.hasPrefix("notes/general/") } && notes("h").contains("notes/general-home/general-repo.md"), "notes backup: a repo called general isn't the general notes")
    var map = FolderFile.load(from: made.data)!
    map.placement["work/till"] = .area("home")
    try FolderFile.save(map, to: made.data)
    let strayed = try bundle("h")
    check(!strayed.files.keys.contains { $0.contains("till") } && strayed.notesLeftOut.contains { $0.contains("work/till") }, "notes backup: a project of a work folder that you put at home keeps its notes here, and it says so")
    try set([:])
    try check(bundle("h").notesLeftOut.contains { $0.contains("work/till") }, "notes backup: also with nothing ticked, because no tick is offered for it")
    try kept.label([("jobs", .client), ("home", .personal)])
    var bare = FolderFile.load(from: made.data)!
    bare.placement["work/till"] = .area("home")
    try FolderFile.save(bare, to: made.data)
    try set(["h": ["home"]])
    let unlabelled = try bundle("h")
    check(!unlabelled.files.keys.contains { $0.contains("till") } && unlabelled.notesLeftOut.contains { $0.contains("work has no label") }, "notes backup: nor from a folder without a label, which can be anyone's: \(unlabelled.notesLeftOut)")
    map.placement["work/till"] = nil
    map.placement["home/blog"] = .area("work")
    try FolderFile.save(map, to: made.data)
    try check(try !notes("h").contains { $0.contains("blog") } && notes("w").isEmpty, "notes backup: one you put with work leaves home's backup, and waits for work's tick")
    map.placement["home/blog"] = nil
    try FolderFile.save(map, to: made.data)

    // The rows to tick.
    let owners = DecisionOwners(arrangement: BackupJob.arrangement(outDirectory: made.data), map: map, plans: GraphPlans.load(from: made.data))
    expectEqual(NotesBackup.folders(for: GraphPlans.load(from: made.data)![0], owners: owners, data: made.data).map { "\($0.id) \($0.title) \($0.count)" }, ["home home 5", "/general General 1"], "notes backup: a backup offers its own folders with notes, and the general ones")
    expectEqual(NotesBackup.folders(for: GraphPlans.load(from: made.data)![1], owners: owners, data: made.data).map(\.id), ["jobs", "work", "/general"], "notes backup: each its own")

    // Notes that went missing aren't no notes, because that would take them out of a good backup.
    let blog = kept.folder("home/blog"), aside = made.base.appendingPathComponent("blog")
    try FileManager.default.moveItem(at: blog, to: aside)
    check((try? bundle("h")) == nil && (try? bundle("w")) != nil, "notes backup: a folder that has gone stops the backup it was in")
    try FileManager.default.moveItem(at: aside, to: blog)
    try FileManager.default.moveItem(at: record, to: parked)
    check((try? bundle("h")) == nil && (try? bundle("w")) != nil, "notes backup: and so does a record that has")
    try FileManager.default.moveItem(at: parked, to: record)
    let all = NotesPlaces.folder(in: made.data), parkedAll = made.base.appendingPathComponent("all-notes")
    try FileManager.default.moveItem(at: all, to: parkedAll)
    check((try? bundle("h")) == nil && (try? bundle("w")) != nil, "notes backup: and all of them")
    try FileManager.default.moveItem(at: parkedAll, to: all)

    // A record that can't be read stops a backup that should have notes, and no other.
    try FileManager.default.moveItem(at: record, to: parked)
    try "{".write(to: record, atomically: true, encoding: .utf8)
    check((try? bundle("h")) == nil && (try? bundle("w")) != nil, "notes backup: notes that can't be read don't count as none")
    try FileManager.default.removeItem(at: record)
    try FileManager.default.moveItem(at: parked, to: record)

    try notesOthersChecks(try bundle("h"))
    try notesNameChecks()
    try notesTickChecks()
    try notesTickMoveChecks()
    try notesRestoreChecks()
    try notesRoundTripChecks()
    try notesBackupRandomChecks()
    try rulesBackupChecks()
    try rulesRestoreChecks()
    try restoreOneOfTwoChecks()
    try indexCopyChecks()
}

/// Your own rules go where the general notes go, by the same tick.
private func rulesBackupChecks() throws {
    let kept = try KeptNotes(), made = kept.made, mine = "# Mine\n\nKeep reports short.\n"
    let me = OwnRules.url(made.data)
    func set(_ ticks: [String: [String]]) throws {
        try GraphPlans.save([("h", "Home", ["home"]), ("w", "Work", ["work", "jobs"])].map { id, name, folders in
            GraphPlan(id: id, name: name, areaIDs: folders, backup: BackupPlan(destination: .local, notesFrom: ticks[id] ?? []), isHome: id == "h")
        }, to: made.data)
    }
    func bundle(_ graph: String) throws -> BackupBundle {
        try BackupContents.build(graphID: graph, arrangement: BackupJob.arrangement(outDirectory: made.data), outDirectory: made.data)
    }
    func notes(_ graph: String) throws -> [String] { try bundle(graph).files.keys.filter { $0.hasPrefix("notes/") || $0.hasPrefix("rules/") }.sorted() }

    try made.write(mine, to: me)
    try made.write("{}", to: OwnRules.record(made.data))
    try set([:])
    try check(notes("h").isEmpty && notes("w").isEmpty, "rules backup: with no tick, no file")
    try set(["h": [NotesBackup.general], "w": ["work"]])
    try check(notes("h").contains("rules/me.md"), "rules backup: with the general notes' tick")
    try check(!notes("w").contains("rules/me.md"), "rules backup: and in no other backup")
    try check(!notes("h").contains("rules/moved.json"), "rules backup: what's about this Mac's file stays")
    let held = try bundle("h")
    check(held.files["rules/me.md"] == Data(mine.utf8) && text(held, "README.md").contains("`rules/me.md`"), "rules backup: word for word, and the README says so")
    check(held.items.contains { $0.isSaved && $0.title == "Your own rules" } && held.items.contains { $0.title == "Notes" && $0.detail.contains("1 note") }, "rules backup: the page lists them apart from the notes")
    try check(bundle("w").items.contains { !$0.isSaved && $0.title == "Your own rules" && $0.why.contains("General") }, "rules backup: and where they aren't ticked, that they stay")

    func others(_ files: [String: Data], top: Bool = false) -> [String] {
        let names = top ? Array(Set(files.keys.map { String($0.split(separator: "/")[0]) })) : Array(files.keys)
        return BackupContents.others(names.sorted()) { files[$0].map { String(decoding: $0, as: UTF8.self) } }
    }
    expectEqual(others(held.files), [], "rules backup: rules/me.md isn't taken for someone else's file")
    expectEqual(others(held.files, top: true), [], "rules backup: nor when only the names at the top are known")
    var added = held.files
    added["rules/other.md"] = Data("Theirs".utf8)
    expectEqual(others(added), ["rules/other.md"], "rules backup: and rules/other.md is")
    try set([:])
    var theirs = try bundle("h").files
    theirs["rules/me.md"] = Data("Theirs".utf8)
    expectEqual(others(theirs), ["rules/me.md"], "rules backup: as is one in a backup that never had yours")

    try set(["h": [NotesBackup.general]])
    let before = try bundle("h").fingerprint
    try made.write(mine + "And plain.\n", to: me)
    try check(bundle("h").fingerprint != before, "rules backup: changed rules make a backup due")
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_900_000_000)], ofItemAtPath: me.path)
    expectEqual(QuietBackups.lastSaved(in: made.data), Date(timeIntervalSince1970: 1_900_000_000), "rules backup: and the quiet look sees it")

    let key = "sk-" + "ant-api03-" + String(repeating: "aB3", count: 14)
    try made.write("Use \(key).", to: me)
    let careful = try bundle("h")
    check(careful.files["rules/me.md"] == nil && careful.notesLeftOut.contains { $0.hasPrefix("rules/me.md") && $0.contains("key or password") } && !careful.notesLeftOut.joined().contains(key), "rules backup: with a key in them they stay, and are named: \(careful.notesLeftOut)")
    try made.write("The same as work/shop has.", to: me)
    try check(bundle("h").files["rules/me.md"] == nil && bundle("h").notesLeftOut.contains { $0.hasPrefix("rules/me.md") && $0.contains("another graph") }, "rules backup: and when they name another graph's project")
    try FileManager.default.removeItem(at: me)
    try FileManager.default.createSymbolicLink(at: me, withDestinationURL: kept.folder("work/shop").appendingPathComponent("rounding.md"))
    try check(bundle("h").files["rules/me.md"] == nil && bundle("h").notesLeftOut.contains { $0.hasPrefix("rules/me.md") }, "rules backup: and when they're a link")

    // A folder of rules without them isn't having none: a backup made now would go over the good one.
    try FileManager.default.removeItem(at: me)
    check((try? bundle("h")) == nil && (try? bundle("w")) != nil, "rules backup: ones that went missing stop the backup they were in")
    try made.write(mine, to: me)

    // Another file beside them doesn't go along, and that's said.
    let extra = OwnRules.folder(made.data).appendingPathComponent("extra.md")
    try made.write("Extra.", to: extra)
    let withExtra = try bundle("h")
    check(withExtra.files["rules/extra.md"] == nil && withExtra.notesLeftOut.contains { $0.contains("rules/extra.md") }, "rules backup: another file there is named as left out: \(withExtra.notesLeftOut)")
    try FileManager.default.removeItem(at: extra)

    // The tick says that your rules go along.
    try FileManager.default.removeItem(at: me)
    try made.write(mine, to: me)
    func rows() -> [String] {
        let owners = DecisionOwners(arrangement: BackupJob.arrangement(outDirectory: made.data), map: FolderFile.load(from: made.data), plans: GraphPlans.load(from: made.data))
        return NotesBackup.folders(for: GraphPlans.load(from: made.data)![0], owners: owners, data: made.data).map { "\($0.title): \($0.words), \($0.spoken)" }
    }
    expectEqual(rows().last, "General: 1 and your own rules, Include 1 note from General and your own rules", "rules backup: the tick says that they go along")

    // With rules and no general notes, the row is there all the same.
    try FileManager.default.removeItem(at: me)
    try FileManager.default.removeItem(at: kept.folder(""))
    var record = NotesPlaces.load(from: made.data)
    record.places["general"] = nil
    try record.save(to: made.data)
    try set([:])
    expectEqual(rows(), ["home: 2, Include 2 notes from home"], "rules backup: with neither, there's no general row")
    try made.write(mine, to: me)
    expectEqual(rows(), ["home: 2, Include 2 notes from home", "General: your own rules, Include your own rules"], "rules backup: with rules, there is, and it says so")
    try set(["h": [NotesBackup.general]])
    try check(notes("h") == ["rules/me.md"], "rules backup: and its tick works with no general notes")

    // Never any notes here: Move says so, and the rules back up by themselves.
    let bare = try MadeUpNotes()
    try bare.write(mine, to: URL(fileURLWithPath: bare.home + "/.claude/CLAUDE.md"))
    let mover = NotesMover(data: bare.data, root: bare.root, home: bare.home, copies: bare.copies, locks: bare.base.appendingPathComponent("locks"), trash: { try FileManager.default.removeItem(at: $0) }, now: { .now })
    try mover.moveOwnRules()
    try GraphPlans.save([GraphPlan(id: "one", name: "One", areaIDs: [], backup: BackupPlan(destination: .local, notesFrom: [NotesBackup.general]), isHome: true)], to: bare.data)
    let alone = try BackupContents.build(graphID: "one", arrangement: BackupJob.arrangement(outDirectory: bare.data), outDirectory: bare.data)
    check(alone.files["rules/me.md"] == Data(mine.utf8) && !alone.files.keys.contains { $0.hasPrefix("notes/") }, "rules backup: with no notes at all, they go by themselves")
}

/// A clean-up keeps the index as it was, with the line of a note that stays on this Mac.
private func indexCopyChecks() throws {
    let kept = try KeptNotes(), made = kept.made, folder = kept.folder("home/blog")
    try GraphPlans.save([GraphPlan(id: "h", name: "Home", areaIDs: ["home"], backup: BackupPlan(destination: .local, notesFrom: ["home"]), isHome: true), GraphPlan(id: "w", name: "Work", areaIDs: ["work", "jobs"])], to: made.data)
    func files() throws -> (names: [String], leftOut: [String]) {
        let bundle = try BackupContents.build(graphID: "h", arrangement: BackupJob.arrangement(outDirectory: made.data), outDirectory: made.data)
        return (bundle.files.keys.filter { $0.hasPrefix("notes/blog/") }.sorted(), bundle.notesLeftOut)
    }
    try made.write(made.text(folder.appendingPathComponent("MEMORY.md"))!, to: folder.appendingPathComponent("history/MEMORY.txt"))
    try check(files().names.contains("notes/blog/history/MEMORY.txt"), "index copy: it's in the backup, as the notes are")
    let outage = folder.appendingPathComponent("outage.md")
    try made.write("---\nname: outage\ndescription: The client's outage\nmetadata:\n  type: project\n---\n\nSame cause as in work/shop.\n", to: outage)
    var index = NotesIndex.read(in: folder)
    index.add(Note.read(outage))
    try made.write(index.text, to: folder.appendingPathComponent("history/MEMORY-2027-01-01.txt"))
    let now = try files()
    check(!now.names.contains { $0.contains("history/") } && now.names.contains("notes/blog/blog-deploy.md"), "index copy: it stays here when a note it lists does: \(now.names)")
    check(now.leftOut.contains { $0.hasPrefix("blog/history/MEMORY-2027-01-01.txt: ") }, "index copy: and that's said: \(now.leftOut)")
}

/// Both folders were deleted, and only one graph's backup is restored. The other one's next backup would go
/// over its good copy with nothing.
private func restoreOneOfTwoChecks() throws {
    for (what, hasGeneral) in [("only rules", false), ("rules and general notes", true)] {
        let kept = try KeptNotes(), made = kept.made, store = made.base.appendingPathComponent("store", isDirectory: true)
        if !hasGeneral {
            try FileManager.default.removeItem(at: kept.folder(""))
            var record = NotesPlaces.load(from: made.data)
            record.places["general"] = nil
            try record.save(to: made.data)
        }
        try made.write("Mine.\n", to: OwnRules.url(made.data))
        var plans = [GraphPlan(id: "h", name: "Home", areaIDs: ["home"], backup: BackupPlan(destination: .local, notesFrom: [NotesBackup.general]), isHome: true),
                     GraphPlan(id: "w", name: "Work", areaIDs: ["work", "jobs"], backup: BackupPlan(destination: .local, notesFrom: ["work"]))]
        try GraphPlans.save(plans, to: made.data)
        func backUp() throws -> [Bool] { try BackupJob.run(outDirectory: made.data, options: .init(), store: store, confirmed: [:]).map(\.failed) }
        func fetched(_ graph: Int) throws -> BackupRestore.Decisions {
            let folder = made.base.appendingPathComponent("fetched-\(UUID().uuidString)", isDirectory: true)
            try BackupRestore.fetch(BackupRestore.sources(plans: plans, store: store)[graph], into: folder)
            return try BackupRestore.decisions(from: folder, index: { throw PlaybookError(message: "Only an old backup needs it.") }())
        }
        func restore(_ backups: [BackupRestore.Decisions]) throws -> BackupRestore.Added { try BackupRestore.add(backups, to: made.data, now: .now, mover: { _ in kept.mover }) }
        expectEqual(try backUp(), [false, false], "restore one, \(what): both are backed up")
        let home = try fetched(0), work = try fetched(1)
        expectEqual(work.notes.count, 2, "restore one, \(what): work's has its notes")
        try FileManager.default.removeItem(at: NotesPlaces.folder(in: made.data))
        try FileManager.default.removeItem(at: OwnRules.folder(made.data))
        expectEqual(try backUp(), [true, true], "restore one, \(what): with both folders gone, both stop")

        let added = try restore([home])
        check(added.ownRules == .taken, "restore one, \(what): your rules come back")
        _ = try backUp()
        expectEqual(try fetched(1).notes.count, 2, "restore one, \(what): and work's backup still has its notes")
        check(added.lost.contains { $0.contains("Work") && $0.contains("Pick") } == hasGeneral, "restore one, \(what): what didn't come is said, with what to do: \(added.lost)")

        // Picked, but what it has can't be read.
        var damaged = work
        (damaged.notes, damaged.isWithoutNotes) = ([], true)
        try check(hasGeneral == restore([home, damaged]).lost.contains { $0.contains("Leave Notes Out") }, "restore one, \(what): one whose notes can't be read doesn't count as picked")
        check(!NotesPlaces.isThere(in: made.data), "restore one, \(what): and there's no new record")

        let all = try restore([home, work])
        check(all.lost.isEmpty && all.notes > 0 && NotesPlaces.isThere(in: made.data), "restore one, \(what): with both picked, all of it comes: \(all.lost)")
        expectEqual(try backUp(), [false, false], "restore one, \(what): and both are backed up again")
        expectEqual(try fetched(1).notes.count, 2, "restore one, \(what): with work's notes")

        // A graph that isn't backed up has nothing to lose.
        try FileManager.default.removeItem(at: NotesPlaces.folder(in: made.data))
        plans[1].backup.destination = .none
        try GraphPlans.save(plans, to: made.data)
        try check(restore([home]).lost.isEmpty && NotesPlaces.isThere(in: made.data), "restore one, \(what): and alone when work isn't backed up")
        plans[1].backup.destination = .local

        // Gone for good: with the tick off, the other one can come alone.
        try FileManager.default.removeItem(at: NotesPlaces.folder(in: made.data))
        plans[1].backup.notesFrom = []
        try GraphPlans.save(plans, to: made.data)
        try check(restore([home]).lost.isEmpty && NotesPlaces.isThere(in: made.data), "restore one, \(what): and alone once work's are unticked")
    }
}

private func rulesRestoreChecks() throws {
    let from = try KeptNotes(), mine = "# Mine\n\nKeep reports short.\n"
    try from.made.write(mine, to: OwnRules.url(from.made.data))
    try GraphPlans.save([GraphPlan(id: "h", name: "Home", areaIDs: ["home"], backup: BackupPlan(destination: .local, notesFrom: [NotesBackup.general]), isHome: true), GraphPlan(id: "w", name: "Work", areaIDs: ["work", "jobs"])], to: from.made.data)
    let bundle = try BackupContents.build(graphID: "h", arrangement: BackupJob.arrangement(outDirectory: from.made.data), outDirectory: from.made.data)
    func fetched(_ files: [String: Data]) throws -> BackupRestore.Decisions {
        let folder = from.made.base.appendingPathComponent("fetched-\(UUID().uuidString)", isDirectory: true)
        for (file, data) in files { try from.made.write(String(decoding: data, as: UTF8.self), to: folder.appendingPathComponent(file)) }
        return try BackupRestore.decisions(from: folder, index: { throw PlaybookError(message: "Only an old backup needs it.") }())
    }
    let mac = try MadeUpNotes(), claude = URL(fileURLWithPath: mac.home + "/.claude/CLAUDE.md")
    try mac.write("Already here.\n", to: claude)
    let mover = NotesMover(data: mac.data, root: mac.root, home: mac.home, copies: mac.copies, locks: mac.base.appendingPathComponent("locks"), trash: { try FileManager.default.removeItem(at: $0) }, now: { .now })
    func restore(_ found: BackupRestore.Decisions) throws -> BackupRestore.Added { try BackupRestore.add([found], to: mac.data, now: .now, mover: { _ in mover }) }

    let found = try fetched(bundle.files)
    expectEqual(found.ownRules, Data(mine.utf8), "rules restore: the backup has them")
    let first = try restore(found)
    check(first.ownRules == .taken && mac.text(OwnRules.url(mac.data)) == mine, "rules restore: where there are none, they come back")
    expectEqual(mac.text(claude), "Already here.\n", "rules restore: and CLAUDE.md is untouched")
    expectEqual(try OwnRules.state(data: mac.data, home: mac.home), .notTold(beside: 1), "rules restore: so Claude isn't told yet")
    check(first.summary.contains { $0.contains("Your own rules: taken from the backup") && $0.contains("Notes page") }, "rules restore: and it says so: \(first.summary)")

    // Where the line is there already, as on a Mac that lost only this file, there's nothing to press.
    try FileManager.default.removeItem(at: OwnRules.url(mac.data))
    try mac.write(OwnRules.pointer(to: mac.data) + "\n", to: claude)
    expectEqual(try restore(found).summary.filter { $0.hasPrefix("Your own rules") }, ["Your own rules: taken from the backup."], "rules restore: with the line there, Claude reads them at once")

    try mac.write("Changed here.\n", to: OwnRules.url(mac.data))
    let second = try restore(found)
    check(second.ownRules == .kept && mac.text(OwnRules.url(mac.data)) == "Changed here.\n", "rules restore: where there are some, yours stay")
    check(second.summary.contains("Your own rules: yours stay as they were."), "rules restore: and it says so: \(second.summary)")

    let older = try fetched(bundle.files.filter { !$0.key.hasPrefix("rules/") })
    check(older.ownRules == nil && older.lost.isEmpty, "rules restore: a backup without them restores as it did")
    expectEqual(try restore(older).ownRules, BackupRestore.Added.Setting.none, "rules restore: and says nothing about them")

    // Two backups with different rules: one comes, and the other is named.
    let both = try MadeUpNotes()
    var changed = bundle.files
    changed["rules/me.md"] = Data("# Mine\n\nFrom May.\n".utf8)
    let two = try BackupRestore.add([found, fetched(changed)], to: both.data, now: .now, mover: madeUpMover)
    check(both.text(OwnRules.url(both.data)) == mine && two.lost.contains { $0.hasPrefix("Your own rules: ") && $0.contains("another backup") }, "rules restore: with two that differ, it says that only the first came: \(two.lost)")
    let same = try MadeUpNotes()
    let once = try BackupRestore.add([found, found], to: same.data, now: .now, mover: madeUpMover).lost
    expectEqual(once, [], "rules restore: and nothing when they're the same")

    // Rules and no notes: the next backup has to know that there are none.
    let bare = try MadeUpNotes()
    _ = try BackupRestore.add([fetched(bundle.files.filter { !$0.key.hasPrefix("notes/") })], to: bare.data, now: .now, mover: madeUpMover)
    check(bare.text(OwnRules.url(bare.data)) == mine && NotesPlaces.isThere(in: bare.data), "rules restore: a backup of rules alone leaves a folder that can be backed up")

    let damaged = try fetched(bundle.files.merging(["rules/me.md": Data()]) { $1 })
    let folder = from.made.base.appendingPathComponent("bad", isDirectory: true)
    try from.made.write("x", to: folder.appendingPathComponent("rules/me.md"))
    try Data([0xff, 0xfe]).write(to: folder.appendingPathComponent("rules/me.md"))
    let bad = try BackupRestore.decisions(from: folder, index: { throw PlaybookError(message: "Only an old backup needs it.") }())
    check(bad.ownRules == nil && bad.lost.contains { $0.contains("rules/me.md") } && damaged.lost.isEmpty, "rules restore: a file that isn't text is named: \(bad.lost)")
}

/// A repo with a backup's own notes can be written to again. Someone else's `notes/` can't.
private func notesOthersChecks(_ bundle: BackupBundle) throws {
    func others(_ files: [String: Data], top: Bool = false) -> [String] {
        let names = top ? Array(Set(files.keys.map { String($0.split(separator: "/")[0]) })) : Array(files.keys)
        return BackupContents.others(names.sorted()) { files[$0].map { String(decoding: $0, as: UTF8.self) } }
    }
    expectEqual(others(bundle.files), [], "notes backup: its own notes aren't someone else's files")
    expectEqual(others(bundle.files, top: true), [], "notes backup: nor when only the names at the top are known")
    var added = bundle.files
    added["notes/diary/monday.md"] = Data("Dear".utf8)
    expectEqual(others(added), ["notes/diary/monday.md"], "notes backup: a folder it has no record of is")
    var theirs = bundle.files.filter { !$0.key.hasPrefix("notes/") }
    theirs["notes/monday.md"] = Data("Dear".utf8)
    check(others(theirs) == ["notes/monday.md"] && others(theirs, top: true) == ["notes"], "notes backup: and so is a notes folder with no record")
}

/// A tick goes off when a folder joins another backup, or graphs become one.
private func notesTickChecks() throws {
    let kept = try KeptNotes(), data = kept.made.data
    func plans(_ ticks: [String: [String]], _ folders: [String: [String]] = ["h": ["home"], "w": ["work", "jobs"]]) -> [GraphPlan] {
        folders.keys.sorted().map { GraphPlan(id: $0, name: $0, areaIDs: folders[$0]!, backup: BackupPlan(destination: .local, notesFrom: ticks[$0] ?? []), isHome: $0 == "h") }
    }
    func ticks() -> [String: [String]] { Dictionary(uniqueKeysWithValues: (GraphPlans.load(from: data) ?? []).map { ($0.id, $0.backup.notesFrom) }) }
    try GraphPlans.save(plans(["h": ["home"], "w": ["work"]]), to: data)
    expectEqual(ticks(), ["h": ["home"], "w": ["work"]], "notes tick: they're kept")
    try GraphPlans.change(in: data) { GraphPlans.placing(["work"], in: "h", $0 ?? []) }
    expectEqual(ticks(), ["h": ["home"], "w": []], "notes tick: a folder that joins another backup isn't ticked there")
    try GraphPlans.change(in: data) { GraphPlans.placing(["work"], in: "w", $0 ?? []) }
    expectEqual(ticks(), ["h": ["home"], "w": []], "notes tick: nor when it comes back")

    try GraphPlans.save(plans(["h": ["home", NotesBackup.general], "w": ["work"]]), to: data)
    var arrangement = BackupJob.arrangement(outDirectory: data)
    arrangement.setNotes(NotesBackup.general, true, forGraph: "w")
    expectEqual(arrangement.graphs.map(\.backup.notesFrom), [["home"], [NotesBackup.general, "work"]], "notes tick: the general notes go in one backup at most")
    arrangement.setNotes("work", false, forGraph: "w")
    expectEqual(arrangement.graphs[1].backup.notesFrom, [NotesBackup.general], "notes tick: and a tick can go off")
    arrangement.setNotes("home", true, forGraph: "h")
    expectEqual(arrangement.graphs[0].backup.notesFrom, ["home"], "notes tick: or on, once")
    arrangement.merge()
    expectEqual(arrangement.graphs.map(\.backup.notesFrom), [[]], "notes tick: when two graphs become one, all are off")

    // By dragging in Arrange, which has no button of its own for it.
    try GraphPlans.save(plans(["h": ["home", NotesBackup.general], "l": ["lab"], "w": ["work"]], ["h": ["home"], "l": ["lab"], "w": ["work", "jobs"]]), to: data)
    var both = FolderFile.load(from: data)!
    both.folders.append(FolderLabel(path: "lab", purpose: .personal, name: "Lab"))
    try FolderFile.save(both, to: data)
    for (folders, expected) in [(["lab"], ["h": [], "w": ["work"]]), (["work", "jobs"], ["h": []])] as [([String], [String: [String]])] {
        let before = BackupJob.arrangement(outDirectory: data)
        var dragged = before
        for folder in folders { dragged.moveArea(folder, to: .graph("h")) }
        try GraphPlans.change(in: data) { GraphPlans.saving(dragged.graphs, shown: before.graphs, saved: $0) }
        expectEqual(ticks(), expected, "notes tick: a graph that took in all of another has none left")
        try GraphPlans.change(in: data) { ($0 ?? []).map { var graph = $0; if graph.id == "h" { graph.backup.notesFrom = ["home"] }; return graph } }
    }
    // One whose folders aren't on this Mac isn't shown, and can have the tick too.
    let hidden = plans(["w": ["work", NotesBackup.general]])
    let shown = [GraphPlan(id: "h", name: "h", areaIDs: ["home"], backup: BackupPlan(destination: .local, notesFrom: [NotesBackup.general]), isHome: true)]
    expectEqual(GraphPlans.updating(hidden, with: shown).map(\.backup.notesFrom), [[NotesBackup.general], ["work"]], "notes tick: the general notes leave a backup that isn't shown when another gets them")

    try GraphPlans.save([GraphPlan(id: "one", name: "One", areaIDs: ["home", "work", "jobs"], backup: BackupPlan(destination: .local, notesFrom: ["home", "work"]), isHome: true)], to: data)
    let opened = BackupJob.arrangement(outDirectory: data)
    var split = opened
    split.split()
    try GraphPlans.change(in: data) { GraphPlans.saving(split.graphs, shown: opened.graphs, saved: $0) }
    let now = GraphPlans.load(from: data) ?? []
    check(now.count == 4 && now.allSatisfy { Set($0.backup.notesFrom).isSubset(of: $0.areaIDs) }, "notes tick: one graph that's split keeps only the ticks of its own folders: \(now.map { "\($0.areaIDs) \($0.backup.notesFrom)" })")
}

/// A main folder that's one project can be renamed, and moved into another. Its tick goes with the
/// new name, and goes off when it's a main folder no more.
private func notesTickMoveChecks() throws {
    for graphs in [[("h", ["home", "lab"]), ("w", ["work", "jobs"])], [("h", ["home", "lab", "work", "jobs"])]] {
        let kept = try KeptNotes(), made = kept.made
        func ticks() -> [String]? { GraphPlans.load(from: made.data)?.first { $0.id == "h" }?.backup.notesFrom }
        func move(_ request: MoveRequest) throws { _ = try FolderMoves.perform(request, root: made.root, outDirectory: made.data, arrangement: BackupJob.arrangement(outDirectory: made.data)) }
        var map = FolderFile.load(from: made.data)!
        map.folders.append(FolderLabel(path: "lab", purpose: .personal, name: "Lab"))
        try FolderFile.save(map, to: made.data)
        try GraphPlans.save(graphs.map { id, folders in GraphPlan(id: id, name: id, areaIDs: folders, backup: BackupPlan(destination: .local, notesFrom: id == "h" ? ["home", "lab"] : []), isHome: id == "h") }, to: made.data)
        try move(.rename("lab", to: "bench"))
        expectEqual(ticks(), ["home", "bench"], "notes tick: it follows a renamed folder, with \(graphs.count) graphs")
        try move(MoveRequest(item: "bench", newParent: "work"))
        expectEqual(ticks(), ["home"], "notes tick: one that becomes a project of another folder has none")
    }
}

/// A real backup into a git repo, made twice, then fetched as Restore does.
private func notesRoundTripChecks() throws {
    let kept = try KeptNotes(), made = kept.made, store = made.base.appendingPathComponent("store", isDirectory: true)
    var plans = [GraphPlan(id: "h", name: "Home", areaIDs: ["home"], backup: BackupPlan(destination: .local, notesFrom: ["home"]), isHome: true), GraphPlan(id: "w", name: "Work", areaIDs: ["work", "jobs"], backup: BackupPlan(destination: .local))]
    try GraphPlans.save(plans, to: made.data)
    func backUp() throws -> [String] { try BackupJob.run(outDirectory: made.data, options: .init(), store: store, confirmed: [:]).filter(\.failed).map(\.message) }
    func fetched(_ graph: Int) throws -> BackupRestore.Decisions {
        let folder = made.base.appendingPathComponent("fetched-\(UUID().uuidString)", isDirectory: true)
        try BackupRestore.fetch(BackupRestore.sources(plans: plans, store: store)[graph], into: folder)
        return try BackupRestore.decisions(from: folder, index: { throw PlaybookError(message: "Only an old backup needs it.") }())
    }
    expectEqual(try backUp(), [], "notes round trip: both graphs back up")
    try made.write("As work/shop has it.", to: kept.folder("home/garden").appendingPathComponent("same.md"))
    let said = try BackupJob.run(outDirectory: made.data, options: .init(), store: store, confirmed: [:]).map(\.message)
    check(said[0].contains("1 note stays on this Mac") && !said[1].contains("stay"), "notes round trip: without the page, it still says that one was left out: \(said)")
    try FileManager.default.removeItem(at: kept.folder("home/garden").appendingPathComponent("same.md"))
    expectEqual(try fetched(0).notes.map(\.project), ["home/blog", "home/garden"], "notes round trip: home's has its notes")
    expectEqual(try fetched(1).notes, [], "notes round trip: work's has none")
    try made.write("---\nname: roses\ndescription: Cut in March\n---\nHard.", to: kept.folder("home/garden").appendingPathComponent("roses.md"))
    try FileManager.default.removeItem(at: kept.folder("home/blog").appendingPathComponent("blog-deploy.md"))
    expectEqual(try backUp(), [], "notes round trip: a backup with notes can be written to again")
    let again = try fetched(0)
    check(again.notes.first { $0.project == "home/garden" }?.files["roses.md"] != nil && !again.notes.contains { $0.project == "home/blog" } && again.lost.isEmpty, "notes round trip: with the new one, and without the one you deleted")
    plans[0].backup.notesFrom = []
    try GraphPlans.save(plans, to: made.data)
    expectEqual(try backUp(), [], "notes round trip: and after the tick goes off")
    expectEqual(try fetched(0).notes, [], "notes round trip: which takes them out")
}

/// For made-up arrangements: a note is in a backup exactly when its project's place is in that graph and
/// ticked there, and never when it was put somewhere else from a work or client folder, or one without a label.
private func notesBackupRandomChecks() throws {
    let made = try MadeUpNotes(), mains = ["work", "jobs", "home", "side"], projects = mains.flatMap { ["\($0)/a", "\($0)/b"] }
    for project in projects { try made.project(project) }
    var record = NotesPlaces()
    for project in projects + [""] {
        let name = record.newFolder(for: project, root: "/nowhere")
        record.places[name] = .init(project: project)
        try made.write("The words of \(project.isEmpty ? "nobody" : project.replacingOccurrences(of: "/", with: " ")).", to: NotesPlaces.folder(name, in: made.data).appendingPathComponent("note.md"))
    }
    try record.save(to: made.data)
    var isIn = 0, isOut = 0, faults: [String] = []
    for number in 0..<500 {
        var dice = Dice(state: UInt64(number) &+ 97)
        var said = MadeUpSay(mains: mains, projects: projects, &dice)
        for index in said.plans.indices { said.plans[index].backup = BackupPlan(destination: .local, notesFrom: (said.purpose.keys.sorted() + [NotesBackup.general]).filter { _ in dice.chance(60) }) }
        try said.save(to: made.data)
        let saved = GraphPlans.load(from: made.data) ?? []
        let places = ProjectPlaces(source: GraphSource(outDirectory: made.data), leftOut: LeftOut(lines: []))
        let owners = DecisionOwners(arrangement: places.arrangement, map: said.map, plans: saved)
        for (index, plan) in said.plans.enumerated() {
            let ticked = Set(plan.backup.notesFrom)
            let expected = projects.filter { project in
                let main = ProjectPlaces.mainFolder(of: project), place = said.put[project] ?? said.left[project] ?? main
                guard said.purpose[place] != nil, ticked.contains(place) else { return false }
                if said.purpose[main]?.isShared != false, place != main { return false }
                return said.plans.count < 2 || said.graph[place].map { "g\($0)" } == plan.id
            } + (ticked.contains(NotesBackup.general) ? [""] : [])
            let held = try NotesBackup.files(for: saved[index], owners: owners, data: made.data)
            let found = held.files.keys.filter { $0.hasSuffix("note.md") }.map { record.places[String($0.split(separator: "/")[1])]!.project }
            isIn += found.count
            isOut += projects.count + 1 - found.count
            if Set(found) != Set(expected) || found.count != expected.count { faults.append("\(number) \(plan.id): \(found.sorted()), not \(expected.sorted())") }
        }
    }
    check(faults.isEmpty, "notes backup: 500 made-up arrangements, each backup has what the rule says: \(faults.prefix(3))")
    check(isIn > 1000 && isOut > 1000, "notes backup: and there were both, \(isIn) in and \(isOut) out")
}

/// What counts as naming another graph's project. A note of Claude's has whole paths in it, and often
/// only the project's name.
private func notesNameChecks() throws {
    let kept = try KeptNotes(), made = kept.made
    for project in ["work/stock-api", "work/OrderKit", "work/site-kit", "home/site-kit", "jobs/blue-door", "jobs/Café-Noir", "jobs/PineTree", "northwind/portal", "jobs/app", "jobs/2024", "work/2023", "Brightlane/desk"] { try made.project(project) }
    try kept.label([("work", .work), ("jobs", .client), ("home", .personal), ("northwind", .client), ("Brightlane", .work)])
    // One that isn't on this Mac any more, and is only known by its notes.
    try kept.keep("work/old-till", [("gone", "A repo that's gone", "Its own words.")])
    try GraphPlans.save([GraphPlan(id: "h", name: "Home", areaIDs: ["home"], backup: BackupPlan(destination: .local, notesFrom: ["home"]), isHome: true), GraphPlan(id: "w", name: "Work", areaIDs: ["work", "jobs", "northwind", "Brightlane"])], to: made.data)
    let texts: [(text: String, isIn: Bool)] = [
        ("Go to the shop, then the till, and home.", true), ("The site-kit here is mine.", true), ("Runs on Node 22, see src/work/queue.ts and app/jobs/mail.rb.", true),
        ("A shopkeeper and a tillage.", true), ("Look in ~/Code/home/garden.", true),
        ("Like work/shop does.", false), ("In \(made.root)/work/shop/src/a.ts.", false), ("~/Code/work/shop", false), ("See ../../work/till for it.", false),
        ("From ~/.claude/projects/\(ClaudeNotes.folderName(for: "/Users/ann/Code/work/shop"))/memory.", false),
        ("Everything in work/ does.", false), ("ls ~/Code/work", false), ("The folder ~/Code/jobs.", false),
        ("Copied from stock-api.", false), ("git@github.com:someone/stock-api.git", false), ("OrderKit has it.", false), ("As old-till had.", false),
        ("Acme wants it on Friday.", false), ("The Blue Door's logo.", false), ("Branch acme-checkout.", false), ("https://acme-staging.example.com", false), ("select * from acme_orders", false),
        ("AcmeCorp pays late.", false), ("orders_acme", false), ("toAcmeOrder()", false), ("Northwind wants a report.", false), ("Caf\u{E9} Noir's menu.", false), ("Cafe\u{301}-Noir", false), ("The pine-tree logo.", false),
        ("The app calls an API.", true), ("Shipped in 2024, begun in 2023.", true), ("jobs/app is theirs.", false), ("Brightlane's handbook says so.", false),
        ("Cafe Noir's menu.", false), ("The Blue\nDoor signs.", false), ("Blue - Door", false),
        ("The pacme and the acmes.", true), ("Two cron jobs.", true), ("work/site-kit has the other one.", false),
    ]
    let folder = kept.folder("home/garden")
    for (number, text) in texts.enumerated() { try made.write(text.text, to: folder.appendingPathComponent("n\(number).md")) }
    let held = try BackupContents.build(graphID: "h", arrangement: BackupJob.arrangement(outDirectory: made.data), outDirectory: made.data)
    let wrong = texts.enumerated().filter { (held.files["notes/garden/n\($0).md"] != nil) != $1.isIn }.map(\.element.text)
    expectEqual(wrong, [], "notes backup: a note that names another graph's project stays, however it's written, and an ordinary word doesn't count")
    try kept.graphs([("one", ["home", "work", "jobs", "northwind"])])
    try GraphPlans.change(in: made.data) { ($0 ?? []).map { var graph = $0; graph.backup = BackupPlan(destination: .local, notesFrom: ["home"]); return graph } }
    let one = try BackupContents.build(graphID: "one", arrangement: BackupJob.arrangement(outDirectory: made.data), outDirectory: made.data)
    check(one.notesLeftOut.isEmpty && !one.files.keys.contains { $0.contains("notes/shop") }, "notes backup: with one graph no name is another's, and only what's ticked goes in: \(one.notesLeftOut)")
}

// MARK: - Restoring

private func notesRestoreChecks() throws {
    let from = try KeptNotes()
    try GraphPlans.save([GraphPlan(id: "h", name: "Home", areaIDs: ["home"], backup: BackupPlan(destination: .local, notesFrom: ["home", NotesBackup.general]), isHome: true), GraphPlan(id: "w", name: "Work", areaIDs: ["work", "jobs"])], to: from.made.data)
    let bundle = try BackupContents.build(graphID: "h", arrangement: BackupJob.arrangement(outDirectory: from.made.data), outDirectory: from.made.data)
    let index = from.made.base
    /// A backup as it's fetched, with some of its files changed or taken out.
    func fetched(_ change: [String: String?] = [:]) throws -> BackupRestore.Decisions {
        let folder = index.appendingPathComponent("fetched-\(UUID().uuidString)", isDirectory: true)
        for (file, data) in bundle.files where change[file] == nil { try from.made.write(String(decoding: data, as: UTF8.self), to: folder.appendingPathComponent(file)) }
        for case let (file, text?) in change { try from.made.write(text, to: folder.appendingPathComponent(file)) }
        return try BackupRestore.decisions(from: folder, index: { throw PlaybookError(message: "Only an old backup needs it.") }())
    }
    func mover(_ made: MadeUpNotes) -> NotesMover {
        NotesMover(data: made.data, root: made.root, home: made.home, copies: made.copies, locks: made.base.appendingPathComponent("locks"), trash: { try FileManager.default.removeItem(at: $0) }, now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }
    func restore(_ found: [BackupRestore.Decisions], _ made: MadeUpNotes) throws -> BackupRestore.Added {
        try BackupRestore.add(found, to: made.data, now: .now, mover: { _ in mover(made) })
    }
    func line(_ made: MadeUpNotes, _ project: String) -> String? { NotesSetting.notesFolder(in: project.isEmpty ? made.root : made.root + "/" + project) }
    func place(_ made: MadeUpNotes, _ project: String) -> URL? { NotesPlaces.load(from: made.data).folder(of: project).map { NotesPlaces.folder($0, in: made.data) } }

    // MARK: On a new Mac

    let bare = try MadeUpNotes()
    try bare.project("home/garden")
    _ = try restore([fetched(Dictionary(uniqueKeysWithValues: bundle.files.keys.filter { $0.hasPrefix("notes/") }.map { ($0, nil) }))], bare)
    check(GraphPlans.load(from: bare.data)?.first { $0.id == "h" }?.backup.notesFrom.isEmpty == false
          && (try? BackupContents.build(graphID: "h", arrangement: BackupJob.arrangement(outDirectory: bare.data), outDirectory: bare.data)) != nil, "notes restore: a backup with a tick and no notes doesn't stop the next one")

    let mac = try MadeUpNotes()
    try mac.project("home/garden")
    let found = try fetched(), first = try restore([found], mac)
    expectEqual(found.lost, [], "notes restore: nothing in it is damaged")
    expectEqual(first.notes, 3, "notes restore: every note comes back")
    check(first.summary.contains { $0.contains("3 notes") }, "notes restore: and it says how many: \(first.summary)")
    expectEqual(place(mac, "home/garden").map { mac.contents($0) }, from.made.contents(from.folder("home/garden")), "notes restore: as they were, with the index")
    check(line(mac, "home/garden").map { NotesSetting.isSame($0, place(mac, "home/garden")!) } == true && line(mac, "") != nil && NotesSetting.notesFolder(in: mac.home) != nil, "notes restore: a repo that's here has its line, and so have the folders for general notes")
    check(!FileManager.default.fileExists(atPath: mac.root + "/home/blog") && first.summary.contains { $0.contains("1 repo") }, "notes restore: one that isn't here isn't made, and it says its notes wait")
    expectEqual(mover(mac).brokenLines(), [], "notes restore: nothing is broken meanwhile")

    // Uninstalling, before the repo has come.
    let gone = try MadeUpNotes()
    _ = try restore([found], gone)
    expectEqual(mover(gone).putBackAll(), [], "notes restore: they can go back to Claude, also for a repo that isn't here")
    check(gone.contents(gone.claude(gone.root + "/home/blog"))["blog-deploy.md"] != nil && !FileManager.default.fileExists(atPath: gone.root + "/home"), "notes restore: where Claude looks once it is, without making the repo")

    // The repo comes later.
    expectEqual(mover(mac).bringLateNotes().problems, [], "notes restore: waiting is no problem")
    try mac.project("home/blog")
    try mac.keep(["draft.md": "Written before the line was there."], for: mac.root + "/home/blog")
    expectEqual(mover(mac).bringLateNotes().brought, 1, "notes restore: when the repo comes, what Claude noted there meanwhile joins")
    check(line(mac, "home/blog").map { NotesSetting.isSame($0, place(mac, "home/blog")!) } == true, "notes restore: and it gets its line")
    expectEqual(Set(place(mac, "home/blog").map { mac.contents($0) }?.keys.map { $0 } ?? []), ["MEMORY.md", "blog-deploy.md", "draft.md"], "notes restore: with both notes")
    try NotesSetting.remove(from: mac.root + "/home/blog", isOurs: { _ in true }, madeFile: true, excluded: true, copies: mac.copies, now: .now)
    _ = mover(mac).bringLateNotes()
    check(line(mac, "home/blog") == nil && mover(mac).brokenLines() == ["blog"], "notes restore: a line you take out later isn't put back by itself")

    // MARK: Where there are some

    let garden = place(mac, "home/garden")!
    try mac.write("Mine now.", to: garden.appendingPathComponent("garden-deploy.md"))
    let before = mac.contents(garden), second = try restore([found], mac)
    expectEqual(second.notes, 0, "notes restore: twice adds nothing")
    check(mac.contents(garden) == before && second.summary.first == "Everything in it was here already.", "notes restore: what's here stays as it is, changed or not")
    try FileManager.default.removeItem(at: garden.appendingPathComponent("garden-deploy.md"))
    try mac.write("- [mine](mine.md) — my own line\n", to: garden.appendingPathComponent(NotesIndex.fileName))
    try mac.write("Mine.", to: garden.appendingPathComponent("mine.md"))
    expectEqual(try restore([found], mac).notes, 1, "notes restore: one that's gone comes back")
    expectEqual(mac.text(garden.appendingPathComponent(NotesIndex.fileName)), "- [mine](mine.md) — my own line\n- [garden-deploy](garden-deploy.md) — Deploy the garden on Sundays\n", "notes restore: with its line, under yours")

    // MARK: Claude's own

    let used = try MadeUpNotes()
    try used.project("home/garden")
    try used.keep(["garden-deploy.md": "Claude's own words.", "weeds.md": "Pull them early."], for: used.root + "/home/garden")
    let claudes = used.contents(used.claude(used.root + "/home/garden")), joined = try restore([found], used)
    let both = used.contents(place(used, "home/garden")!)
    expectEqual(Set(both.keys), ["MEMORY.md", "garden-deploy.md", "garden-deploy-2.md", "weeds.md"], "notes restore: what Claude has noted there joins, because the line would hide it")
    check(String(decoding: both["garden-deploy-2.md"] ?? Data(), as: UTF8.self).contains("Claude's own words.") && used.contents(used.claude(used.root + "/home/garden")) == claudes, "notes restore: both of a name are kept, and Claude's copies stay where they were")
    check(NotesIndex(text: String(decoding: both["MEMORY.md"] ?? Data(), as: UTF8.self)).notes.sorted() == ["garden-deploy-2.md", "garden-deploy.md", "weeds.md"], "notes restore: with a line for each")
    check(joined.notes == 3, "notes restore: the count is of the backup's")

    // MARK: Damaged, or not a backup's

    let bad = try MadeUpNotes()
    try bad.project("home/garden")
    try bad.write("{", to: URL(fileURLWithPath: bad.root + "/home/garden/.claude/settings.local.json"))
    let stopped = try restore([found], bad)
    check(stopped.notes == 3 && stopped.lost.contains { $0.contains("home/garden") } && bad.text(URL(fileURLWithPath: bad.root + "/home/garden/.claude/settings.local.json")) == "{", "notes restore: settings that can't be read stay, the notes come, and it says so: \(stopped.lost)")
    let damaged = try fetched(["notes/places.json": "{"])
    check(damaged.notes.isEmpty && damaged.lost.contains { $0.contains("notes/places.json") } && damaged.map != nil, "notes restore: a record that can't be read is named, and the rest comes back")
    func record(_ places: [String: String]) throws -> String { String(decoding: try NotesPlaces(places: places.mapValues { .init(project: $0) }).encoded(), as: UTF8.self) }
    let sly = try fetched(["notes/places.json": record(["garden": "../../elsewhere", "..": "home/up", "blog": "/etc", "general": "home/.hidden/x"])])
    check(sly.notes.isEmpty && sly.lost.count == 4, "notes restore: a record that leads out of its folder or yours is refused: \(sly.lost)")
    // Folders that are here and aren't projects.
    let plain = try MadeUpNotes()
    try plain.project("home/garden")
    try FileManager.default.createDirectory(atPath: plain.root + "/home/garden/src", withIntermediateDirectories: true)
    try FolderFile.save(FolderMap(folders: [FolderLabel(path: "home", purpose: .personal, holdsProjects: true)]), to: plain.data)
    let wide = try restore([fetched(["notes/places.json": record(["garden": "home", "blog": "home/garden/src", "general": plain.data.lastPathComponent])])], plain)
    check(wide.lost.count == 3 && ["home", "home/garden/src", plain.data.lastPathComponent].allSatisfy { !FileManager.default.fileExists(atPath: plain.root + "/" + $0 + "/.claude") }, "notes restore: a folder that isn't a project gets no settings file: \(wide.lost)")
    let folder = index.appendingPathComponent("links", isDirectory: true)
    for (file, data) in bundle.files { try from.made.write(String(decoding: data, as: UTF8.self), to: folder.appendingPathComponent(file)) }
    try Data([0xff, 0xfe]).write(to: folder.appendingPathComponent("notes/garden/garden-deploy.md"))
    try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("notes/blog/link.md"), withDestinationURL: from.folder("work/shop").appendingPathComponent("rounding.md"))
    let partly = try BackupRestore.decisions(from: folder, index: { throw PlaybookError(message: "Only an old backup needs it.") }())
    check(Set(partly.notes.first { $0.project == "home/blog" }?.files.keys.map { $0 } ?? []) == ["MEMORY.md", "blog-deploy.md"] && partly.lost.contains { $0.contains("notes/garden/garden-deploy.md") } && partly.lost.contains { $0.contains("notes/blog/link.md") }, "notes restore: a damaged note and a link are named, and the others come back: \(partly.lost)")
    let older = try fetched(Dictionary(uniqueKeysWithValues: bundle.files.keys.filter { $0.hasPrefix("notes/") }.map { ($0, nil) }))
    check(older.notes.isEmpty && older.lost.isEmpty, "notes restore: a backup without notes restores as it did")
}
