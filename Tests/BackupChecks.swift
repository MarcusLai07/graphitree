import Foundation

// Checks for backups: the Playbook's own repo, what each graph's backup holds, and real backups to a
// local repo. Called from main.swift.

func playbookBackupChecks(_ original: Playbook) throws {
    var book = original
    let bookFolder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-playbook-\(UUID().uuidString)")
    try PlaybookFile.save(book, to: bookFolder)

    expectEqual(PlaybookBackup.accounts(from: "github.com\n  ✓ Logged in to github.com account work-me (keyring)\n  - Active account: true\n  ✓ Logged in to github.com account home-me (keyring)\n"), ["work-me", "home-me"], "every gh account is listed")
    let bare = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-remote-\(UUID().uuidString).git")
    let mirrorFolder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-mirror-\(UUID().uuidString)")
    _ = try ProcessRunner.run("/usr/bin/git", ["init", "--bare", "-b", "main", bare.path])
    let firstBackup = try PlaybookBackup.backUp(from: bookFolder, to: mirrorFolder, remote: bare.path, account: nil)
    check(firstBackup, "the first backup commits and pushes")
    let repeatBackup = try PlaybookBackup.backUp(from: bookFolder, to: mirrorFolder, remote: bare.path, account: nil)
    check(!repeatBackup, "backing up again with no changes commits nothing")
    book.habits["never"] = "Don't add dependencies silently."
    try PlaybookFile.save(book, to: bookFolder)
    let changeBackup = try PlaybookBackup.backUp(from: bookFolder, to: mirrorFolder, remote: bare.path, account: nil)
    check(changeBackup, "a change is backed up")
    let pushed = try ProcessRunner.run("/usr/bin/git", ["--git-dir", bare.path, "log", "--oneline", "main"])
    expectEqual(pushed.output.split(separator: "\n").count, 2, "the remote has one commit per change")
    let pushedFiles = try ProcessRunner.run("/usr/bin/git", ["--git-dir", bare.path, "ls-tree", "--name-only", "main"])
    expectEqual(Set(pushedFiles.output.split(separator: "\n").map(String.init)), ["PLAYBOOK.md", "playbook.json"], "only the playbook files are pushed")
    let emptyBook = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-playbook-empty-\(UUID().uuidString)")
    check((try? PlaybookBackup.backUp(from: emptyBook, to: mirrorFolder, remote: bare.path, account: nil)) == nil, "a graph with no playbook isn't backed up")
    try PlaybookFile.save(Playbook(), to: emptyBook)
    check((try? PlaybookBackup.backUp(from: emptyBook, to: mirrorFolder, remote: bare.path, account: nil)) == nil, "an empty playbook isn't backed up")
    try "{ broken".write(to: emptyBook.appendingPathComponent(PlaybookFile.jsonName), atomically: true, encoding: .utf8)
    check((try? PlaybookBackup.backUp(from: emptyBook, to: mirrorFolder, remote: bare.path, account: nil)) == nil, "an unreadable playbook isn't backed up")
    expectEqual(try ProcessRunner.run("/usr/bin/git", ["--git-dir", bare.path, "log", "--oneline", "main"]).output.split(separator: "\n").count, 2, "the remote keeps its playbook")

    // A second Mac, or another graph, backing up to the same repo.
    func remoteCommits() -> Int {
        ((try? ProcessRunner.run("/usr/bin/git", ["--git-dir", bare.path, "log", "--oneline", "main"]))?.output ?? "").split(separator: "\n").count
    }
    func backupStop(_ folder: URL, _ mirror: URL) -> PlaybookError? {
        do { try PlaybookBackup.backUp(from: folder, to: mirror, remote: bare.path, account: nil); return nil } catch { return error as? PlaybookError }
    }
    let temporary = FileManager.default.temporaryDirectory
    let otherBook = temporary.appendingPathComponent("graphitree-playbook-other-\(UUID().uuidString)")
    let otherMirror = temporary.appendingPathComponent("graphitree-mirror-other-\(UUID().uuidString)")
    try PlaybookFile.save(Playbook(libraries: [PlaybookLibrary(name: "Vaul")]), to: otherBook)
    let otherStop = backupStop(otherBook, otherMirror)
    expectEqual(otherStop?.remoteCopy?.libraries.map(\.name).sorted(), book.libraries.map(\.name).sorted(), "a backup stops when the repo has a playbook this Mac hasn't seen, and carries that copy")
    expectEqual(remoteCommits(), 2, "nothing is pushed over it")
    check(backupStop(otherBook, otherMirror)?.remoteCopy != nil, "it stops again until the person chooses")
    let replaced = try PlaybookBackup.backUp(from: otherBook, to: otherMirror, remote: bare.path, account: nil, replacing: true)
    check(replaced, "replacing the repo's copy backs up over it")
    expectEqual(remoteCommits(), 3, "replacing adds a commit, so the repo's history keeps the old copy")
    book.habits["always"] = "Ask before adding a dependency."
    try PlaybookFile.save(book, to: bookFolder)
    expectEqual(backupStop(bookFolder, mirrorFolder)?.remoteCopy?.libraries.map(\.name), ["Vaul"], "the first Mac then stops too, rather than undo the other's backup")
    expectEqual(remoteCommits(), 3, "and pushes nothing")
    let taken = try PlaybookBackup.takeRemoteCopy(remote: bare.path, account: nil, mirror: mirrorFolder)
    expectEqual(taken.playbook.libraries.map(\.name), ["Vaul"], "taking the repo's copy reads its latest playbook")
    var restoredBook = taken.playbook
    try PlaybookFile.save(restoredBook, to: bookFolder)
    PlaybookBackup.markSynced(taken.commit, in: mirrorFolder)
    restoredBook.libraries.append(PlaybookLibrary(name: "cmdk"))
    try PlaybookFile.save(restoredBook, to: bookFolder)
    check(backupStop(bookFolder, mirrorFolder) == nil && remoteCommits() == 4, "after taking it, backups go through again")
    try FileManager.default.removeItem(at: mirrorFolder.appendingPathComponent(".git/graphitree-synced"))
    restoredBook.habits["always"] = "Explain changes plainly."
    try PlaybookFile.save(restoredBook, to: bookFolder)
    check(backupStop(bookFolder, mirrorFolder) == nil && remoteCommits() == 5, "a copy from before the record was kept counts its own last commit as seen")
    let sameBook = temporary.appendingPathComponent("graphitree-playbook-same-\(UUID().uuidString)")
    let sameMirror = temporary.appendingPathComponent("graphitree-mirror-same-\(UUID().uuidString)")
    try PlaybookFile.save(restoredBook, to: sameBook, now: Date(timeIntervalSince1970: 1_900_000_000))
    check(backupStop(sameBook, sameMirror) == nil, "a repo copy with the same playbook, saved at another time, isn't a conflict")
    let freshBook = temporary.appendingPathComponent("graphitree-playbook-fresh-\(UUID().uuidString)")
    let freshMirror = temporary.appendingPathComponent("graphitree-mirror-fresh-\(UUID().uuidString)")
    check(backupStop(freshBook, freshMirror)?.remoteCopy != nil, "an empty playbook facing a repo that has one stops with that copy, so it can be brought in")
    expectEqual(PlaybookBackup.summary(of: Playbook(libraries: [PlaybookLibrary(name: "a")], stack: ["web": StackAnswer(choices: ["Next.js"])])), "1 library, 1 stack answer", "a playbook's summary counts what's in it")
    for folder in [bookFolder, bare, mirrorFolder, emptyBook, otherBook, otherMirror, sameBook, sameMirror, freshBook, freshMirror] { try? FileManager.default.removeItem(at: folder) }

    // The one copy older versions kept moves to its repo's own folder, and only for that repo.
    let fakeSupport = temporary.appendingPathComponent("graphitree-support-\(UUID().uuidString)")
    let legacyMirror = fakeSupport.appendingPathComponent("Graphitree/Playbook Backup")
    try FileManager.default.createDirectory(at: legacyMirror, withIntermediateDirectories: true)
    _ = try ProcessRunner.run("/usr/bin/git", ["init", "--quiet", "-b", "main", legacyMirror.path])
    _ = try ProcessRunner.run("/usr/bin/git", ["-C", legacyMirror.path, "remote", "add", "origin", "https://github.com/me/graphitree-playbook.git"])
    let otherRepoMirror = PlaybookBackup.mirror(for: "https://github.com/me/graphitree-playbook-b.git", support: fakeSupport)
    check(FileManager.default.fileExists(atPath: legacyMirror.path) && !FileManager.default.fileExists(atPath: otherRepoMirror.path), "the old copy stays put for another repo")
    let movedMirror = PlaybookBackup.mirror(for: "https://github.com/me/graphitree-playbook.git", support: fakeSupport)
    check(!FileManager.default.fileExists(atPath: legacyMirror.path) && FileManager.default.fileExists(atPath: movedMirror.appendingPathComponent(".git").path), "the old copy moves to its own repo's folder")
    try? FileManager.default.removeItem(at: fakeSupport)

    let backupDefaults = checkSuite("playbook-backup")
    backupDefaults.set("github", forKey: "playbookStorage")
    backupDefaults.set("https://github.com/me/graphitree-playbook.git", forKey: "playbookRemote")
    backupDefaults.set("me", forKey: "playbookAccount")
    backupDefaults.set(1_800_000_000.0, forKey: "playbookLastBackup")
    let graphA = URL(fileURLWithPath: "/tmp/graphitree-a/graphify-out")
    let graphB = URL(fileURLWithPath: "/tmp/graphitree-b/graphify-out")
    let claimed = PlaybookBackupStore.load(for: graphA, defaults: backupDefaults)
    check(claimed.github && claimed.remote == "https://github.com/me/graphitree-playbook.git" && claimed.account == "me" && claimed.lastBackup == Date(timeIntervalSince1970: 1_800_000_000), "the first graph takes over the settings older versions shared")
    expectEqual(PlaybookBackupStore.load(for: graphB, defaults: backupDefaults), PlaybookBackupSettings(), "another graph starts with its own, empty")
    PlaybookBackupStore.update(for: graphB, defaults: backupDefaults) { $0.remote = "https://github.com/me/graphitree-playbook-b.git" }
    expectEqual(PlaybookBackupStore.load(for: graphA, defaults: backupDefaults).remote, "https://github.com/me/graphitree-playbook.git", "each graph keeps its own repo")
    expectEqual(PlaybookBackup.defaultRepoName(singleRepo: nil), "graphitree-playbook", "the machine-wide graph's repo keeps the plain name")
    expectEqual(PlaybookBackup.defaultRepoName(singleRepo: "my app"), "graphitree-playbook-my-app", "a single repo's graph gets a repo named after it")
}

