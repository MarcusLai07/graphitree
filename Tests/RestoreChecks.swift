import Foundation

// Checks for backups that run on their own and for Restore: when a backup is due, the background
// job's list, `graphitree backup` end to end on a folder on disk, and adding one or several backups'
// decisions to the folder in use. Called from main.swift.

func backgroundAndRestoreChecks() throws {
    let base = try checkFolder("jobs")
    defer { try? FileManager.default.removeItem(at: base) }
    try dueChecks(base)
    try jobChecks(base)
    try unmovedChecks(base)
    try restoredDecisionChecks(base)
    try restoreChecks(base)
}

// MARK: - When a backup is due

private func dueChecks(_ base: URL) throws {
    let now = Date()
    let onChange = BackupPlan(destination: .local, when: .rebuild)
    var record = BackupStore.Record(lastAttempt: now.addingTimeInterval(-7200), lastSuccess: now.addingTimeInterval(-7200), target: "this Mac", decisions: "before")
    var asked = 0
    func isDue(_ plan: BackupPlan, _ record: BackupStore.Record?, changedSince changed: Bool = true) -> Bool {
        BackupSchedule.isDue(plan, record: record, changed: { asked += 1; return changed }, now: now)
    }
    check(!isDue(BackupPlan(destination: .local, when: .manual), record), "When I Ask never runs on its own")
    check(!isDue(onChange, nil), "a backup never pushed by hand doesn't run on its own: the first one is the person's")
    check(isDue(onChange, record, changedSince: true) && !isDue(onChange, record, changedSince: false), "a backup runs when a decision changed, not when an index did")
    asked = 0
    var recent = record
    recent.lastSuccess = now.addingTimeInterval(-600)
    check(!isDue(onChange, recent), "a backup from ten minutes ago waits out the hour")
    var failed = record
    failed.lastError = "offline"
    failed.lastAttempt = now.addingTimeInterval(-300)
    check(!isDue(onChange, failed), "a failed try waits an hour before the next")
    expectEqual(asked, 0, "and nothing is read to tell, because that takes a look at every folder")
    failed.lastAttempt = now.addingTimeInterval(-4000)
    check(isDue(onChange, failed), "then tries again")
    let daily = BackupPlan(destination: .local, when: .daily)
    record.lastSuccess = now.addingTimeInterval(-21 * 3600)
    check(isDue(daily, record, changedSince: false), "Daily runs once the last backup is most of a day old")
    record.lastSuccess = now.addingTimeInterval(-5 * 3600)
    check(!isDue(daily, record), "and not sooner")
    let moved = BackupPlan(destination: .github, login: "home-me", repo: "new-kb", when: .daily)
    record.lastSuccess = now.addingTimeInterval(-30 * 3600)
    check(!isDue(moved, record), "a backup pointed somewhere new waits for the person to push there once")
    check(BackupSchedule.waitingReason(moved, record: record) != nil && BackupSchedule.waitingReason(daily, record: record) == nil, "and the setup card says why")

    // MARK: The app's look every ten minutes

    var quiet = QuietBackups()
    let changing = GraphPlan(id: "g", name: "Work", areaIDs: [], backup: onChange), nightly = GraphPlan(id: "n", name: "Home", areaIDs: [], backup: daily)
    let old = BackupStore.Record(lastSuccess: now.addingTimeInterval(-7200), target: "this Mac"), records = ["g": old, "n": old]
    func look(_ saved: Date) -> [String] { quiet.worthALook([changing, nightly], records: records, lastSaved: saved, now: now).map(\.id) }
    expectEqual(look(now), ["g"], "the first look reads the folders")
    quiet.foundNothing(in: [changing], lastSaved: now)
    expectEqual(look(now), [], "after one that found nothing, they're left alone")
    expectEqual(look(now.addingTimeInterval(1)), ["g"], "until a decision is saved")
    let saves = base.appendingPathComponent("saves", isDirectory: true)
    expectEqual(QuietBackups.lastSaved(in: saves), .distantPast, "a folder with no decisions has no such day")
    for (name, age) in [("curation.jsonl", 500.0), ("left-out.json", 100), ("graph.json", 0)] {
        try abWrite("x", saves.appendingPathComponent(name))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_000 - age)], ofItemAtPath: saves.appendingPathComponent(name).path)
    }
    expectEqual(QuietBackups.lastSaved(in: saves), Date(timeIntervalSince1970: 1_799_999_900), "it's the last of the decisions, and not the index")

    // MARK: The background job's list

    let store = base.appendingPathComponent("list", isDirectory: true)
    let one = URL(fileURLWithPath: "/tmp/one/graphitree-data")
    let automatic = [GraphPlan(id: "g", name: "Machine-wide", areaIDs: [], backup: daily, isHome: true)]
    check(ScheduledBackups.update(outDirectory: one, plans: automatic, in: store), "a graph that backs up on its own is listed")
    ScheduledBackups.update(outDirectory: URL(fileURLWithPath: "/tmp/two/graphitree-data"), plans: automatic, in: store)
    expectEqual(ScheduledBackups.load(in: store), ["/tmp/one/graphitree-data", "/tmp/two/graphitree-data"], "each folder is listed once")
    ScheduledBackups.update(outDirectory: one, plans: automatic, in: store)
    expectEqual(ScheduledBackups.load(in: store).count, 2, "listing again changes nothing")
    var manualOnly = automatic
    manualOnly[0].backup.when = .manual
    ScheduledBackups.update(outDirectory: one, plans: manualOnly, in: store)
    expectEqual(ScheduledBackups.load(in: store), ["/tmp/two/graphitree-data"], "switching to When I Ask unlists it")
    var told: [String] = []
    expectEqual(BackupJob.runScheduled(store: store, confirmed: [:]) { told.append($0) }, [], "a listed folder that's gone isn't a failure")
    check(told.first?.contains("isn't there any more") == true, "and the log says so")
}

