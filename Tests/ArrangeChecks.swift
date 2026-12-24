import Foundation

// Checks for Arrange: the arrangement model, the exact graph split and git rules. Called from
// main.swift. What a backup holds is checked in BackupChecks.swift, with the same made-up graph.

func abTemp(_ name: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-\(name)-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@discardableResult
func abGit(_ arguments: [String], in folder: URL, environment: [String: String] = [:]) throws -> ProcessOutput {
    try ProcessRunner.run("/usr/bin/git", ["-c", "user.name=Checks", "-c", "user.email=checks@example.com", "-c", "commit.gpgsign=false"] + arguments, in: folder, environment: environment)
}

func abWrite(_ text: String, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
}

/// What Tidy Up must notice before it calls a repo or a worktree safe to remove.
private func tidyLossChecks(in folder: URL) throws {
    let repo = folder.appendingPathComponent("till"), remote = folder.appendingPathComponent("till.git")
    try abGit(["init", "-q", "--bare", "-b", "main", remote.path], in: folder)
    try abWrite(".env\n*.db\nnotes/\nnode_modules/\n.DS_Store\n", repo.appendingPathComponent(".gitignore"))
    try abGit(["init", "-q", "-b", "main"], in: repo)
    func commit(_ message: String, in place: URL) throws { try abGit(["commit", "-q", "--allow-empty", "-m", message], in: place) }
    try abGit(["add", "."], in: repo)
    try commit("first", in: repo)
    try abGit(["remote", "add", "origin", remote.path], in: repo)
    try abGit(["push", "-q", "origin", "main"], in: repo)
    try abWrite("made again", repo.appendingPathComponent("node_modules/a/index.js"))
    try abWrite("made again", repo.appendingPathComponent("packages/cart/node_modules/a/index.js"))
    try abWrite("finder", repo.appendingPathComponent(".DS_Store"))
    let made = "*.tsbuildinfo\nnext-env.d.ts\nxcuserdata/\n.svelte-kit/\n*.egg-info/\n*.pyc\nnpm-debug.log\n"
    try abWrite(made, repo.appendingPathComponent(".git/info/exclude"))
    for file in ["web/tsconfig.tsbuildinfo", "web/next-env.d.ts", "Till.xcodeproj/xcuserdata/me/state", ".svelte-kit/a.js", "till.egg-info/PKG-INFO", "till.pyc", "npm-debug.log"] { try abWrite("made again", repo.appendingPathComponent(file)) }
    expectEqual(RepoCheck.run(repo.path).losses, [], "installed packages and Finder's own files are no loss")
    // As codegraph makes it, and as a served repo's skills are linked.
    try abWrite("*", repo.appendingPathComponent(".graphitree/.gitignore"))
    try abWrite("index", repo.appendingPathComponent(".graphitree/codegraph.db"))
    try abWrite(made + ".claude/skills/tdd\n", repo.appendingPathComponent(".git/info/exclude"))
    try FileManager.default.createDirectory(at: repo.appendingPathComponent(".claude/skills"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: repo.appendingPathComponent(".claude/skills/tdd"), withDestinationURL: folder)
    expectEqual(RepoCheck.run(repo.path).losses, [], "nor are a project's index and a link to something kept elsewhere")

    try abGit(["checkout", "-q", "-b", "idea"], in: repo)
    try commit("idea", in: repo)
    try abGit(["checkout", "-q", "main"], in: repo)
    expectEqual(RepoCheck.run(repo.path).losses, ["1 commit not pushed"], "a commit on a branch that isn't checked out counts")
    try abGit(["push", "-q", "origin", "idea"], in: repo)
    expectEqual(RepoCheck.run(repo.path).losses, [], "until it's pushed")
    try abGit(["checkout", "-q", "--detach"], in: repo)
    try commit("tagged", in: repo)
    try abGit(["tag", "v1"], in: repo)
    try abGit(["checkout", "-q", "main"], in: repo)
    expectEqual(RepoCheck.run(repo.path).losses, ["1 commit only a tag holds, and the tag isn't pushed"], "so does one only a tag holds")
    try abGit(["push", "-q", "origin", "v1"], in: repo)
    expectEqual(RepoCheck.run(repo.path).losses, [], "until the tag is pushed")
    try abGit(["push", "-q", "origin", ":refs/tags/v1"], in: repo)
    try abGit(["tag", "-d", "v1"], in: repo)

    try abWrite("KEY=1", repo.appendingPathComponent(".env"))
    expectEqual(RepoCheck.run(repo.path).losses, ["1 file git ignores: .env"], "a file git ignores is named, because no remote has it")
    try abWrite("rows", repo.appendingPathComponent("data/shop ü.db"))
    try abWrite("mine", repo.appendingPathComponent("notes/plan.md"))
    try abWrite("rows", repo.appendingPathComponent("z.db"))
    expectEqual(RepoCheck.run(repo.path).losses, ["4 files git ignores: .env, data/shop ü.db, notes/ and 1 more"], "and several are counted")

    let tree = folder.appendingPathComponent("till-fix")
    try abGit(["worktree", "add", "-q", "-b", "fix", tree.path], in: repo)
    try commit("fix", in: tree)
    expectEqual(RepoCheck.run(tree.path, isWorktree: true).losses, [], "a worktree's branch keeps its commits when it goes")
    try abGit(["checkout", "-q", "--detach"], in: tree)
    try commit("on no branch", in: tree)
    expectEqual(RepoCheck.run(tree.path, isWorktree: true).losses, ["1 commit on no branch"], "but a commit on no branch goes with it")
    try abGit(["branch", "kept"], in: tree)
    expectEqual(RepoCheck.run(tree.path, isWorktree: true).losses, [], "until a branch has it")
    try abWrite("KEY=2", tree.appendingPathComponent(".env"))
    expectEqual(RepoCheck.run(tree.path, isWorktree: true).losses, ["1 file git ignores: .env"], "and so does a file git ignores")
    check(RepoCheck.run(repo.path).losses.contains("1 worktree that stops working without it"), "and the repo a worktree belongs to can't go before it")

    // A clean one, with one thing at a time.
    let shop = folder.appendingPathComponent("shop")
    func shopLosses() -> [String] { RepoCheck.run(shop.path).losses }
    try abGit(["clone", "-q", remote.path, shop.path], in: folder)
    expectEqual(shopLosses(), [], "a fresh clone has nothing to lose")
    try abGit(["update-index", "--skip-worktree", ".gitignore"], in: shop)
    expectEqual(shopLosses(), ["1 file git was told not to look at: .gitignore"], "a file hidden from git's own answer is named")
    try abGit(["update-index", "--no-skip-worktree", ".gitignore"], in: shop)
    try abGit(["update-index", "--assume-unchanged", ".gitignore"], in: shop)
    expectEqual(shopLosses().count, 1, "however it was hidden")
    try abGit(["update-index", "--no-assume-unchanged", ".gitignore"], in: shop)

    let parts = folder.appendingPathComponent("parts.git"), inner = shop.appendingPathComponent("vendor/parts")
    try abGit(["clone", "-q", "--bare", remote.path, parts.path], in: folder)
    try abGit(["-c", "protocol.file.allow=always", "submodule", "--quiet", "add", parts.path, "vendor/parts"], in: shop)
    try commit("parts", in: shop)
    try abGit(["push", "-q", "origin", "main"], in: shop)
    expectEqual(shopLosses(), [], "nor has one with a submodule")
    try commit("in parts", in: inner)
    try abGit(["add", "."], in: shop)
    try commit("newer parts", in: shop)
    try abGit(["push", "-q", "origin", "main"], in: shop)
    expectEqual(shopLosses(), ["in vendor/parts: 1 commit not pushed"], "until something in the submodule is only here")
    try abGit(["push", "-q", "origin", "HEAD:main"], in: inner)
    expectEqual(shopLosses(), [], "and pushed from there")

    try abGit(["push", "-q", "origin", "main:short"], in: shop)
    try abGit(["checkout", "-q", "-b", "short"], in: shop)
    try commit("short", in: shop)
    try abGit(["push", "-q", "origin", "short"], in: shop)
    expectEqual(shopLosses(), [], "a pushed branch is safe")
    try abGit(["update-ref", "-d", "refs/heads/short"], in: remote)
    expectEqual(shopLosses(), ["1 commit not pushed"], "until it's deleted there, whatever the last fetch says")
    try abGit(["checkout", "-q", "main"], in: shop)
    try abGit(["branch", "-q", "-D", "short"], in: shop)

    let other = folder.appendingPathComponent("other")
    try abGit(["clone", "-q", remote.path, other.path], in: folder)
    try commit("newer", in: other)
    try abGit(["push", "-q", "origin", "main"], in: other)
    let refsBefore = try abGit(["for-each-ref"], in: shop).output
    expectEqual(shopLosses(), [], "commits added there since the last fetch change nothing")
    try abGit(["checkout", "-q", "-b", "feature"], in: shop)
    try commit("feature", in: shop)
    expectEqual(shopLosses(), ["1 commit not pushed"], "a branch that's only here counts")
    try abGit(["pull", "-q", "--no-rebase", "--no-edit", shop.path, "feature"], in: other)
    try abGit(["push", "-q", "origin", "main"], in: other)
    expectEqual(shopLosses(), [], "until it's merged there, before that's fetched here")
    try abGit(["checkout", "-q", "main"], in: shop)
    try abGit(["branch", "-q", "-D", "feature"], in: shop)
    expectEqual(try abGit(["for-each-ref"], in: shop).output, refsBefore, "and asking moves nothing in the repo")
    let teammate = folder.appendingPathComponent("teammate")
    try abGit(["clone", "-q", remote.path, teammate.path], in: folder)
    try commit("mine", in: shop)
    try abGit(["push", "-q", "--force", "origin", "main"], in: shop)
    expectEqual(shopLosses(), [], "a pushed commit is safe")
    try abGit(["push", "-q", "--force", "origin", "main"], in: teammate)
    expectEqual(shopLosses(), ["1 commit not pushed"], "until someone's force-push takes it out, though the remote still stores it")
    try abGit(["reset", "-q", "--hard", "HEAD~1"], in: shop)
    try FileManager.default.moveItem(at: remote, to: folder.appendingPathComponent("first.git"))
    try abGit(["init", "-q", "--bare", "-b", "main", remote.path], in: folder)
    let fresh = folder.appendingPathComponent("fresh")
    try abGit(["clone", "-q", remote.path, fresh.path], in: folder)
    try abGit(["checkout", "-q", "-B", "main"], in: fresh)
    try commit("another start", in: fresh)
    try abGit(["push", "-q", "origin", "main"], in: fresh)
    check(shopLosses().first?.hasSuffix("commits not pushed") == true, "but a remote made again with another history has none of this one: \(shopLosses())")
    try FileManager.default.removeItem(at: remote)
    try FileManager.default.moveItem(at: folder.appendingPathComponent("first.git"), to: remote)
    try FileManager.default.moveItem(at: remote, to: folder.appendingPathComponent("gone.git"))
    expectEqual(shopLosses(), ["its remote doesn't answer, so what's there can't be told"], "and a repo whose remote is gone may be the only copy")
    try FileManager.default.moveItem(at: folder.appendingPathComponent("gone.git"), to: remote)
    let broken = folder.appendingPathComponent("broken")
    try abWrite("gitdir: /nowhere", broken.appendingPathComponent(".git"))
    for isWorktree in [true, false] { check(!RepoCheck.run(broken.path, isWorktree: isWorktree).canDelete, "a folder git can't read is never offered") }
    let bareNew = folder.appendingPathComponent("new")
    try abGit(["init", "-q", "-b", "main", bareNew.path], in: folder)
    try abGit(["remote", "add", "origin", remote.path], in: bareNew)
    expectEqual(RepoCheck.run(bareNew.path).losses, [], "a repo with nothing in it has nothing to lose")
}

/// A small graph of two projects, with links between them and a library.
let abGraphJSON = #"{"nodes":[{"id":"a1","label":"A one","source_file":"personal/a/one.ts"}],"links":[]}"#

private func abFixtureLabels() -> [FolderLabel] {
    [
        FolderLabel(path: "personal", purpose: .personal, holdsProjects: true),
        FolderLabel(path: "work", purpose: .work, holdsProjects: true),
        FolderLabel(path: "demo-app", purpose: .reference, isIncluded: false),
        FolderLabel(path: "playbook", purpose: .notes, name: "Playbook"),
    ]
}

private func abFixtureProjects() -> [ArrangeProject] {
    [
        ArrangeProject(path: "personal/a", nodes: 30, remote: "git@github-personal:home-me/a.git", hasOwnCommits: true, isRepo: true),
        ArrangeProject(path: "personal/b", nodes: 20, remote: "https://github.com/home-me/b.git", hasOwnCommits: true, isRepo: true),
        ArrangeProject(path: "personal/b-fix", nodes: 0, remote: "https://github.com/home-me/b.git", hasOwnCommits: true, worktreeOf: "personal/b", isRepo: true),
        ArrangeProject(path: "work/x", nodes: 40, remote: "git@github-work:some-org/x.git", hasOwnCommits: true, isRepo: true),
        ArrangeProject(path: "demo-app", nodes: 10, remote: "https://github.com/acme/demo-app.git", hasOwnCommits: false, isRepo: true),
        ArrangeProject(path: "playbook", nodes: 5),
    ]
}

func arrangeChecks() throws {
    // MARK: The person's labels

    let oldFile = #"{"version":1,"folders":[{"path":"personal","purpose":"personal","holdsProjects":true,"isIncluded":true,"name":"","note":""}]}"#
    let oldMap = try JSONDecoder().decode(FolderMap.self, from: Data(oldFile.utf8))
    check(oldMap.kinds.isSame(as: FolderPurpose.defaults), "a file from before the label list gets the default labels")
    expectEqual(oldMap.folders.first?.purpose.title, "Personal", "an old label reads as its default")
    let plainData = try JSONEncoder().encode(oldMap)
    check(!String(decoding: plainData, as: UTF8.self).contains("labelKinds"), "default labels aren't written to folders.json")

    var mine = FolderPurpose.personal
    mine.title = "Mine"
    mine.colorSlot = 2
    let side = FolderPurpose(id: "label-side", title: "Side bets", symbol: "flask", colorSlot: 0)
    let edited = FolderMap(
        folders: [FolderLabel(path: "personal", purpose: .personal), FolderLabel(path: "bets", purpose: side)],
        kinds: FolderPurpose.defaults.map { $0.id == "personal" ? mine : $0 } + [side]
    )
    let reread = try JSONDecoder().decode(FolderMap.self, from: try JSONEncoder().encode(edited))
    expectEqual(reread.folders.first?.purpose.title, "Mine", "a renamed default is what its folders show")
    expectEqual(reread.label("bets")?.purpose.symbol, "flask", "a label of the person's own keeps its icon")
    check(reread.kinds.isSame(as: edited.kinds), "the list survives being saved and read")
    check(reread.folders.first?.purpose == .personal, "a renamed label is still the same label")

    var labelled = Arrangement(map: edited, graphs: nil)
    let unedited = labelled
    labelled.setKinds(labelled.kinds.filter { $0.id != side.id })
    expectEqual(labelled.labels.first { $0.path == "bets" }?.purpose.id, "other", "removing a label moves its folders to Other")
    check(labelled != unedited, "editing the list counts as a change to save")
    var renamed = unedited
    renamed.setKinds(unedited.kinds.map { var kind = $0; if kind.id == side.id { kind.title = "Bets" }; return kind })
    check(renamed != unedited, "renaming a label counts as a change to save")
    expectEqual(renamed.labels.first { $0.path == "bets" }?.purpose.title, "Bets", "a renamed label renames its folders' label")
    var withoutOther = unedited
    withoutOther.setKinds([side])
    check(withoutOther.kinds.contains { $0.id == "other" }, "Other is always kept")

    // MARK: Tidy Up's advice

    check(RepoCheck(hasRemote: true, isRemoteThere: true).canDelete, "a repo with everything pushed can go")
    check(!RepoCheck(uncommitted: 2, hasRemote: true, isRemoteThere: true).canDelete, "uncommitted changes keep a repo")
    check(!RepoCheck(unpushed: 1, hasRemote: true, isRemoteThere: true).canDelete, "unpushed commits keep a repo")
    check(!RepoCheck().canDelete, "a repo with no remote is the only copy, so it stays")
    check(RepoCheck(unpushed: 3, isWorktree: true).canDelete, "a worktree's commits live in its main repo, so it can go")
    check(!RepoCheck(uncommitted: 1, isWorktree: true).canDelete, "a worktree with uncommitted work stays")
    expectEqual(TidyAdvice.repoName(fromRemote: "git@github-personal:me/weather-widget.git"), "weather-widget", "a repo's name comes from its remote")
    let older = Date(timeIntervalSince1970: 1_700_000_000)
    let main = CloneFacts(path: "personal/weather-widget", check: RepoCheck(hasRemote: true, lastCommit: older), remoteName: "weather-widget", isInGraph: true)
    let fix = CloneFacts(path: "personal/weather-widget-widget-fix", check: RepoCheck(hasRemote: true, lastCommit: older.addingTimeInterval(86_400), isWorktree: true), remoteName: "weather-widget", isInGraph: false)
    let kept = TidyAdvice.keeper(of: [fix, main])
    expectEqual(kept?.path, main.path, "the main checkout is kept over a newer worktree")
    check(kept?.reasons.contains("the main checkout") == true, "the reasons say why it's the one")
    let copyA = CloneFacts(path: "personal/app", check: RepoCheck(hasRemote: true, lastCommit: older), remoteName: "app", isInGraph: true)
    let copyB = CloneFacts(path: "personal/app-old", check: RepoCheck(hasRemote: true, lastCommit: older.addingTimeInterval(60)), remoteName: "app", isInGraph: true)
    expectEqual(TidyAdvice.keeper(of: [copyB, copyA])?.path, "personal/app", "between two checkouts, the one named like the repo is kept")

    let tidyFolder = abTemp("tidy")
    try abWrite("same", tidyFolder.appendingPathComponent("a.md"))
    try abWrite("same", tidyFolder.appendingPathComponent("docs/a.md"))
    try abWrite("newer", tidyFolder.appendingPathComponent("b.md"))
    try abWrite("older", tidyFolder.appendingPathComponent("docs/b.md"))
    try FileManager.default.setAttributes([.modificationDate: older], ofItemAtPath: tidyFolder.appendingPathComponent("docs/b.md").path)
    expectEqual(TidyAdvice.compare(loose: tidyFolder.appendingPathComponent("a.md").path, copy: tidyFolder.appendingPathComponent("docs/a.md").path), .identical, "a byte-for-byte copy is identical")
    expectEqual(TidyAdvice.compare(loose: tidyFolder.appendingPathComponent("b.md").path, copy: tidyFolder.appendingPathComponent("docs/b.md").path), .differs(looseIsNewer: true), "a changed copy says which is newer")

    let lonely = tidyFolder.appendingPathComponent("lonely")
    try abWrite("one", lonely.appendingPathComponent("file.txt"))
    try abGit(["init", "-q", "-b", "main"], in: lonely)
    try abGit(["add", "."], in: lonely)
    try abGit(["commit", "-q", "-m", "first"], in: lonely)
    check(RepoCheck.run(lonely.path).losses.contains("no remote: this is the only copy"), "git: a repo without a remote is the only copy")
    let tidyRemote = tidyFolder.appendingPathComponent("remote.git")
    try abGit(["init", "-q", "--bare", tidyRemote.path], in: tidyFolder)
    try abGit(["remote", "add", "origin", tidyRemote.path], in: lonely)
    try abGit(["push", "-q", "origin", "main"], in: lonely)
    check(RepoCheck.run(lonely.path).canDelete, "git: once everything is pushed, it can go")
    try abWrite("two", lonely.appendingPathComponent("file.txt"))
    expectEqual(RepoCheck.run(lonely.path).uncommitted, 1, "git: a changed file counts as uncommitted")
    try abGit(["commit", "-q", "-am", "second"], in: lonely)
    expectEqual(RepoCheck.run(lonely.path).unpushed, 1, "git: a commit not pushed counts")
    try tidyLossChecks(in: tidyFolder)
    try? FileManager.default.removeItem(at: tidyFolder)

    // MARK: Arrangement defaults and changes

    var arrangement = Arrangement(labels: abFixtureLabels(), projects: abFixtureProjects())
    expectEqual(arrangement.graphs.count, 1, "without graphs.json there's one graph")
    expectEqual(arrangement.graphs.first?.name, GraphPlans.defaultName, "the one graph is Machine-wide")
    expectEqual(arrangement.placement(of: "personal/a"), .area("personal"), "a project starts in its main folder's area")
    expectEqual(arrangement.placement(of: "personal/b-fix"), .leftOut(reason: "Worktree"), "a worktree starts left out")
    expectEqual(arrangement.placement(of: "demo-app"), .leftOut(reason: "Reference"), "a left-out label leaves its folder out")
    expectEqual(Set(arrangement.areas.map(\.id)), ["personal", "work", "playbook"], "areas come from included labels with projects")
    check(arrangement.placement.isEmpty, "defaults save nothing")
    expectEqual(arrangement.leftOutChanges.add, [LeftOut.whole("demo-app")], "a left-out folder is on the list, and a worktree needn't be")

    let leftOutByHand = Arrangement(map: FolderMap(folders: abFixtureLabels()), graphs: nil, projects: abFixtureProjects(), leftOut: LeftOut(lines: [LeftOut.whole("work/x"), .init(project: "work/y", pattern: "/dist/")]))
    check(leftOutByHand.placement(of: "work/x").isLeftOut, "a project that's on the list shows as left out")
    check(!leftOutByHand.placement(of: "work/y").isLeftOut, "and one with a folder on the list doesn't")

    let before = arrangement
    check(arrangement.put(["personal/a"], in: .leftOut) == nil, "a project can be left out")
    expectEqual(arrangement.placement["personal/a"], .leftOut(reason: "Left out", from: "personal"), "leaving one out saves a placement, with where it was")
    check(arrangement.leftOutChanges.add.contains(LeftOut.whole("personal/a")), "a project left out goes on the list")
    check(arrangement.changes(from: before).contains("a: Personal → Left out"), "the change is listed")
    check(arrangement.put(["personal/a"], in: .area("personal")) == nil && arrangement.placement["personal/a"] == nil, "putting it back where its label puts it saves nothing")
    check(arrangement.leftOutChanges.remove.contains(LeftOut.whole("personal/a")), "putting it back takes it off")

    check(arrangement.put(["demo-app"], in: .area("personal")) == nil, "a left-out main folder can be brought into an area")
    check(arrangement.labels.first { $0.path == "demo-app" }?.isIncluded == true, "bringing it in switches its label on")
    expectEqual(arrangement.placement(of: "demo-app"), .area("personal"), "and it sits where it was dropped")
    expectEqual(arrangement.projectAreas["demo-app"], FolderArea(name: "Personal", purpose: .personal), "the map puts it in that area")

    var grouped = Arrangement(labels: abFixtureLabels() + [FolderLabel(path: "archive", purpose: .archive, holdsProjects: true, isIncluded: false)], projects: abFixtureProjects() + [ArrangeProject(path: "archive/old")])
    check(grouped.put(["archive/old"], in: .area("personal")) != nil, "a project inside a left-out group can't come back on its own")

    let notesID = arrangement.addArea(purpose: .notes, name: "Writing")
    check(arrangement.area(notesID)?.isMade == true, "an area can be made")
    arrangement.renameArea(notesID, to: "Docs")
    expectEqual(arrangement.area(notesID)?.name, "Docs", "a made area can be renamed")
    arrangement.renameArea("work", to: "Job")
    expectEqual(arrangement.labels.first { $0.path == "work" }?.name, "Job", "renaming a label's area renames the label")
    arrangement.setPurpose(.client, ofArea: "work")
    check(arrangement.labels.first { $0.path == "work" }?.purpose == .client && arrangement.area("work") != nil, "changing an area's purpose changes its label and keeps the area")
    arrangement.removeArea(notesID)
    check(arrangement.area(notesID) == nil, "an empty made area can be removed")

    // Saving and loading.
    let map = arrangement.folderMap
    let mapData = try JSONEncoder().encode(map)
    let decoded = try JSONDecoder().decode(FolderMap.self, from: mapData)
    expectEqual(decoded, map, "folders.json keeps placements and made areas")
    let places: [String: Placement] = ["a/area": .area("work"), "a/out": .leftOut(reason: "Left out", from: "area-1"), "a/nobody": .leftOut(reason: "Reference")]
    expectEqual(try JSONDecoder().decode([String: Placement].self, from: JSONEncoder().encode(places)), places, "and where a project that's left out was")
    expectEqual(try JSONDecoder().decode([String: Placement].self, from: Data(#"{"a":"work","b":"left-out:Left out"}"#.utf8)), ["a": .area("work"), "b": .leftOut(reason: "Left out")], "what 0.11 saved is read")
    let olderMap = try JSONDecoder().decode(FolderMap.self, from: Data(#"{"version":1,"folders":[{"path":"work","purpose":"work","name":"","note":"","holdsProjects":true,"isIncluded":true}]}"#.utf8))
    check(olderMap.placement.isEmpty && olderMap.arrangedAreas.isEmpty && olderMap.folders.count == 1, "an older folders.json still loads")
    let plainText = String(decoding: try JSONEncoder().encode(FolderMap(folders: abFixtureLabels())), as: UTF8.self)
    check(!plainText.contains("placement") && !plainText.contains("arrangedAreas"), "labels alone are saved as before")
    let planFolder = abTemp("plans")
    try GraphPlans.save(arrangement.graphs, to: planFolder)
    expectEqual(GraphPlans.load(from: planFolder), arrangement.graphs, "graphs.json round-trips")
    try? FileManager.default.removeItem(at: planFolder)

    // One graph, separate graphs, and back.
    var splitting = Arrangement(labels: abFixtureLabels(), projects: abFixtureProjects())
    splitting.split()
    expectEqual(splitting.graphs.count, 3, "separate graphs give each area its own")
    expectEqual(splitting.graphs.filter(\.isHome).count, 1, "exactly one graph is home")
    check(!splitting.graphs.contains { $0.name == GraphPlans.defaultName }, "Machine-wide is only a name while there's one graph")
    splitting.merge()
    expectEqual(splitting.graphs.count, 1, "one graph again")
    expectEqual(splitting.graphs.first?.name, GraphPlans.defaultName, "and it's Machine-wide again")
    var dropping = Arrangement(labels: abFixtureLabels(), projects: abFixtureProjects())
    dropping.put(["work/x"], in: .newGraph)
    expectEqual(dropping.graphs.count, 2, "dropping a project on New graph makes a graph")
    expectEqual(dropping.graph(ofProject: "work/x")?.name, "Work", "the new graph is named after the project's purpose")

    // Split by account.
    var byAccount = Arrangement(labels: abFixtureLabels(), projects: abFixtureProjects())
    let made = byAccount.splitByAccount(byAccount.graphs[0].id) { $0.hasPrefix("personal/") ? "home-me" : "work-me" }
    expectEqual(made.count, 1, "one new graph for the second account")
    expectEqual(byAccount.graphs.count, 2, "two graphs after splitting by account")
    let workGraph = byAccount.graph(ofProject: "work/x")
    check(workGraph != nil && workGraph?.id != byAccount.graph(ofProject: "personal/a")?.id, "each account's projects sit in their own graph")
    expectEqual(workGraph?.backup.login, "work-me", "the new graph backs up to its account")
    check(byAccount.graph(ofProject: "playbook")?.id == workGraph?.id, "a whole area of one account moves as one")

    // MARK: Git rules

    let home = abTemp("home")
    try abWrite("""
    [user]
    \tname = Work Me
    \temail = work@example.com
    [includeIf "gitdir:~/code/personal/"]
    \tpath = ~/.gitconfig-home
    [includeIf "onbranch:main"]
    \tpath = ~/.gitconfig-branch
    """, home.appendingPathComponent(".gitconfig"))
    try abWrite("[user]\n\tname = Home Me\n\temail = home@example.com\n", home.appendingPathComponent(".gitconfig-home"))
    let rules = GitRules.read(home: home.path, environment: ["HOME": home.path, "XDG_CONFIG_HOME": home.appendingPathComponent(".config").path, "GIT_CONFIG_NOSYSTEM": "1"])
    expectEqual(rules.global, GitIdentity(name: "Work Me", email: "work@example.com"), "the global identity is read")
    expectEqual(rules.rules.map(\.folder), [home.path + "/code/personal/"], "includeIf gitdir rules are read, others skipped")
    expectEqual(rules.rules.first?.identity, GitIdentity(name: "Home Me", email: "home@example.com"), "a rule's identity comes from its included file")
    expectEqual(rules.identity(for: home.path + "/code/personal/app")?.email, "home@example.com", "a path under a rule gets its identity")
    expectEqual(rules.identity(for: home.path + "/code/work/app")?.email, "work@example.com", "any other path gets the global identity")
    expectEqual(GitRules.folder(fromKey: "includeif.gitdir/i:~/A/**.path", home: "/h"), "/h/A/", "gitdir/i and a trailing ** are understood")
    try? FileManager.default.removeItem(at: home)

    expectEqual(GitAccounts.owner(ofRemote: "git@github-personal:MarcusLai07/lumen.git"), "MarcusLai07", "the owner is read through an SSH alias")
    expectEqual(GitAccounts.owner(ofRemote: "https://github.com/Acme-Works/stock-room.git"), "Acme-Works", "the owner is read from HTTPS")
    expectEqual(GitAccounts.owner(ofRemote: "ssh://git@github.com/a/b.git"), "a", "the owner is read from an ssh:// URL")
    let fakeRules = GitRules(global: GitIdentity(name: "Work Me", email: "work@example.com"), rules: [GitRule(folder: "/r/personal/", configFile: "/h/.gitconfig-home", identity: GitIdentity(name: "Home Me", email: "home@example.com"))])
    let remotes = ["/r/personal/a": "git@github-personal:home-me/a.git", "/r/personal/b": "https://github.com/home-me/b.git", "/r/work/x": "git@github-work:some-org/x.git", "/r/work/y": "https://github.com/work-me/y.git"]
    let guessed = GitAccounts.guess(rules: fakeRules, logins: ["work-me", "home-me"], remotesByPath: remotes, confirmed: [:])
    expectEqual(guessed, ["/r/personal/": "home-me", "": "work-me"], "each rule's login is guessed from the remotes it owns")
    expectEqual(GitAccounts.guess(rules: fakeRules, logins: ["work-me", "home-me"], remotesByPath: remotes, confirmed: ["": "home-me"])[""], "home-me", "a confirmed login wins over the guess")
    let accounts = GitAccounts(rules: fakeRules, logins: ["work-me", "home-me"], loginByFolder: guessed)
    expectEqual(accounts.identity(forLogin: "home-me")?.email, "home@example.com", "a backup to the personal login signs as the personal identity")
    expectEqual(accounts.identity(forLogin: "work-me")?.email, "work@example.com", "a backup to the other login signs with the global identity")
    expectEqual(accounts.login(for: "/r/personal/a"), "home-me", "a path's login follows its rule")
}