/// Decisions of every kind about projects in two separate graphs, and one whose project can't be
/// told, in a folder that has moved.
struct MadeUpDecisions {
    let made: MadeUpRoot
    var out: URL { made.out }
    /// As the command works it out, from the folders on disk.
    var arrangement: Arrangement { BackupJob.arrangement(outDirectory: out) }

    static let decisions: [CurationAction] = [
        .hidePath(glob: "work/shop/src/old/**", note: "work/shop/src/old/"),
        .hideNode(id: "work/shop|src/cart.ts|function|total", label: "total"),
        .keep(findingID: "generated:work/shop/src/gen/", note: "gen/"),
        .keep(findingID: "duplicate:work/till", note: "work/till"),
        // A project that has since gone from the disk.
        .hideNode(id: "work/gone|src/a.ts|function|a", label: "a"),
        // For everywhere, but only one graph has a project of that name.
        .hidePath(glob: "**/shop/**", note: ""),
        .keep(findingID: "generated:home/notes/src/gen/", note: "gen/"),
        .rejectLink(source: "home/notes|src/a.ts|function|a", target: "home/notes|src/b.ts|function|b", relation: "calls", note: "a to b"),
        // What Graph health writes when the same files are in two projects.
        .hidePath(glob: "home/notes/copy/**", note: "Duplicate of work/shop"),
        .hidePath(glob: "**/dist/**", note: "dist"),
        // graphify's id, which the move couldn't match, so nothing says whose it is.
        .hideNode(id: "shop_gone_oldthing", label: "oldThing()"),
    ]

    init(_ root: URL) throws {
        made = try MadeUpRoot(root)
        try DataFolder.mark(made.out)
        let own = FolderPurpose(id: "label-1", title: "Shop floor", guideText: "What the shop runs on.")
        try FolderFile.save(FolderMap(folders: [
            FolderLabel(path: "work", purpose: own, holdsProjects: true),
            FolderLabel(path: "home", purpose: .personal, holdsProjects: true),
        ], placement: ["work/gone": .leftOut(reason: "Left out", from: "work")], kinds: FolderPurpose.defaults + [own]), to: out)
        try LeftOut(lines: [
            .init(project: "home/old", pattern: ""), .init(project: "work/shop", pattern: "src/legacy/**"),
            .init(project: LeftOut.everyProject, pattern: "**/*.snap"), .init(project: LeftOut.everyProject, pattern: "**/till/"),
        ]).save(to: out)
        for decision in Self.decisions { try decide(decision) }
        // What else can be in the folder, from graphify and from Graphitree itself.
        for other in ["graph.json", "manifest.json", "graph.html", ".graphify_labels.json", "cache/semantic/v1/a.json", "seeds.json"] { try abWrite(abGraphJSON, out.appendingPathComponent(other)) }
        try PlaybookFile.save(Playbook(libraries: [PlaybookLibrary(name: "Vaul")]), to: out)
    }