// MARK: - `graphitree backup` on a folder on disk

private func jobChecks(_ base: URL) throws {
    let manager = FileManager.default
    let made = try MadeUpDecisions(base.appendingPathComponent("job", isDirectory: true))
    let out = made.out, now = Date()
    try manager.removeItem(at: out.appendingPathComponent("graph.json"))
    expectEqual(made.arrangement.projects.map(\.path), ["home/notes", "home/old", "work/shop", "work/till"], "the projects come from the folders, with no graph.json")

    let plans = [
        GraphPlan(id: "w", name: "Work", areaIDs: ["work"], backup: BackupPlan(destination: .local, when: .rebuild)),
        GraphPlan(id: "h", name: "Home", areaIDs: ["home"], isHome: true),
    ]
    try GraphPlans.save(plans, to: out)
    let store = base.appendingPathComponent("job-store", isDirectory: true)
    let mirror = BackupStore.mirror(for: plans[0].backup, graph: plans[0], in: store)
    func byHand(_ options: BackupJob.Options = .init()) throws -> [BackupJob.Line] { try BackupJob.run(outDirectory: out, options: options, store: store, confirmed: [:]) }
    /// What the background job does so many hours from now.
    func scheduled(after hours: Double) -> [BackupJob.Line] { BackupJob.runScheduled(store: store, now: now.addingTimeInterval(hours * 3600), confirmed: [:]) }
    func commits() throws -> Int { Int(try abGit(["rev-list", "--count", "HEAD"], in: mirror).output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
    ScheduledBackups.update(outDirectory: out, plans: plans, in: store)

    expectEqual(scheduled(after: 2), [], "a scheduled run doesn't make the first backup")
    let dry = try byHand(.init(dryRun: true))
    check(dry.count == 1 && dry[0].message.contains("5 files") && !manager.fileExists(atPath: mirror.path), "a dry run says what would be saved and writes nothing")
    check(dry[0].message.contains("1 decision is in no backup"), "and how many decisions are in no backup")
    let first = try byHand()
    check(first.count == 1 && !first[0].failed, "backing up by hand runs every graph that backs up")
    check(first[0].message.hasSuffix(". 1 decision is in no backup."), "and says it as well, because a decision can drop out when its folder goes")
    let record = BackupStore.records(in: store)["w"]
    expectEqual(record?.decisions, try made.backup("w").fingerprint, "the record notes what it held")
    expectEqual(record?.ranFrom, "command line", "and what ran it")
    expectEqual(scheduled(after: 2), [], "with nothing decided since, nothing is due")
    for name in [FolderFile.fileName, GraphPlans.fileName, LeftOut.fileName, "curation.jsonl"] {
        let url = out.appendingPathComponent(name)
        try Data(contentsOf: url).write(to: url)
        try manager.setAttributes([.modificationDate: now.addingTimeInterval(3600)], ofItemAtPath: url.path)
    }
    try made.made.repo("work/stock")
    try made.decide(.hidePath(glob: "home/notes/out/**", note: ""))
    expectEqual(scheduled(after: 2), [], "nor when the files are saved again, a project appears or the other graph changes")
    check(problem { try byHand(.init(only: "Nope")) }?.contains("no graph called Nope") == true, "asking for a graph that isn't there fails")

    try made.decide(.hidePath(glob: "work/till/out/**", note: ""))
    let ran = scheduled(after: 2)
    check(ran.count == 1 && !ran[0].failed && ran[0].message.contains("committed"), "the background job backs up a graph when you've decided something about it")
    expectEqual(BackupStore.records(in: store)["w"]?.ranFrom, "background", "and the record says it ran in the background")
    expectEqual(scheduled(after: 4), [], "running again finds nothing due")

    // MARK: Records from before there were marks

    try abWrite(#"{"w":{"graphDate":"2026-12-01T08:00:00Z","lastSuccess":"2026-12-01T08:00:00Z","lastAttempt":"2026-12-01T08:00:00Z","target":"this Mac"}}"#, BackupStore.stateURL(in: store))
    let count = try commits()
    _ = try byHand(.init(ifDue: true, dryRun: true))
    expectEqual(BackupStore.records(in: store)["w"]?.decisions, nil, "a dry run of what's due leaves the record alone")
    expectEqual(scheduled(after: 6), [], "a record from 0.11 doesn't set off a backup at the first look")
    expectEqual(try commits(), count, "so nothing is committed")
    expectEqual(BackupStore.records(in: store)["w"]?.lastSuccess, ISO8601DateFormatter().date(from: "2026-12-01T08:00:00Z"), "what it says stays as it was")
    try made.decide(.hidePath(glob: "work/till/tmp/**", note: ""))
    expectEqual(scheduled(after: 6).map(\.failed), [false], "and the next decision does")

    // MARK: What can't be read, or isn't there

    let good = try Data(contentsOf: out.appendingPathComponent(LeftOut.fileName))
    let before = try commits()
    try abWrite("{", out.appendingPathComponent(LeftOut.fileName))
    expectEqual(scheduled(after: 8).map(\.failed), [true], "a file that can't be read is a failure that's told")
    check(BackupStore.records(in: store)["w"]?.lastError?.contains(LeftOut.fileName) == true, "and noted, so Back Up shows it")
    expectEqual(try commits(), before, "and the last good backup stays as it is")
    try good.write(to: out.appendingPathComponent(LeftOut.fileName))
    try manager.moveItem(at: URL(fileURLWithPath: made.made.at("work")), to: base.appendingPathComponent("work-away"))
    let away = try byHand()
    check(away.count == 1 && away[0].message.hasPrefix("Skipped") && !away[0].failed, "a graph whose projects aren't there now is skipped, and says so")
    expectEqual(try commits(), before, "with nothing committed")
    ScheduledBackups.update(outDirectory: URL(fileURLWithPath: made.made.at("graphify-out")), plans: plans, in: store)
    expectEqual(ScheduledBackups.load(in: store).count, 2, "a folder can be listed by its old name as well")
    expectEqual(scheduled(after: 10).map { String($0.message.prefix(7)) }, ["Skipped"], "and is still looked at once")
}

// MARK: - A folder that hasn't moved yet

private func unmovedChecks(_ base: URL) throws {
    let root = base.appendingPathComponent("unmoved", isDirectory: true)
    let old = root.appendingPathComponent("graphify-out", isDirectory: true)
    try abWrite("x", root.appendingPathComponent("home/notes/a.ts"))
    let plan = GraphPlan(id: "h", name: "Home", areaIDs: ["home"], backup: BackupPlan(destination: .local, when: .daily), isHome: true)
    try GraphPlans.save([plan], to: old)
    let store = base.appendingPathComponent("unmoved-store", isDirectory: true)
    BackupStore.save(BackupStore.Record(lastAttempt: .now.addingTimeInterval(-200_000), lastSuccess: .now.addingTimeInterval(-200_000), target: "this Mac"), for: "h", in: store)
    ScheduledBackups.update(outDirectory: old, plans: [plan], in: store)
    let mirror = BackupStore.mirror(for: plan.backup, graph: plan, in: store)

    let scheduled = BackupJob.runScheduled(store: store, confirmed: [:])
    check(scheduled.count == 1 && scheduled[0].message.contains("haven't moved") && !scheduled[0].failed, "until the files have moved, a backup is skipped and says why")
    expectEqual(try BackupJob.run(outDirectory: old, options: .init(), store: store, confirmed: [:]), scheduled, "by hand as well")
    check(!FileManager.default.fileExists(atPath: mirror.path), "and nothing is written")

    let new = try DataFolder.create(in: root)
    try GraphPlans.save([plan], to: new)
    expectEqual(BackupJob.runScheduled(store: store, confirmed: [:]).map(\.message), ["Home is committed on this Mac."], "once they have, the old folder's place in the list means the new one")
}

// MARK: - What a backup has to give

private func restoredDecisionChecks(_ base: URL) throws {
    let old = try OldFolder(base.appendingPathComponent("restore", isDirectory: true))
    let index = try old.index()
    let logURL = old.old.appendingPathComponent("curation.jsonl")
    for action: CurationAction in [
        .hideNode(id: "shop_cart_legacytotal", label: "legacyTotal()"), .hidePath(glob: "work/shop/vendor/**", note: "work/shop/vendor/"),
        .keep(findingID: "generated:work/shop/src/gen/", note: "gen/"), .hideNode(id: "shop_gone_oldthing", label: "oldThing()"),
    ] {
        var log = try CurationLog(url: logURL)
        try log.append(log.entries(for: [action], at: anOldDate))
    }
    try Data((String(contentsOf: logURL, encoding: .utf8) + oldDecisions(from: 5)).utf8).write(to: logURL)
    try GraphPlans.save([GraphPlan(id: "all", name: "Machine-wide", areaIDs: ["work", "home"], isHome: true)], to: old.old)

    // As 0.11 wrote it: the graph in parts, with the decisions naming graphify's ids.
    let oldBackup = base.appendingPathComponent("old-backup", isDirectory: true)
    for name in ["curation.jsonl", FolderFile.fileName, GraphPlans.fileName] {
        try abWrite(String(contentsOf: old.old.appendingPathComponent(name), encoding: .utf8), oldBackup.appendingPathComponent(name))
    }
    func part(_ prefix: String) throws -> String {
        let nodes = OldFolder.items.filter { $0.2.hasPrefix(prefix) }.map { ["id": $0.0, "label": $0.1, "source_file": $0.2] }
        return String(decoding: try JSONSerialization.data(withJSONObject: ["nodes": nodes, "links": []] as [String: Any]), as: UTF8.self)
    }
    try abWrite(#"{"graphitree_parts":{"nodes":10}}"#, oldBackup.appendingPathComponent("graph/_index.json"))
    for project in ["work/shop", "work/till", "home/notes"] { try abWrite(part(project), oldBackup.appendingPathComponent("graph/\(project).json")) }
    // The home graph's had the Playbook as well, and Arrange's choices only with the labels.
    try PlaybookFile.save(Playbook(libraries: [PlaybookLibrary(name: "Vaul")]), to: oldBackup, now: anOldDate)
    var labels = FolderFile.load(from: oldBackup) ?? FolderMap()
    labels.placement["work/till"] = .leftOut(reason: "Left out")
    try FolderFile.save(labels, to: oldBackup)
    // As it's written now, after the same decisions have moved.
    let moved = try DataMove.run(from: old.old, root: old.root, index: index, now: .now).folder
    let newBackup = base.appendingPathComponent("new-backup", isDirectory: true)
    for (name, data) in try BackupContents.build(graphID: "all", arrangement: BackupJob.arrangement(outDirectory: moved), outDirectory: moved).files {
        try abWrite(String(decoding: data, as: UTF8.self), newBackup.appendingPathComponent(name))
    }

    let fromOld = try BackupRestore.decisions(from: oldBackup, index: index), fromNew = try BackupRestore.decisions(from: newBackup, index: index)
    expectEqual(Set(fromOld.rules), Set(fromNew.rules), "decisions come back from an old backup too")
    expectEqual(fromOld.playbook?.libraries.map(\.name), ["Vaul"], "and the Playbook, which only those have")
    check(fromNew.playbook == nil, "a backup from now has none")
    /// Restores the old backup into a folder that's empty, or that has these labels.
    func restored(_ name: String, _ labels: FolderMap? = nil) throws -> (leftOut: [LeftOut.Line], added: BackupRestore.Added) {
        let mac = try MadeUpRoot(base.appendingPathComponent(name, isDirectory: true))
        try DataFolder.mark(mac.out)
        try FileManager.default.removeItem(at: mac.out.appendingPathComponent(FolderFile.fileName))
        if let labels { try FolderFile.save(labels, to: mac.out) }
        let added = try BackupRestore.add([fromOld], to: mac.out, now: .now, mover: madeUpMover)
        return (LeftOut.load(from: mac.out).lines, added)
    }
    expectEqual(try restored("old-into-empty").leftOut, [LeftOut.whole("work/till")], "what Arrange left out is on the list, where it can be put back")
    var putBack = labels
    putBack.placement = [:]
    let withLabels = try restored("old-into-labels", putBack)
    expectEqual(withLabels.leftOut, [], "but not where your labels stay as they are, because you may have put it back since")
    expectEqual([withLabels.added.leftOut, withLabels.added.labels == .kept ? 1 : 0], [0, 1], "and the result counts none")
    expectEqual(Set(fromNew.rules.map(\.action)), [
        .hideNode(id: "work/shop|src/cart/cart.ts|function|legacyTotal", label: "legacyTotal()"), .hidePath(glob: "work/shop/vendor/**", note: "work/shop/vendor/"),
        .keep(findingID: "generated:work/shop/src/gen/", note: "gen/"),
    ], "each names what it's about as the new index does")
    expectEqual(fromOld.lost, ["Hide \"oldThing\" in work/shop/src/gone.ts: that item isn't in the new index"], "what can't be matched is named")
    expectEqual(fromNew.lost, ["Hide \"oldThing\": only the old graph knew where it was"], "and so is what never was")
    expectEqual([fromOld.notNeeded.count, fromNew.notNeeded.count], [2, 0], "what the new index doesn't have is listed as no longer needed, unless the move has taken it back")
    check(fromOld.map?.folders.count == 2 && fromOld.graphs.map(\.id) == ["all"] && !fromOld.isOneOfSeveral, "the labels and the graph come with it")

    for name in [FolderFile.fileName, GraphPlans.fileName, LeftOut.fileName] { try abWrite("{", newBackup.appendingPathComponent(name)) }
    let damaged = try BackupRestore.decisions(from: newBackup, index: index)
    expectEqual(damaged.rules, fromNew.rules, "a damaged file doesn't lose what the others have")
    expectEqual(damaged.lost.count, 4, "and each one is named")
}

// MARK: - Adding it to the folder in use

private func restoreChecks(_ base: URL) throws {
    let manager = FileManager.default
    let made = try MadeUpDecisions(base.appendingPathComponent("from", isDirectory: true))
    let index = try GraphIndex.openCombined(source: made.made.source, cacheDirectory: base.appendingPathComponent("cache", isDirectory: true))

    // MARK: Fetching

    var plans = GraphPlans.load(from: made.out) ?? []
    for place in plans.indices { plans[place].backup = BackupPlan(destination: .local) }
    try GraphPlans.save(plans, to: made.out)
    let store = base.appendingPathComponent("restore-store", isDirectory: true)
    expectEqual(BackupRestore.sources(plans: plans, store: store), [], "a backup that was never made isn't offered")
    expectEqual(try BackupJob.run(outDirectory: made.out, options: .init(), store: store, confirmed: [:]).map(\.failed), [false, false], "each separate graph backs up")
    let sources = BackupRestore.sources(plans: plans, store: store)
    expectEqual(sources.map(\.name), ["Work (this Mac)", "Home (this Mac)"], "a this-Mac backup is offered for restore")
    var fetched: [BackupRestore.Decisions] = []
    for source in sources {
        let folder = base.appendingPathComponent("fetched/\(fetched.count)", isDirectory: true)
        try BackupRestore.fetch(source, into: folder)
        fetched.append(try BackupRestore.decisions(from: folder, index: index))
    }
    check(fetched.allSatisfy(\.isOneOfSeveral), "a separate graph's backup says it's one of several")
    for (name, files, expected) in [("foreign", ["README.md": "hello\n"], false), ("older", ["README.md": "hello\n", "graph/_index.json": "{}"], true)] {
        let repo = base.appendingPathComponent(name, isDirectory: true)
        for (file, content) in files { try abWrite(content, repo.appendingPathComponent(file)) }
        try abGit(["init", "--quiet", "-b", "main"], in: repo)
        try abGit(["add", "-A"], in: repo)
        try abGit(["commit", "--quiet", "-m", "x"], in: repo)
        let refusal = problem { try BackupRestore.fetch(BackupRestore.Source(name: name, remote: repo.path), into: base.appendingPathComponent("fetched/\(name)")) }
        check((refusal == nil) == expected, expected ? "one from before the README said so is known by its graph files" : "a repo Graphitree didn't write is refused")
    }

    // MARK: Into an empty folder

    /// Another Mac, with the same projects.
    func anotherMac(_ name: String) throws -> MadeUpRoot {
        let mac = try MadeUpRoot(base.appendingPathComponent(name, isDirectory: true))
        try manager.removeItem(at: mac.out)
        try DataFolder.create(in: mac.root)
        return mac
    }
    let empty = try anotherMac("empty")
    let first = try BackupRestore.add(fetched, to: empty.out, now: .now, mover: madeUpMover)
    expectEqual([first.rules, first.leftOut], [10, 4], "every decision in both is added once, also the ones both have")
    expectEqual([first.labels, first.graphs], [.taken, .taken], "with no labels or graphs of its own, the folder takes the backups'")
    let map = FolderFile.load(from: empty.out)
    expectEqual(Set(map?.folders.map(\.path) ?? []), ["work", "home"], "from both of them")
    expectEqual(map?.label("work")?.purpose.title, "Shop floor", "with your own labels")
    expectEqual(map?.placement, ["work/gone": .leftOut(reason: "Left out", from: "work")], "and where projects go")
    let arrangement = BackupJob.arrangement(outDirectory: empty.out)
    expectEqual(Set(arrangement.graphs.map(\.id)), ["w", "h"], "each graph is there again")
    let log = try CurationLog(url: empty.out.appendingPathComponent("curation.jsonl"))
    expectEqual(Set(log.entries.map(\.batch)).count, 1, "one undo takes the whole restore back")
    expectEqual(Set(log.entries.map(\.id)).count, log.entries.count, "each decision has a number of its own")
    expectEqual(log.entries.first?.at, ISO8601DateFormatter().string(from: anOldDate), "and keeps the day you made it")

    let after = everything(in: empty.out)
    let second = try BackupRestore.add(fetched, to: empty.out, now: .now, mover: madeUpMover)
    expectEqual([second.rules, second.leftOut], [0, 0], "doing it twice adds nothing the second time")
    check(everything(in: empty.out) == after, "and changes nothing")
    expectEqual(second.summary.first, "Everything in it was here already.", "which is what it says")

    // MARK: A Playbook, from before 0.12

    var withPlaybook = BackupRestore.Decisions()
    withPlaybook.playbook = Playbook(libraries: [PlaybookLibrary(name: "Vaul")])
    let gotPlaybook = try BackupRestore.add([withPlaybook], to: empty.out, now: .now, mover: madeUpMover)
    expectEqual(PlaybookFile.load(from: empty.out).libraries.map(\.name), ["Vaul"], "an old backup's Playbook comes back where there's none")
    check(manager.fileExists(atPath: empty.out.appendingPathComponent(PlaybookFile.markdownName).path), "with the file AI tools read")
    expectEqual(gotPlaybook.summary, ["Your Playbook: taken from the backup."], "and the result says so")
    withPlaybook.playbook = Playbook(libraries: [PlaybookLibrary(name: "sonner")])
    let keptPlaybook = try BackupRestore.add([withPlaybook], to: empty.out, now: .now, mover: madeUpMover)
    expectEqual(PlaybookFile.load(from: empty.out).libraries.map(\.name), ["Vaul"], "yours is never written over")
    expectEqual(keptPlaybook.summary.last, "Your Playbook: yours stays as it was. The backup's isn't restored.", "and that's said too")

    // MARK: Into a folder with decisions of its own

    let used = try anotherMac("used")
    try FolderFile.save(FolderMap(folders: [FolderLabel(path: "work", purpose: .client, holdsProjects: true)]), to: used.out)
    try GraphPlans.save([GraphPlan(id: "mine", name: "Mine", areaIDs: ["work"], isHome: true)], to: used.out)
    try LeftOut(lines: [.init(project: "work/till", pattern: "old/**"), .init(project: "home/old", pattern: "")]).save(to: used.out)
    var own = try CurationLog(url: used.out.appendingPathComponent("curation.jsonl"))
    try own.append(own.entries(for: [
        .hidePath(glob: "**/dist/**", note: "mine"), .hidePath(glob: "work/till/x/**", note: ""),
        // The same link as in the backup, said the other way round.
        .rejectLink(source: "home/notes|src/b.ts|function|b", target: "home/notes|src/a.ts|function|a", relation: "calls", note: ""),
    ], at: anOldDate))
    let mine = everything(in: used.out), ownText = try String(contentsOf: own.url, encoding: .utf8)
    let added = try BackupRestore.add(fetched, to: used.out, now: .now, mover: madeUpMover)
    expectEqual([added.rules, added.leftOut], [8, 3], "only what isn't there yet is added")
    let newText = try String(contentsOf: own.url, encoding: .utf8)
    check(newText.hasPrefix(ownText), "your own decisions stay to the byte")
    check(LeftOut.load(from: used.out).lines.contains(.init(project: "work/till", pattern: "old/**")), "so does what you left out")
    let now = everything(in: used.out)
    check(now[FolderFile.fileName] == mine[FolderFile.fileName] && now[GraphPlans.fileName] == mine[GraphPlans.fileName], "a folder that has labels and graphs keeps its own")
    expectEqual([added.labels, added.graphs], [.kept, .kept], "and the result says so")
    expectEqual(added.summary, [
        "Added 8 cleanup decisions and 3 left-out paths.",
        "Folder labels: yours stay as they were.",
        "Separate graphs: yours stay as they were.",
    ], "in plain words")

    // MARK: Only one of several graphs

    let alone = try anotherMac("alone")
    let onlyHome = try BackupRestore.add([fetched[1]], to: alone.out, now: .now, mover: madeUpMover)
    let here = BackupJob.arrangement(outDirectory: alone.out)
    expectEqual(here.graph(ofProject: "home/notes")?.id, "h", "a graph that's restored by itself has its projects")
    expectEqual(here.graph(ofProject: "work/shop")?.name, BackupRestore.restName, "and what it doesn't cover is in a graph of its own")
    expectEqual(here.graph(ofProject: "work/shop")?.backup.destination, BackupPlan.Destination.none, "which isn't backed up")
    check(onlyHome.summary.contains { $0.contains(BackupRestore.restName) }, "and the result says so")
    var work = try CurationLog(url: alone.out.appendingPathComponent("curation.jsonl"))
    try work.append(work.entries(for: [.hidePath(glob: "work/shop/out/**", note: "")]))
    let fromThere = try BackupContents.build(graphID: "h", arrangement: here, outDirectory: alone.out)
    check(!text(fromThere).contains("work/"), "so the home backup stays free of the work projects on that Mac")

    // MARK: When it can't

    let untouched = try anotherMac("untouched")
    try abWrite("{", untouched.out.appendingPathComponent(LeftOut.fileName))
    let state = everything(in: untouched.out)
    check(problem { try BackupRestore.add(fetched, to: untouched.out, now: .now, mover: madeUpMover) }?.contains(LeftOut.fileName) == true, "a list that can't be read stops the restore")
    check(everything(in: untouched.out) == state, "before anything is added")
    try manager.removeItem(at: untouched.out.appendingPathComponent(DataFolder.markerName))
    check(problem { try BackupRestore.add(fetched, to: untouched.out, now: .now, mover: madeUpMover) }?.contains("haven't moved") == true, "nor is anything added to a folder that hasn't moved")
}