    var logURL: URL { out.appendingPathComponent("curation.jsonl") }

    func decide(_ action: CurationAction) throws {
        var log = try CurationLog(url: logURL)
        try log.append(log.entries(for: [action], at: anOldDate))
    }

    func undoLast() throws {
        var log = try CurationLog(url: logURL)
        guard let last = log.entries.last else { return }
        try log.append(log.revocations(of: [last.id], at: anOldDate))
    }

    func backup(_ graphID: String, _ given: Arrangement? = nil) throws -> BackupBundle {
        try BackupContents.build(graphID: graphID, arrangement: given ?? arrangement, outDirectory: out)
    }
}

/// Everything a backup says, the names of its files included.
func text(_ bundle: BackupBundle) -> String {
    bundle.files.sorted { $0.key < $1.key }.map { $0.key + "\n" + String(decoding: $0.value, as: UTF8.self) }.joined(separator: "\n")
}

func text(_ bundle: BackupBundle, _ name: String) -> String { String(decoding: bundle.files[name] ?? Data(), as: UTF8.self) }

func backupContentsChecks() throws {
    let base = try checkFolder("backup")
    defer { try? FileManager.default.removeItem(at: base) }
    let manager = FileManager.default
    let decided = try MadeUpDecisions(base.appendingPathComponent("repos", isDirectory: true))
    let out = decided.out

    // MARK: What a backup holds

    let workBackup = try decided.backup("w"), homeBackup = try decided.backup("h")
    for backup in [workBackup, homeBackup] {
        expectEqual(Set(backup.files.keys), ["README.md", "folders.json", "graphs.json", "curation.jsonl", "left-out.json"], "a backup holds your decisions and nothing else")
    }
    // Review focus 5
    for trace in ["work/", "shop", "Shop", "till"] { check(!text(homeBackup).contains(trace), "nothing about a work project is in the home backup, kept findings included: no \(trace)") }
    check(!text(workBackup).contains("home/"), "and nothing about a home project is in the work one")
    for decision in ["work/shop/src/old/**", "work/shop|src/cart.ts|function|total", "generated:work/shop/src/gen/", "duplicate:work/till", "**/shop/**", "src/legacy/**", "**/till/", "Shop floor"] {
        check(text(workBackup).contains(decision), "it's in the work one: \(decision)")
    }
    check(text(workBackup).contains("work/gone|src/a.ts|function|a"), "a project that's gone goes with its main folder, not with the home graph")
    for decision in ["generated:home/notes/src/gen/", "home/notes|src/b.ts|function|b", "home/notes/copy/**", "home/old"] { check(text(homeBackup).contains(decision), "the home one has its own: \(decision)") }
    for backup in [workBackup, homeBackup] {
        check(text(backup).contains("**/dist/**") && text(backup).contains("**/*.snap"), "what's for every project goes in each")
        expectEqual(backup.untold.count, 1, "a line whose project can't be told goes in no backup, and is counted")
        check(!text(backup).contains("shop_gone_oldthing"), "so it's in neither")
    }
    expectEqual(homeBackup.untold, ["Hide \"oldThing\""], "and Back Up can name it")
    func playbookNote(_ isBackedUp: Bool) throws -> String? {
        try BackupContents.build(graphID: "h", arrangement: decided.arrangement, outDirectory: out, isPlaybookBackedUp: isBackedUp).items.first { $0.title == "Your Playbook" }?.why
    }
    expectEqual([try playbookNote(true), try playbookNote(false)], ["It has a backup of its own, set up in the Playbook.", "It isn't backed up anywhere now. Set that up in the Playbook."], "Back Up says whether the Playbook is safe elsewhere")
    expectEqual([workBackup.decisions, homeBackup.decisions], [10, 6], "a backup says how many decisions it has")
    expectEqual(homeBackup.projects, ["home/notes"], "and which projects it's about, less the ones left out")
    let homeFolder = base.appendingPathComponent("home-backup")
    for (name, data) in homeBackup.files { try abWrite(String(decoding: data, as: UTF8.self), homeFolder.appendingPathComponent(name)) }
    expectEqual(FolderFile.load(from: homeFolder)?.folders.map(\.path), ["home"], "the labels of its own folders are there")
    expectEqual(GraphPlans.load(from: homeFolder)?.map(\.id), ["h"], "and its own graph")

    try decided.decide(.hideNode(id: "work/till|src/b.ts|function|b", label: "b"))
    try decided.undoLast()
    try decided.decide(.hideNode(id: "till_old", label: "old()"))
    try decided.undoLast()
    let undoneWork = try decided.backup("w"), undoneHome = try decided.backup("h")
    for undone in [undoneWork, undoneHome] { check(!text(undone, "curation.jsonl").contains("revoke") && !text(undone).contains("work/till|"), "a decision you undid is in no separate graph's backup") }
    expectEqual(undoneHome.untold.count, 1, "one that's undone isn't counted as missing")

    // MARK: Whose a decision is

    var arranged = decided.arrangement
    let kept = try Data(contentsOf: decided.logURL)
    /// The graphs whose backup has a decision that's made on its own.
    func graphs(_ action: CurationAction) throws -> [String] {
        try manager.removeItem(at: decided.logURL)
        try decided.decide(action)
        return try ["w", "h"].filter { !text(try decided.backup($0, arranged), "curation.jsonl").isEmpty }
    }
    for (glob, expected, why) in [
        ("work/**", ["w"], "a whole main folder goes with its graph"), ("work/*/dist/**", ["w"], "so does a pattern inside it"),
        ("*/till/**", ["w"], "a pattern that names one graph's project goes with that one"), ("till", ["w"], "however it's written"),
        ("home/notes/src/a.ts", ["h"], "one file goes with its project"), ("**/node_modules/**", ["w", "h"], "what tools make is for every project"), ("*.snap", ["w", "h"], "and so is a kind of file"), ("*.min.js", ["w", "h"], "also one with two endings"),
        ("gone-client-*", [], "a name that no project has can be a client's that has gone, so it's in neither"), ("*.gone-client.json", [], "nor is one with more of a name in it"),
        ("elsewhere/x/**", [], "a folder nobody has labelled can't be told"),
    ] { expectEqual(try graphs(.hidePath(glob: glob, note: "")), expected, why) }
    for folder in ["work/shop/acme-invoices", "work/shop/apps/blue-fox", "work/shop/coverage", "work/shop/design", "home/notes/design", "work/shop/a/b/c/deep-fox", "work/shop/notes/acme-lime", "home/notes/node_modules/acme-invoices"] {
        try manager.createDirectory(atPath: decided.made.at(folder), withIntermediateDirectories: true)
    }
    try abWrite("", URL(fileURLWithPath: decided.made.at("work/shop/a/b/acme-prices.ts")))
    for (glob, expected, why) in [
        ("acme-invoices", ["w"], "a folder's name can be a client's, so one that only one graph's projects have goes with that graph"), ("**/blue-fox/**", ["w"], "also a level down"),
        ("acme-*/", ["w"], "or with a star in it"), ("**/deep-fox/**", ["w"], "or a long way down"),
        ("acme-prices.ts", ["w"], "a file's name can be one too"), ("**/design/acme-*/**", ["w"], "one telling name is enough"),
        ("**/notes/acme-lime/**", ["w"], "also beside a name that's a project of the other graph"), ("**/shop/acme-invoices/**", ["w"], "a project's own name is something a graph has"),
        ("**/home/acme-invoices/**", [], "and one that no graph has all of is in neither"),
        ("**/design/**", ["w", "h"], "one that both have is for every project"), ("**/coverage/**", ["w", "h"], "and so is one that any project can have"),
    ] { expectEqual(try graphs(.hidePath(glob: glob, note: "")), expected, why) }
    for folder in ["work/shop/acme-invoices", "work/shop/a", "work/shop/notes", "work/shop/apps", "work/shop/coverage", "work/shop/design", "home/notes/design", "home/notes/node_modules"] { try manager.removeItem(atPath: decided.made.at(folder)) }
    for ending in ["d", "gen", "generated", "g", "pb", "test", "spec"] { expectEqual(try graphs(.hidePath(glob: "*.\(ending).ts", note: "")), ["w", "h"], "a kind of file can have two endings: .\(ending)") }
    try decided.made.repo("home/build")
    arranged = decided.arrangement
    expectEqual(try graphs(.hidePath(glob: "**/build/**", note: "")), ["h"], "a project that's called what a tool calls its folder is still that graph's")
    try manager.removeItem(atPath: decided.made.at("home/build"))
    arranged = decided.arrangement
    expectEqual(try graphs(.rejectLink(source: "home/notes|a.ts|function|a", target: "work/shop|b.ts|function|b", relation: "calls", note: "")), [], "a link between two graphs is about both, so it's in neither")
    try kept.write(to: decided.logURL)

    // MARK: Projects that moved about

    let map = try Data(contentsOf: out.appendingPathComponent(FolderFile.fileName))
    try decided.made.repo("home/garden")
    var placed = FolderFile.load(from: out) ?? FolderMap()
    placed.placement["home/notes"] = .area("work")
    try FolderFile.save(placed, to: out)
    let homeWithout = try decided.backup("h"), workWith = try decided.backup("w")
    check(!text(homeWithout).contains("home/notes"), "a project you put in the other graph leaves the first one's backup")
    check(text(workWith).contains("generated:home/notes/src/gen/"), "and is in the other's")
    try manager.moveItem(at: URL(fileURLWithPath: decided.made.at("work")), to: base.appendingPathComponent("work-elsewhere"))
    let withoutWork = try decided.backup("h")
    for trace in ["work/", "shop", "home/notes"] { check(!text(withoutWork).contains(trace), "while a graph's folder isn't there, nothing of it goes to the other graph's backup: no \(trace)") }
    // The project in home/ is still the other graph's, so that graph's backup goes on, with all it had.
    expectEqual(decided.arrangement.graphs.map(\.id), ["w", "h"], "a graph stays while a project you put in it is here")
    let workAway = try decided.backup("w")
    for file in workWith.files.keys.sorted() where file != BackupContents.readmeName { expectEqual(text(workAway, file), text(workWith, file), "and its backup loses nothing while its folder isn't there: \(file)") }
    expectEqual(workAway.untold, workWith.untold, "nor is there more that's in no backup")
    // With nothing in it that's here, it isn't shown.
    placed.placement["home/notes"] = nil
    try FolderFile.save(placed, to: out)
    let saved = GraphPlans.load(from: out) ?? []
    var shown = decided.arrangement.graphs
    expectEqual(shown.map(\.id), ["h"], "a graph that nothing here is in isn't shown")
    for place in shown.indices { shown[place].backup.when = .daily }
    let updated = GraphPlans.updating(saved, with: shown)
    expectEqual(updated.map(\.id), ["w", "h"], "nor does a change in Back Up forget that graph")
    expectEqual(updated.map(\.backup.when), [saved[0].backup.when, .daily], "and it changes only the one that's shown")
    try manager.moveItem(at: base.appendingPathComponent("work-elsewhere"), to: URL(fileURLWithPath: decided.made.at("work")))
    try manager.removeItem(atPath: decided.made.at("home/garden"))
    try map.write(to: out.appendingPathComponent(FolderFile.fileName))

    try decided.made.repo("club/darts")
    for (glob, note) in [("club/darts/out/**", ""), ("**/club/**", ""), ("home/notes/more/**", "Duplicate of club/darts"), ("work/shop/more/**", "Duplicate of club/darts")] { try decided.decide(.hidePath(glob: glob, note: note)) }
    for graph in ["w", "h"] {
        let backup = try decided.backup(graph)
        check(!text(backup).contains("club"), "a new main folder goes to no account until you've said which graph it's in, by path, pattern or note")
        expectEqual(backup.untold.filter { $0.contains("club") }, ["Hide club/darts/out/**", "Hide **/club/**"], "and what you decided about it is counted")
    }
    func newFolders() -> [[String]] {
        let shown = decided.arrangement, owners = DecisionOwners(arrangement: shown, map: FolderFile.load(from: out), plans: GraphPlans.load(from: out))
        return shown.graphs.map(owners.newFolders)
    }
    expectEqual(newFolders(), [["club"], []], "Back Up names it on the first graph's card, where it's shown")
    let nobody = GitAccounts(rules: .empty, logins: [], loginByFolder: [:])
    let asking = BackupWarnings.warnings(graph: decided.arrangement.graphs[0], arrangement: decided.arrangement, accounts: nobody, root: decided.made.root.path, newFolders: ["club"], dismissed: [])
    expectEqual(asking.flatMap(\.buttons).map(\.title), ["Keep in Work"], "and asks")
    try GraphPlans.change(in: out) { GraphPlans.updating($0, with: decided.arrangement.graphs) }
    expectEqual(newFolders(), [["club"], []], "changing a schedule isn't an answer")
    try GraphPlans.change(in: out) { GraphPlans.placing(["club"], in: "h", $0 ?? []) }
    let workWithout = try decided.backup("w"), homeWith = try decided.backup("h")
    check(text(homeWith).contains("club/darts/out/**") && !text(workWithout).contains("club"), "saying which graph it's in puts it in that backup, and only there")
    expectEqual(newFolders(), [[], []], "and the question is gone")

    // Labels that give one name are one area, called after its first folder, and folders are sorted.
    try decided.made.repo("hobby/kite")
    try decided.made.repo("attic/lamp")
    expectEqual(newFolders(), [["attic"], ["hobby"]], "a label that's only suggested from a folder's name doesn't put it in a backup")
    expectEqual(decided.arrangement.graph(ofProject: "home/notes")?.id, "h", "nor does such a folder move the others to another graph")
    let opened = decided.arrangement
    var labelled = opened
    if let attic = labelled.labels.firstIndex(where: { $0.path == "attic" }) { labelled.labels[attic].purpose = .personal }
    labelled.setNote("Runs the shop. See home/notes for how.", forFolder: "work")
    try labelled.save(from: opened, in: decided.made.source)
    let sharing = try decided.backup("h"), other = try decided.backup("w")
    check(other.untold.contains("The note on work") && !text(other).contains("Runs the shop"), "a folder's note that names the other graph's project stays here, and is counted")
    check(text(sharing).contains(#""path" : "attic""#) && text(sharing).contains("generated:home/notes/src/gen/"), "a folder you gave the same label as another goes where that one is")
    check(!text(other).contains("home/") && !text(other).contains("attic"), "and neither is in the other graph's backup")
    try map.write(to: out.appendingPathComponent(FolderFile.fileName))
    try GraphPlans.save(saved, to: out)
    for folder in ["club", "hobby", "attic"] { try manager.removeItem(atPath: decided.made.at(folder)) }

    // MARK: When nothing should go out

    for name in [FolderFile.fileName, GraphPlans.fileName, LeftOut.fileName] {
        let url = out.appendingPathComponent(name), good = try Data(contentsOf: url)
        try abWrite("{", url)
        check(problem { try decided.backup("h", arranged) }?.contains(name) == true, "\(name) that can't be read stops the backup, rather than empty a good one")
        if name == GraphPlans.fileName {
            check(problem { try GraphPlans.change(in: out) { GraphPlans.updating($0, with: arranged.graphs) } } != nil, "and Back Up doesn't write over it")
        }
        try good.write(to: url)
    }
    try Data([0xFF, 0xFE, 0x00]).write(to: decided.logURL)
    check(problem { try decided.backup("h", arranged) } != nil, "so do cleanup decisions that aren't text")
    try kept.write(to: decided.logURL)
    try manager.removeItem(at: out.appendingPathComponent(DataFolder.markerName))
    check(problem { try decided.backup("h", arranged) }?.contains("haven't moved") == true, "a folder that hasn't moved yet isn't backed up")
    try DataFolder.mark(out)

    // MARK: One graph

    try abWrite(String(decoding: kept, as: UTF8.self) + "not a decision\n", decided.logURL)
    try GraphPlans.save([GraphPlan(id: "all", name: "Machine-wide", areaIDs: ["work", "home"], isHome: true)], to: out)
    let whole = try decided.backup("all")
    for name in [FolderFile.fileName, GraphPlans.fileName, LeftOut.fileName, "curation.jsonl"] {
        expectEqual(whole.files[name], try Data(contentsOf: out.appendingPathComponent(name)), "with one graph, \(name) is saved as it is")
    }
    expectEqual(whole.untold.count, 0, "because there's no other backup for anything to be in")
    for name in ["curation.jsonl", LeftOut.fileName] { try manager.removeItem(at: out.appendingPathComponent(name)) }
    expectEqual(try decided.backup("all").files.count, 5, "with nothing decided yet, the files are still there")
    expectEqual(try decided.backup("all").decisions, 0, "and say nothing")

    // MARK: Whether anything changed

    let same = try MadeUpDecisions(base.appendingPathComponent("same", isDirectory: true))
    let work = try same.backup("w").fingerprint, home = try same.backup("h").fingerprint
    check(work != home, "each graph's decisions have a mark of their own")
    try FolderFile.save(FolderFile.load(from: same.out) ?? FolderMap(), to: same.out)
    try LeftOut.load(from: same.out).save(to: same.out)
    try manager.setAttributes([.modificationDate: Date.now.addingTimeInterval(60)], ofItemAtPath: same.logURL.path)
    try abWrite("{}", same.out.appendingPathComponent("graph.json"))
    try same.made.repo("home/garden")
    let savedAgain = try same.backup("h")
    expectEqual(savedAgain.fingerprint, home, "saving the same again, a new index or a new project isn't a change")
    check(text(savedAgain, "README.md").contains("home/garden"), "though the new project is in the README")
    try same.decide(.hidePath(glob: "home/garden/out/**", note: ""))
    let decidedMore = try same.backup("h")
    check(decidedMore.fingerprint != home, "a new decision is")
    expectEqual(try same.backup("w").fingerprint, work, "but not for the other graph")

    // MARK: Backing up to a repo

    let store = abTemp("backups")
    let bare = abTemp("remote").appendingPathComponent("kb.git")
    try abGit(["init", "--quiet", "--bare", "-b", "main", bare.path], in: store)
    func committed(_ name: String, at commit: String = "main") throws -> String { try abGit(["--git-dir", bare.path, "show", "\(commit):\(name)"], in: store).output }
    // What 0.11 pushed: the graph in parts, what AI made of it, and the decisions.
    let before = abTemp("before")
    try abGit(["clone", "--quiet", bare.path, before.path], in: before.deletingLastPathComponent())
    try abGit(["checkout", "--quiet", "-B", "main"], in: before)
    for (name, content) in ["README.md": "A backup of a graph, written by Graphitree.", "graph/_index.json": "{}", "graph/home/notes.json": abGraphJSON, "cache/semantic/v1/a.json": "{}", ".graphify_labels.json": "{}", "folders.json": "{}"] {
        try abWrite(content, before.appendingPathComponent(name))
    }
    try abGit(["add", "-A"], in: before)
    try abGit(["commit", "--quiet", "-m", "Back up Home"], in: before)
    try abGit(["push", "--quiet", "origin", "main"], in: before)
    try GraphPlans.save([
        GraphPlan(id: "w", name: "Work", areaIDs: ["work"]),
        GraphPlan(id: "h", name: "Home", areaIDs: ["home"], backup: BackupPlan(destination: .github, login: "home-me", repo: "home-kb", when: .manual), isHome: true),
    ], to: same.out)
    guard let graph = same.arrangement.graphs.first(where: { $0.id == "h" }) else { return check(false, "the home graph is there") }
    let me = GitIdentity(name: "Home Me", email: "home@example.com")
    func backUp(_ message: String) throws -> BackupOutcome {
        try BackupRunner.run(bundle: same.backup("h"), graph: graph, identity: me, message: message, store: store, remote: bare.path, createRepo: false)
    }
    let mirror = BackupStore.mirror(for: graph.backup, graph: graph, in: store)
    try abGit(["clone", "--quiet", bare.path, mirror.path], in: store)
    let lines = BackupDiff.lines(bundle: try same.backup("h"), mirror: mirror)
    expectEqual(lines.filter { $0.status == "D" }.map(\.path), [".graphify_labels.json", "cache/semantic/", "graph/"], "Review lists what comes out of an older backup")
    check(lines.filter { $0.status == "D" }.allSatisfy { $0.detail.contains("history keeps") }, "and that the repo's history keeps it")
    check(BackupDiff.note(lines)?.contains("ordinary commit") == true, "and says so before the first one")

    let first = try backUp("First backup")
    check(first.commit != nil && first.pushed, "the first backup commits and pushes")
    expectEqual(try abGit(["--git-dir", bare.path, "log", "-1", "--format=%an <%ae>", "main"], in: store).output.trimmingCharacters(in: .whitespacesAndNewlines), "Home Me <home@example.com>", "the commit is signed as the account's identity")
    let tree = Set(try abGit(["--git-dir", bare.path, "ls-tree", "-r", "--name-only", "main"], in: store).output.split(separator: "\n").map(String.init))
    expectEqual(tree, BackupContents.fileNames, "the repo holds the same five files")
    let removed = try abGit(["--git-dir", bare.path, "show", "--diff-filter=D", "--name-only", "--format=", "main"], in: store).output
    check(removed.contains("graph/_index.json"), "the next backup takes the graph files out")
    expectEqual(try committed("graph/home/notes.json", at: "main~1"), abGraphJSON, "and history keeps them")
    let after = BackupDiff.lines(bundle: try same.backup("h"), mirror: mirror)
    check(after.isEmpty && BackupDiff.note(after) == nil, "Review shows nothing to change right after a backup")
    let repeated = try backUp("Again")
    check(repeated.commit == nil && !repeated.pushed, "backing up again with no changes commits nothing")
    try same.decide(.hidePath(glob: "home/notes/out/**", note: ""))
    let changed = BackupDiff.lines(bundle: try same.backup("h"), mirror: mirror)
    expectEqual(changed.map { $0.status + " " + $0.path }, ["M curation.jsonl"], "Review shows the file a decision changed")
    _ = try backUp("One more")
    let pushedRules = try committed("curation.jsonl")
    check(pushedRules.contains("home/notes/out/**"), "and the next backup has it")
    expectEqual(BackupStore.records(in: store)["h"]?.decisions, try same.backup("h").fingerprint, "the last backup is recorded, with what it held")
    check(BackupMessages.defaultMessage(graph: graph, decisions: 1).hasPrefix("Back up Home: 1 decision, "), "the message counts decisions")

    // A commit pushed from elsewhere is taken in; split histories stop the backup.
    let elsewhere = abTemp("elsewhere")
    try abGit(["clone", "--quiet", bare.path, elsewhere.appendingPathComponent("kb").path], in: elsewhere)
    try abWrite("A backup \(BackupContents.mark), from another Mac.\n", elsewhere.appendingPathComponent("kb/README.md"))
    try abGit(["add", "-A"], in: elsewhere.appendingPathComponent("kb"))
    try abGit(["commit", "--quiet", "-m", "From another Mac"], in: elsewhere.appendingPathComponent("kb"))
    try abGit(["push", "--quiet", "origin", "main"], in: elsewhere.appendingPathComponent("kb"))
    try same.decide(.hidePath(glob: "home/notes/tmp/**", note: ""))
    let caughtUp = try backUp("After another Mac")
    check(caughtUp.pushed, "a commit pushed from elsewhere is taken in first, then the backup goes on top")
    try abWrite("local\n", mirror.appendingPathComponent("LOCAL.md"))
    try abGit(["add", "-A"], in: mirror)
    try abGit(["commit", "--quiet", "-m", "Only on this Mac"], in: mirror)
    try abWrite("other\n", elsewhere.appendingPathComponent("kb/OTHER.md"))
    try abGit(["pull", "--quiet", "--ff-only"], in: elsewhere.appendingPathComponent("kb"))
    try abGit(["add", "-A"], in: elsewhere.appendingPathComponent("kb"))
    try abGit(["commit", "--quiet", "-m", "Split from this Mac"], in: elsewhere.appendingPathComponent("kb"))
    try abGit(["push", "--quiet", "origin", "main"], in: elsewhere.appendingPathComponent("kb"))
    let remoteHead = try abGit(["--git-dir", bare.path, "rev-parse", "main"], in: store).output
    check((try? backUp("Diverged")) == nil, "split histories stop the backup")
    expectEqual(try abGit(["--git-dir", bare.path, "rev-parse", "main"], in: store).output, remoteHead, "and nothing is pushed over the other Mac's work")
    check(BackupStore.records(in: store)[graph.id]?.lastError != nil, "the failure is recorded")

    var local = graph
    local.backup = BackupPlan(destination: .local)
    let localOutcome = try BackupRunner.run(bundle: same.backup("h"), graph: local, identity: me, message: "Local", store: store)
    check(localOutcome.commit != nil && !localOutcome.pushed, "a this-Mac-only backup commits without pushing")

    for folder in [store, bare.deletingLastPathComponent(), before, elsewhere] { try? manager.removeItem(at: folder) }
}

/// Where a backup may go: a repo that's empty or Graphitree's own, and that only its owner can see.
func backupTargetChecks() throws {
    let place = abTemp("backup-target"), manager = FileManager.default
    defer { try? manager.removeItem(at: place) }
    /// A made-up GitHub repo with these files on a branch. None makes an empty one.
    func repo(_ name: String, _ files: [String: String] = [:], branch: String = "main") throws -> URL {
        let bare = place.appendingPathComponent("\(name).git")
        try abGit(["init", "--quiet", "--bare", "-b", branch, bare.path], in: place)
        guard !files.isEmpty else { return bare }
        let work = place.appendingPathComponent("\(name)-work")
        try abGit(["clone", "--quiet", bare.path, work.path], in: place)
        try abGit(["checkout", "--quiet", "-B", branch], in: work)
        for (path, text) in files { try abWrite(text, work.appendingPathComponent(path)) }
        try abGit(["add", "-A"], in: work)
        try abGit(["commit", "--quiet", "-m", "Mine"], in: work)
        try abGit(["push", "--quiet", "origin", branch], in: work)
        return bare
    }
    /// Every branch with its commit and files, so any push shows.
    func state(_ bare: URL) throws -> [String] {
        try abGit(["--git-dir", bare.path, "for-each-ref", "--format=%(refname:short) %(objectname)"], in: place).output.split(separator: "\n").map { line in
            let branch = String(line.split(separator: " ")[0])
            return line + " " + (try abGit(["--git-dir", bare.path, "ls-tree", "-r", "--name-only", branch], in: place).output.split(separator: "\n").joined(separator: ","))
        }
    }
    let site = ["index.html": "<p>Hi</p>", "src/app.js": "go()", "README.md": "# My site"]

    // MARK: The Playbook

    let book = place.appendingPathComponent("book")
    try PlaybookFile.save(Playbook(libraries: [PlaybookLibrary(name: "Vaul")]), to: book)
    func backUpBook(to bare: URL, from folder: URL? = nil, mirror: String = UUID().uuidString, replacing: Bool = false, look: BackupRemote.Look? = nil) -> PlaybookError? {
        do {
            try PlaybookBackup.backUp(from: folder ?? book, to: place.appendingPathComponent("mirrors/\(mirror)"), remote: bare.path, account: "home-me", replacing: replacing, look: look)
            return nil
        } catch { return error as? PlaybookError ?? PlaybookError(message: error.localizedDescription) }
    }
    for (name, branch) in [("site", "main"), ("old-site", "master")] {
        let bare = try repo(name, site, branch: branch), before = try state(bare)
        let stop = backUpBook(to: bare, mirror: name)
        check(stop?.message.contains("index.html") == true, "the Playbook isn't backed up over other files on \(branch), and says which it found")
        check(backUpBook(to: bare, mirror: name) != nil && backUpBook(to: bare, mirror: name, replacing: true) != nil, "nor on the next try, nor when told to replace the repo's playbook")
        expectEqual(try state(bare), before, "and the repo stays as it was")
        check(!manager.fileExists(atPath: place.appendingPathComponent("mirrors/\(name)").path), "with no copy of it left behind")
    }
    let newer = try repo("newer", ["playbook.json": "{ from a later version", "PLAYBOOK.md": PlaybookFile.markdown(Playbook())]), newerBefore = try state(newer)
    check(backUpBook(to: newer)?.message.contains("can't be read") == true, "a playbook there that this version can't read stops it too")
    expectEqual(try state(newer), newerBefore, "rather than go under this Mac's")
    // Someone's data folder in a repo of its own, which has a playbook too.
    let whole = try repo("whole", ["PLAYBOOK.md": PlaybookFile.markdown(PlaybookFile.load(from: book)), "playbook.json": String(contentsOf: book.appendingPathComponent("playbook.json"), encoding: .utf8), "curation.jsonl": "", "folders.json": "{}"])
    let wholeBefore = try state(whole)
    for replacing in [false, true] {
        let stop = backUpBook(to: whole, replacing: replacing)?.message ?? "nothing"
        check(stop.contains("curation.jsonl, folders.json.") && !stop.contains("PLAYBOOK.md"), "a repo with the same playbook and more is left alone, and only the rest is named: \(stop)")
    }
    expectEqual(try state(whole), wholeBefore, "so nothing in it goes")
    let ours = try repo("ours")
    check(backUpBook(to: ours, mirror: "ours") == nil, "an empty repo takes one")
    try PlaybookFile.save(Playbook(libraries: [PlaybookLibrary(name: "cmdk")]), to: book)
    check(backUpBook(to: ours, mirror: "ours") == nil, "and so does one with an earlier backup")

    /// The repo deleted on GitHub and made again under the same name.
    func makeAgain(_ bare: URL, _ files: [String: String] = [:], branch: String = "main") throws {
        try manager.removeItem(at: bare)
        let name = bare.deletingPathExtension().lastPathComponent
        try? manager.removeItem(at: place.appendingPathComponent("\(name)-work"))
        _ = try repo(name, files, branch: branch)
    }
    let oursFiles = try state(ours)
    try makeAgain(ours)
    check(backUpBook(to: ours, mirror: "ours") == nil, "a repo that was deleted and made again takes a backup")
    expectEqual(try state(ours), oursFiles, "with everything in it, though nothing changed since the last one")
    try makeAgain(ours, site, branch: "master")
    let taken = try state(ours)
    check(backUpBook(to: ours, mirror: "ours")?.message.contains("index.html") == true, "unless it has someone's files now, on any branch")
    expectEqual(try state(ours), taken, "which stay")
    try makeAgain(ours)
    check(backUpBook(to: ours, mirror: "ours") == nil, "and it goes on once it's empty again")

    // jane/work-kb and jane-work/kb share a folder here, because of how it's named.
    let mineFirst = try repo("mine-first"), theirsNext = try repo("theirs-next")
    func commits(_ bare: URL) throws -> String { try abGit(["--git-dir", bare.path, "rev-list", "--count", "main"], in: place).output.trimmingCharacters(in: .whitespacesAndNewlines) }
    check(backUpBook(to: mineFirst, mirror: "shared") == nil, "a playbook is backed up")
    try PlaybookFile.save(Playbook(libraries: [PlaybookLibrary(name: "Zod")]), to: book)
    check(backUpBook(to: theirsNext, mirror: "shared") == nil, "and another, whose repo shares the folder on this Mac")
    expectEqual([try commits(mineFirst), try commits(theirsNext)], ["1", "1"], "without one's history going to the other")
    check(backUpBook(to: mineFirst, mirror: "shared")?.remoteCopy != nil, "and what's in a repo this folder wasn't for counts as not seen here")

    // MARK: Who can see it

    // Without an answer made up here, only a repo on this Mac needs no asking.
    let elsewhere = "https://example.invalid/home-me/kb.git"
    check(problem { try PlaybookBackup.backUp(from: book, to: place.appendingPathComponent("mirrors/elsewhere"), remote: elsewhere, account: "home-me") }?.contains("can't be checked") == true, "the Playbook goes nowhere that can't be asked who sees it")

    func answers(_ visibility: BackupRemote.Visibility) -> BackupRemote.Look { { _ in visibility } }
    struct Offline: LocalizedError { var errorDescription: String? { "GitHub didn't answer." } }
    try PlaybookFile.save(Playbook(libraries: [PlaybookLibrary(name: "Sonner")]), to: book)
    let oursBefore = try state(ours)
    check(backUpBook(to: ours, mirror: "ours", look: answers(.everyone))?.message.contains("public") == true, "a repo that has gone public gets no Playbook")
    check(backUpBook(to: ours, mirror: "ours", look: { _ in throw Offline() })?.message == "GitHub didn't answer.", "nor one GitHub says nothing about")
    check(backUpBook(to: ours, mirror: "ours", look: answers(.missing)) != nil, "nor one GitHub doesn't show")
    expectEqual(try state(ours), oursBefore, "and nothing is pushed")
    check(backUpBook(to: ours, mirror: "ours", look: answers(.onlyOwner)) == nil, "a private one gets it")
    let oursAfter = try state(ours)
    check(oursAfter != oursBefore, "with the change")
    func seen(_ answer: String) throws -> BackupRemote.Visibility { try BackupRemote.visibility(answer, of: "home-me", name: "kb") }
    expectEqual(try seen("private Home-Me\n"), .onlyOwner, "GitHub's word for a private repo is read")
    for word in ["public home-me\n", "internal home-me\n", "null null\n", ""] { expectEqual(try seen(word), .everyone, "\(word.debugDescription) doesn't count as private") }
    check(problem { _ = try seen("private big-shop\n") }?.contains("belongs to big-shop now") == true, "nor does one that moved to an organization, whose members may see it")
    check(problem { _ = try seen("private\n") } != nil, "nor one GitHub doesn't name the owner of")
    expectEqual(BackupRemote.repo(at: "https://github.com/home-me/my.kb.git").map { [$0.login, $0.name] }, ["home-me", "my.kb"], "a repo is told from its address")
    for address in ["https://example.com/home-me/kb.git", "https://github.com/home-me", "git@github.com:home-me/kb.git"] { check(BackupRemote.repo(at: address) == nil, "and \(address) isn't one GitHub can be asked about") }

    func warned(_ repo: String, _ visibility: BackupRemote.Visibility?, _ holdsOthers: Bool) -> [String] {
        let graph = GraphPlan(id: "h", name: "Home", areaIDs: ["home"], backup: BackupPlan(destination: .github, login: "home-me", repo: repo, when: .manual), isHome: true)
        let nobody = GitAccounts(rules: .empty, logins: [], loginByFolder: [:])
        return BackupWarnings.warnings(graph: graph, arrangement: Arrangement(labels: []), accounts: nobody, root: place.path, newFolders: [], visibility: visibility, holdsOthersFiles: holdsOthers, dismissed: ["history-h", "repo-h"]).flatMap { [$0.title] + $0.buttons.map(\.title) }
    }
    expectEqual(warned("kb", .everyone, false), ["kb is public", "Start home-kb"], "Back Up says when the repo is public, and offers a new one")
    expectEqual(warned("site", .onlyOwner, true), ["site already holds other files", "Start home-kb"], "and when it holds other files, with no way to go on there")
    expectEqual(warned("home-kb", .onlyOwner, false) + warned("home-kb", .missing, false) + warned("home-kb", nil, false), [], "and nothing about a private one, a new one, or one not asked about yet")

    // MARK: A graph

    let store = place.appendingPathComponent("store")
    let graph = GraphPlan(id: "h", name: "Home", areaIDs: ["home"], backup: BackupPlan(destination: .github, login: "home-me", repo: "home-kb", when: .manual), isHome: true)
    func backUpGraph(_ name: String, to bare: URL, note: String = "", look: BackupRemote.Look? = nil) -> PlaybookError? {
        let files = [BackupContents.readmeName: Data("A backup \(BackupContents.mark). \(note)".utf8), BackupContents.rulesName: Data()]
        do {
            _ = try BackupRunner.run(bundle: BackupBundle(graphID: "h", files: files, items: [], projects: [], decisions: 0, untold: []), graph: graph, identity: nil, message: "Back up", store: store.appendingPathComponent(name), remote: bare.path, createRepo: false, look: look)
            return nil
        } catch { return error as? PlaybookError ?? PlaybookError(message: error.localizedDescription) }
    }
    for (name, files) in [("shop", site), ("a-playbook", ["playbook.json": "{}", "PLAYBOOK.md": PlaybookFile.markdown(Playbook())])] {
        let bare = try repo(name, files), before = try state(bare)
        check(backUpGraph(name, to: bare)?.message.contains(files.keys.sorted()[0]) == true, "a graph isn't backed up over the files in \(name), and says which it found")
        expectEqual(try state(bare), before, "and the repo stays as it was")
        expectEqual(try manager.contentsOfDirectory(atPath: store.appendingPathComponent(name).path).filter { !$0.hasPrefix(".") }, ["backup-state.json"], "with only the failure noted here")
    }
    let mark = "A backup \(BackupContents.mark)."
    let mixed = try repo("mixed", ["README.md": mark, "curation.jsonl": "", "index.html": "<p>Hi</p>"]), mixedBefore = try state(mixed)
    let stop = backUpGraph("mixed", to: mixed)?.message ?? "nothing"
    check(stop.contains("other files: index.html."), "files added next to a graph's backup stop it, and only they are named: \(stop)")
    expectEqual(try state(mixed), mixedBefore, "so they stay")
    let old = ["README.md": mark, "graph/_index.json": "{}", "graph/shop.json": "{}", "manifest.json": "{}", ".graphify_labels.json": "{}", ".graphify_labels.json.sig": "", "cache/semantic/a.json": "{}", "AGENT_GUIDE.md": "", "PLAYBOOK.md": "", "playbook.json": "{}", "graph.html": "", "GRAPH_REPORT.md": "", "join_graph.py": "", "graphs.json": "{}", "folders.json": "{}", "curation.jsonl": ""]
    let oldRepo = try repo("old", old), edited = try repo("edited", ["README.md": "My notes", "curation.jsonl": "", "graphs.json": "{}"])
    let oldNotes = try repo("old-notes", old.merging(["graph/my-notes.md": "", "cache/photos/a.jpg": ""]) { $1 })
    check(backUpGraph("old", to: oldRepo) == nil, "a backup from before 0.12 is still one, with all it held")
    check(backUpGraph("old-notes", to: oldNotes)?.message.contains("other files: cache/photos/a.jpg, graph/my-notes.md.") == true, "but not what someone put in its folders")
    check(backUpGraph("edited", to: edited)?.message.contains("other files: README.md.") == true, "nor a README someone wrote over the backup's")
    let first = try repo("first"), second = try repo("second")
    check(backUpGraph("shared", to: first) == nil && backUpGraph("shared", to: second, note: "Another") == nil, "two graphs' repos can share a folder on this Mac too")
    expectEqual([try commits(first), try commits(second)], ["1", "1"], "without one's history going to the other")
    let again = try repo("again")
    check(backUpGraph("again", to: again) == nil, "a graph is backed up")
    let againFiles = try state(again).map { String($0.split(separator: " ").last ?? "") }
    try makeAgain(again)
    check(backUpGraph("again", to: again) == nil, "and again after its repo was deleted and made again")
    expectEqual(try state(again).map { String($0.split(separator: " ").last ?? "") }, againFiles, "with everything in it")
    let bundle = BackupBundle(graphID: "h", files: [:], items: [], projects: [], decisions: 0, untold: [])
    check(problem { try BackupRunner.run(bundle: bundle, graph: graph, identity: nil, message: "Back up", store: store.appendingPathComponent("elsewhere"), remote: elsewhere) }?.contains("can't be checked") == true, "nor does a graph go anywhere that can't be asked who sees it")
    let kb = try repo("kb")
    check(backUpGraph("kb", to: kb, look: answers(.onlyOwner)) == nil, "a private, empty repo takes a graph")
    let kbBefore = try state(kb)
    check(backUpGraph("kb", to: kb, note: "More", look: answers(.everyone))?.message.contains("public") == true, "one that has gone public gets nothing more, from the background job either")
    check(backUpGraph("kb", to: kb, note: "More", look: { _ in throw Offline() }) != nil, "nor does one GitHub says nothing about")
    expectEqual(try state(kb), kbBefore, "and nothing is pushed")
}
