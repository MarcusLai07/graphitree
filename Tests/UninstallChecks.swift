import Foundation

// Checks for uninstalling: the plan, and the uninstall itself run against a made-up home folder,
// with the Trash, launchctl, tccutil, the Keychain and defaults swapped out. Nothing here touches
// the real Mac. Called from main.swift.

func uninstallChecks() throws {
    let manager = FileManager.default
    let home = manager.temporaryDirectory.appendingPathComponent("graphitree-uninstall-\(UUID().uuidString)")
    let fakeTrash = manager.temporaryDirectory.appendingPathComponent("graphitree-trash-\(UUID().uuidString)")
    defer {
        try? manager.removeItem(at: home)
        try? manager.removeItem(at: fakeTrash)
    }
    try manager.createDirectory(at: fakeTrash, withIntermediateDirectories: true)

    @discardableResult
    func write(_ relative: String, _ text: String) throws -> String {
        let url = home.appendingPathComponent(relative)
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    func exists(_ path: String) -> Bool { (try? manager.attributesOfItem(atPath: path)) != nil }
    func servers(_ path: String, _ key: String) -> [String] {
        let object = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))) as? [String: Any]
        return ((object?[key] as? [String: Any]) ?? [:]).keys.sorted()
    }

    // Other tools' files, with and without Graphitree's lines.
    let block = AgentSetup.block(guidePath: "/g/graphify-out/AGENT_GUIDE.md", root: "/g")
    let claudeText = "# Mine\nKeep this.\n\n" + block + "\n\n<!-- graphitree:rules:start -->\nRules\n<!-- graphitree:rules:end -->\n"
    let claude = try write(".claude/CLAUDE.md", claudeText)
    let codexText = "# Codex\nNothing of Graphitree's.\n"
    let codex = try write(".codex/AGENTS.md", codexText)
    let gemini = try write(".gemini/GEMINI.md", block + "\n")
    // Only the owner's rules, without the pointer.
    let rules = "<!-- graphitree:rules:start -->\n## How I work\n<!-- graphitree:rules:end -->"
    let copilot = try write(".copilot/copilot-instructions.md", "# Copilot\n\n" + rules + "\n")
    let custom = try write("work/notes/AGENTS.md", "Top\n\n\(AgentSetup.startMarker)\nGraphitree's pointer\n\(AgentSetup.endMarker)\n")
    let cursor = try write(".cursor/mcp.json", #"{"mcpServers":{"graphitree":{"command":"/Applications/Graphitree.app/Contents/MacOS/graphitree-cli","args":["mcp"]},"other":{"command":"x"}}}"#)
    let devin = try write(".config/devin/mcp_config.json", #"{"mcpServers":{"graphitree":{"command":"/Applications/Graphitree.app/Contents/MacOS/graphitree-cli","args":["mcp"]}}}"#)
    let windsurf = try write(".codeium/windsurf/mcp_config.json", #"{"mcpServers":{"graphitree":{"command":"/Applications/Graphitree.app/Contents/MacOS/graphitree-cli","args":["mcp"]}}}"#)
    let desktopText = #"{"mcpServers":{}}"#
    let desktop = try write("Library/Application Support/Claude/claude_desktop_config.json", desktopText)
    let vscode = try write("Library/Application Support/Code/User/mcp.json", #"{"servers":{"graphitree":{"type":"stdio","command":"c","args":[]}}}"#)
    try write(".claude/CLAUDE.md.graphitree-backup-2026-11-15", "old")
    try write(".claude/CLAUDE.md.graphitree-backup-2026-11-11", "older")
    let notABackup = try write(".claude/CLAUDE.md.keep", "someone else's")

    // The command, the background job, settings and data.
    let bin = home.appendingPathComponent(".local/bin")
    try manager.createDirectory(at: bin, withIntermediateDirectories: true)
    let link = bin.appendingPathComponent("graphitree").path
    try manager.createSymbolicLink(atPath: link, withDestinationPath: "/Applications/Graphitree.app/Contents/MacOS/graphitree-cli")
    let graphify = try write(".local/bin/graphify", "#!/bin/sh\n")
    let job = try write("Library/LaunchAgents/\(UpdateAgent.label).plist", "<plist/>")
    let loginJob = try write("Library/LaunchAgents/\(MenuBarAgent.label).plist", "<plist/>")
    let widgetFolder = (try write("Library/Group Containers/ABCDE12345.com.marcuslai.Graphitree/widget-feed.json", "{}") as NSString).deletingLastPathComponent
    let otherGroup = (try write("Library/Group Containers/ABCDE12345.com.marcuslai.ClaudeUsage/usage-history.jsonl", "") as NSString).deletingLastPathComponent
    let widgetContainer = (try write("Library/Containers/com.marcuslai.Graphitree.Widget/.com.apple.containermanagerd.metadata.plist", "") as NSString)
        .deletingLastPathComponent
    let log = try write("Library/Logs/Graphitree-update.log", "ran")
    let prefs = try write("Library/Preferences/com.marcuslai.Graphitree.plist", "settings")
    try write("Library/Application Support/Graphitree/Chats/chat.json", "{}")
    try write("Library/Caches/com.marcuslai.Graphitree/cache", "x")
    // Where Sparkle keeps update downloads and its installer, inside the app's caches.
    let sparkleCache = try write("Library/Caches/com.marcuslai.Graphitree/org.sparkle-project.Sparkle/Installation/update.dmg", "x")
    try write("Applications/Graphitree.app/Contents/Info.plist", "app")
    let app = home.appendingPathComponent("Applications/Graphitree.app")
    let support = home.appendingPathComponent("Library/Application Support/Graphitree")
    let caches = home.appendingPathComponent("Library/Caches/com.marcuslai.Graphitree")
    let codegraph = try write("Library/Application Support/Graphitree/codegraph/\(CodegraphSetup.version)/bin/codegraph", "#!/bin/sh\n")

    // Graphitree's folder, the old one beside it, and one for other projects.
    let projects = home.appendingPathComponent("Documents/GitHub")
    let dataFolder = try DataFolder.create(in: projects)
    try write("Documents/GitHub/graphitree-data/playbook.json", "{}")
    let oldFolder = (try write("Documents/GitHub/graphify-out/playbook.json", "{}") as NSString).deletingLastPathComponent
    let elsewhere = try DataFolder.create(in: home.appendingPathComponent("Clients"))

    // Projects with an index, with and without a codegraph.json Graphitree wrote.
    func git(_ repo: URL, _ arguments: String...) throws {
        let result = try ProcessRunner.run("/usr/bin/git", ["-C", repo.path, "-c", "user.name=Made Up", "-c", "user.email=made@up.example"] + arguments, timeout: 30)
        guard result.status == 0 else { throw PlaybookError(message: result.errors) }
    }
    func index(_ folder: String) throws -> URL {
        try write(folder + "/.graphitree/codegraph.db", "an index")
        try write(folder + "/src/till.ts", "export const till = 1\n")
        return home.appendingPathComponent(folder)
    }
    let ourSettings = "{\"_graphitree\":\"\(ProjectIndex.author)\",\"exclude\":[\"gen/\"]}"
    let shop = try index("Documents/GitHub/work/shop")
    try git(shop, "init", "-q")
    try git(shop, "add", "src")
    try git(shop, "commit", "-q", "-m", "Start")
    let fix = home.appendingPathComponent("trees/shop-fix")
    try git(shop, "worktree", "add", "-q", "-b", "fix", fix.path)
    _ = try index("trees/shop-fix")
    // Among the projects, so it's found as a folder there and as a worktree of the shop.
    let next = projects.appendingPathComponent("work/shop-next")
    try git(shop, "worktree", "add", "-q", "-b", "next", next.path)
    _ = try index("Documents/GitHub/work/shop-next")
    for folder in ["Documents/GitHub/work/shop", "trees/shop-fix"] { try write(folder + "/codegraph.json", ourSettings) }
    let exclude = home.appendingPathComponent("Documents/GitHub/work/shop/.git/info/exclude").path
    try "*.log\n\n# codegraph's settings, written by Graphitree, so they stay out of git\n/codegraph.json\n".write(toFile: exclude, atomically: true, encoding: .utf8)
    let leftOut = try index("Documents/GitHub/work/old-till")
    try LeftOut(lines: [LeftOut.Line(project: "work/old-till", pattern: "")]).save(to: dataFolder)
    let ownSettings = #"{"exclude":["fixtures/"]}"#
    let kiln = try index("Documents/GitHub/personal/kiln")
    let kilnSettings = try write("Documents/GitHub/personal/kiln/codegraph.json", ownSettings)
    let client = try index("Clients/booking")
    // A folder that was mapped as one repo, and one whose index was deleted by hand.
    let clients = try index("Clients")
    let settingsOnly = home.appendingPathComponent("Clients/rota")
    try write("Clients/rota/codegraph.json", ourSettings)
    try write("Clients/rota/src/till.ts", "export const till = 1\n")
    // A project that's a link to a folder somewhere else.
    let stock = try index("other-disk/stock")
    try manager.createSymbolicLink(at: projects.appendingPathComponent("work/stock"), withDestinationURL: stock)
    // The whole folder was one project before its folders were.
    let personal = try index("Documents/GitHub/personal")
    let unread = (try write("Documents/GitHub/personal/notes/a.txt", "no index") as NSString).deletingLastPathComponent

    func planned(customFiles: [String] = [], keyCount: Int = 0, installedGraphify: Bool = false) -> UninstallPlan {
        .make(appURL: app, bundleIdentifier: "com.marcuslai.Graphitree", home: home.path, dataFolders: [dataFolder, elsewhere], customFiles: customFiles, keyCount: keyCount, installedGraphify: installedGraphify)
    }
    let plan = planned(customFiles: [custom])
    let real = { (url: URL) in url.resolvingSymlinksInPath().path }
    expectEqual(Set(plan.indexes.map(real)), Set([shop, fix, leftOut, kiln, client, personal, stock, next, clients, settingsOnly].map(real)), "uninstalling removes each project's index, worktrees', left-out projects', linked ones' and other folders' included")
    expectEqual(plan.indexes.count, 10, "each of them once")
    check(!plan.indexes.contains { $0.path == unread }, "a project without one isn't listed")
    check(plan.summary.contains("Delete the index in 10 projects and worktrees (.graphitree), and any codegraph.json Graphitree wrote there"), "and the list says so")
    check(plan.summary.contains("Move the app, its copy of codegraph, its settings, caches and logs to the Trash, with 2 backup copies it made of other tools' files"), "uninstalling removes Graphitree's copy of codegraph")
    expectEqual(plan.edits.map(\.file), [claude, gemini, copilot, custom, cursor, devin, windsurf, vscode], "uninstalling takes Graphitree's lines out of each file that has them, and no other")
    expectEqual(plan.edits.map(\.tool), ["Claude Code", "Gemini CLI", "GitHub Copilot CLI", "notes/AGENTS.md", "Cursor", "Devin Desktop", "Windsurf", "VS Code (Copilot Chat)"], "each change names its tool, a retired app included")
    expectEqual(plan.commandLinks, [link], "the graphitree link is removed even when the app it points into is gone")
    expectEqual(plan.jobLabels, [UpdateAgent.label], "the background job is stopped")
    expectEqual(plan.preferenceDomains, ["com.marcuslai.Graphitree"], "only Graphitree's settings are emptied")
    let trashed = Set(plan.trash.map(\.path))
    check([job, log, prefs, support.path, caches.path, app.path].allSatisfy(trashed.contains), "the app, its job, log, settings, support folder and caches go to the Trash")
    check(trashed.contains(loginJob), "the open-at-login job goes to the Trash")
    check(trashed.contains(widgetFolder), "the folder shared with the widget goes, whichever team signed it")
    check(!trashed.contains(otherGroup), "another app's group folder stays")
    check(trashed.contains(widgetContainer), "the widget's sandbox folder goes too")
    expectEqual(plan.trash.last, app, "the app goes last")
    check(trashed.isDisjoint(with: [dataFolder.path, elsewhere.path, oldFolder, graphify]), "Graphitree's folders, the old one and graphify stay")
    expectEqual(plan.backupCopies.map(\.lastPathComponent), ["CLAUDE.md.graphitree-backup-2026-11-11", "CLAUDE.md.graphitree-backup-2026-11-15"], "the copies Graphitree left beside a file go too, and nothing else there")
    check(!plan.summary.contains { $0.contains("Keychain") }, "with no keys, the Keychain isn't mentioned")
    check(plan.summary.contains("Take Graphitree's MCP server out of Cursor (\(cursor))"), "an MCP change says so")
    check(plan.summary.last?.hasSuffix("with 2 backup copies it made of other tools' files") == true, "the backup copies are counted")
    expectEqual(plan.kept.first, "Your Playbook, folder labels and decisions, in \(dataFolder.path)", "and keeps your Playbook and decisions")
    expectEqual(Array(plan.kept.dropFirst().prefix(2)), ["The old folder, \(oldFolder)", "Your folder labels and decisions, in \(elsewhere.path)"], "the old folder beside it too, and the ones in other places")
    check(!plan.kept.contains { $0.contains("graphify,") }, "graphify isn't mentioned unless Graphitree installed it")
    check(!plan.kept.contains { $0.contains("served to") }, "with no served repos, the workflow isn't mentioned")
    var servedBook = WorkflowServing.Book()
    servedBook.repos["/made/up/personal/kiln"] = WorkflowServing.Repo(servedAt: Date(timeIntervalSince1970: 1_800_000_000), links: [".agents/skills/write-spec"])
    try WorkflowServing.save(servedBook, to: dataFolder)
    let withServed = planned(customFiles: [custom])
    check(withServed.kept.last?.hasPrefix("The workflow's links and notice in the 1 repo it's served to.") == true, "served repos keep their links and notice, and the list says how to take them out")
    try FileManager.default.removeItem(at: dataFolder.appendingPathComponent(WorkflowServing.recordName))
    expectEqual(Translocation.originalURL(of: app), app, "an app opened where it is, not from a downloaded stand-in, is its own copy")
    let withGraphify = planned(installedGraphify: true)
    check(withGraphify.kept.contains { $0.hasPrefix("graphify, which an earlier Graphitree installed and this one doesn't use") }, "graphify that Graphitree installed stays, and is listed")
    let uv = try write(".local/bin/uv", "#!/bin/sh\n")
    check(planned(installedGraphify: true).kept.contains("graphify, which an earlier Graphitree installed and this one doesn't use. To remove it, run ~/.local/bin/uv tool uninstall graphifyy in Terminal."), "with how to remove it, when uv is there to do it")
    try manager.removeItem(atPath: graphify)
    check(planned(installedGraphify: true).kept == plan.kept, "but not once it's gone")
    try write(".local/bin/graphify", "#!/bin/sh\n")
    try manager.removeItem(atPath: uv)
    var kept = NotesPlaces()
    kept.places["shop"] = .init(project: "work/shop")
    try kept.save(to: dataFolder)
    let withNotes = planned()
    expectEqual(withNotes.notes, [dataFolder], "notes kept in Graphitree are part of it")
    check(withNotes.summary.contains("Put the notes and rules kept in Graphitree back with Claude Code"), "and the list says they go back")
    check(plan.notes.isEmpty && !plan.summary.contains { $0.contains("back with Claude") }, "but not where none are")
    try manager.removeItem(at: NotesPlaces.folder(in: dataFolder))
    // Your own rules, moved there with no notes beside them.
    let me = OwnRules.url(dataFolder)
    try write("Documents/GitHub/graphitree-data/rules/me.md", "Mine.\n")
    check(planned().notes.isEmpty, "rules that Claude's file doesn't point to stay where they are")
    try write(".claude/CLAUDE.md", OwnRules.pointer(to: dataFolder) + "\n\n" + claudeText)
    expectEqual(planned().notes, [dataFolder], "rules kept in Graphitree are part of it too")
    let mover = NotesMover(data: dataFolder, root: projects.path, home: home.path, copies: home.appendingPathComponent("copies"), locks: home.appendingPathComponent("locks"),
                           trash: { try manager.removeItem(at: $0) }, now: { .now })
    expectEqual(mover.putBackEverything(), [], "putting everything back")
    check(read(claude)?.hasPrefix("Mine.\n") == true && !exists(me.path), "puts your rules back before Graphitree's lines come out")
    try write(".claude/CLAUDE.md", claudeText)
    try manager.removeItem(at: home.appendingPathComponent(".claude/CLAUDE.md.graphitree-backup-" + ISO8601DateFormatter.string(from: .now, timeZone: .current, formatOptions: [.withFullDate])))
    check(!manager.fileExists(atPath: OwnRules.folder(dataFolder).path), "uninstall: and leaves no empty folder of rules")
    try? manager.removeItem(at: NotesPlaces.folder(in: dataFolder))
    let withKeys = planned(keyCount: 2)
    check(withKeys.summary.contains("Delete 2 AI keys from the Keychain. Keys can't be put back from the Trash."), "keys are counted and said to be gone for good")

    // The uninstall itself.
    var ran: [[String]] = [], putBack: [String] = []
    var deletedKeyServices: [String] = []
    var emptied: [String] = []
    var trashOrder: [String] = []
    let effects = Uninstaller.Effects(
        trash: { url in
            try manager.moveItem(at: url, to: fakeTrash.appendingPathComponent(url.lastPathComponent))
            trashOrder.append(url.lastPathComponent)
        },
        run: { ran.append([$0] + $1) },
        deleteKeys: { deletedKeyServices += $0 },
        removeDefaults: { emptied.append($0) },
        removeIndex: { try ProjectIndex(folder: $0, program: .at(codegraph), locks: support.appendingPathComponent("Locks")).remove(wait: 1) },
        putBackNotes: { folder in
            // Graphitree's own folder has the locks and gets the copies, so it can't have gone yet.
            check(exists(support.path), "notes are put back while Graphitree's own folder is there")
            putBack.append(folder.path)
            return ["The notes of shop couldn't be put back."]
        }
    )
    let problems = Uninstaller.perform(plan, effects: effects)
    expectEqual(problems, [], "the uninstall has no problems")
    expectEqual(putBack, [], "with no notes kept here, none are put back")
    expectEqual(read(claude), "# Mine\nKeep this.\n", "Claude Code's file loses both of Graphitree's blocks")
    expectEqual(read(copilot), "# Copilot\n", "and a tool with only the owner's rules loses those")
    check(read(claude)?.contains("Keep this.") == true, "and keeps the person's own lines")
    check(!exists(gemini), "a file that held only Graphitree's block is removed")
    check(read(custom).map { !$0.contains("graphitree:knowledge-base") && $0.hasPrefix("Top") } == true, "an added file loses Graphitree's block")
    expectEqual(read(codex), codexText, "a file without Graphitree's lines is left alone")
    expectEqual(servers(cursor, "mcpServers"), ["other"], "Cursor keeps its other server")
    expectEqual(servers(devin, "mcpServers"), [], "Devin Desktop's Graphitree server goes")
    expectEqual(servers(windsurf, "mcpServers"), [], "Windsurf's Graphitree server goes, though the app was retired")
    expectEqual(servers(vscode, "servers"), [], "VS Code's format is handled")
    expectEqual(read(desktop), desktopText, "settings without Graphitree's server aren't rewritten")
    check(!exists(link) && exists(graphify), "the graphitree link goes and graphify stays")
    check(![job, log, prefs, support.path, caches.path, app.path].contains(where: exists), "everything in the plan left its place")
    check(!exists(sparkleCache), "Sparkle's update downloads go with the caches")
    check(exists(dataFolder.path) && exists(elsewhere.path) && exists(oldFolder) && exists(notABackup), "Graphitree's folders and unrelated files stay")
    check(!exists(codegraph), "Graphitree's copy of codegraph goes")
    check(![shop, fix, leftOut, kiln, client, personal, stock, next, clients, settingsOnly].contains { exists($0.path + "/.graphitree") }, "each index is gone")
    check([shop, fix, leftOut, kiln, client, personal, stock, next, clients, settingsOnly].allSatisfy { exists($0.path + "/src/till.ts") }, "and the code beside it isn't touched")
    check(![shop, fix, settingsOnly].contains { exists($0.path + "/codegraph.json") }, "a codegraph.json Graphitree wrote goes too")
    expectEqual(read(kilnSettings), ownSettings, "a repo's own stays")
    expectEqual(read(exclude), "*.log\n", "and so does what else git was told to ignore")
    let copies = fakeTrash.appendingPathComponent(Uninstaller.copiesFolderName)
    let copyNames = ((try? manager.contentsOfDirectory(atPath: copies.path)) ?? []).sorted()
    expectEqual(copyNames.count, 8, "a copy of each changed file goes to the Trash")
    expectEqual(read(copies.appendingPathComponent("Claude Code – CLAUDE.md").path), claudeText, "the copy is the file as it was")
    check(copyNames.contains("notes-AGENTS.md – AGENTS.md"), "a tool name with a slash still makes a file name")
    expectEqual(trashOrder.first, Uninstaller.copiesFolderName, "the copies go to the Trash first")
    expectEqual(trashOrder.last, "Graphitree.app", "the app goes to the Trash last")
    check(ran.contains(["/bin/launchctl", "bootout", "gui/\(getuid())/\(UpdateAgent.label)"]), "the background job is booted out")
    check(!ran.contains { $0.contains { $0.hasSuffix(MenuBarAgent.label) } }, "the login job isn't booted out, which would quit the Graphitree it started mid-uninstall")
    check(!exists(loginJob) && !exists(widgetFolder) && exists(otherGroup), "the login job and the widget's folder left their places, and another app's folder stayed")
    expectEqual(ran.filter { $0.first == "/usr/bin/tccutil" }, [["/usr/bin/tccutil", "reset", "All", "com.marcuslai.Graphitree"]], "the app's permissions are reset")
    expectEqual(deletedKeyServices, [], "no keys, no Keychain change")
    expectEqual(emptied, ["com.marcuslai.Graphitree"], "Graphitree's settings are emptied")

    // Notes, with everything else gone already but Graphitree's own folder.
    var onlyNotes = plan
    (onlyNotes.notes, onlyNotes.edits, onlyNotes.indexes, onlyNotes.trash, onlyNotes.backupCopies, onlyNotes.commandLinks) = ([dataFolder], [], [], [support], [], [])
    try manager.createDirectory(at: support, withIntermediateDirectories: true)
    try? manager.removeItem(at: fakeTrash.appendingPathComponent(support.lastPathComponent))
    expectEqual(Uninstaller.perform(onlyNotes, effects: effects), ["The notes of shop couldn't be put back."], "what can't be put back is said")
    expectEqual(putBack, [dataFolder.path], "each of Graphitree's folders with notes is asked")

    // Putting your own rules back changes Claude's file, so there's a copy more than when it was planned.
    do {
        let move = try MadeUpMove(), made = move.made, folder = made.home + "/.claude"
        try made.write("Mine.\n", to: URL(fileURLWithPath: folder + "/CLAUDE.md"))
        try move.mover.moveOwnRules()
        func copies() throws -> [String] { try manager.contentsOfDirectory(atPath: folder).filter { $0.contains(".graphitree-backup-") } }
        for copy in try copies() { try manager.removeItem(atPath: folder + "/" + copy) }
        let late = UninstallPlan.make(appURL: made.base.appendingPathComponent("Graphitree.app"), bundleIdentifier: "com.marcuslai.Graphitree", home: made.home, dataFolders: [made.data], customFiles: [], keyCount: 0)
        check(late.backupCopies.isEmpty && late.notes == [made.data], "rules moved earlier have no copy beside them when it's planned")
        expectEqual(Uninstaller.perform(late, effects: .init(trash: { try manager.removeItem(at: $0) }, run: { _, _ in }, deleteKeys: { _ in }, removeDefaults: { _ in }, removeIndex: { _ in }, putBackNotes: { _ in move.mover.putBackEverything() })), [], "and putting them back has no problems")
        check(made.text(URL(fileURLWithPath: folder + "/CLAUDE.md"))?.contains("Mine.") == true, "they're in Claude's file again")
        expectEqual(try copies(), [], "and the copy made then goes too")
    }

    // A Mac with nothing of Graphitree's, and someone else's `graphitree` file.
    let bare = manager.temporaryDirectory.appendingPathComponent("graphitree-bare-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: bare) }
    try manager.createDirectory(at: bare.appendingPathComponent(".local/bin"), withIntermediateDirectories: true)
    try "#!/bin/sh\n".write(to: bare.appendingPathComponent(".local/bin/graphitree"), atomically: true, encoding: .utf8)
    try manager.createDirectory(at: bare.appendingPathComponent(".cursor"), withIntermediateDirectories: true)
    try #"{"theme":"dark"}"#.write(to: bare.appendingPathComponent(".cursor/mcp.json"), atomically: true, encoding: .utf8)
    let empty = UninstallPlan.make(appURL: bare.appendingPathComponent("Graphitree.app"), bundleIdentifier: "com.marcuslai.Graphitree", home: bare.path, dataFolders: [bare.appendingPathComponent("graphitree-data")], customFiles: [], keyCount: 0)
    check(empty.indexes.isEmpty && empty.edits.isEmpty && empty.commandLinks.isEmpty && empty.jobLabels.isEmpty && empty.trash.isEmpty && empty.backupCopies.isEmpty, "a Mac with nothing of Graphitree's has nothing to remove, and someone else's graphitree file stays")
    expectEqual(empty.kept, [], "with nothing to keep, nothing is listed as kept")
    check(!empty.text.contains("It keeps"), "nor is the heading for it")

    // Every folder of Graphitree's there is: the open one first, then those it finds and those it was told about.
    let found = UninstallPlan.dataFolders(opened: dataFolder, home: home.path, mapped: [home.appendingPathComponent("Clients").path, home.appendingPathComponent("gone").path])
    expectEqual(found.map(\.path), [dataFolder.path, elsewhere.path], "the open folder and the mapped ones are looked in, each once")

    // An index that's being written when the uninstall gets to it.
    let busy = bare.appendingPathComponent("Code/shop")
    try manager.createDirectory(at: busy.appendingPathComponent(".graphitree"), withIntermediateDirectories: true)
    var withBusy = empty
    withBusy.indexes = [busy]
    let locked = Uninstaller.Effects(trash: { _ in }, run: { _, _ in }, deleteKeys: { _ in }, removeDefaults: { _ in }, removeIndex: { _ in throw PlaybookError(message: "shop is being indexed.") }, putBackNotes: { _ in [] })
    expectEqual(Uninstaller.perform(withBusy, effects: locked), ["Couldn't remove the index in \(busy.path): shop is being indexed."], "an index that can't be removed is named")

    // Graphitree's own sign-in to Claude, without any AI keys.
    var signedIn = empty
    signedIn.hasClaudeSignIn = true
    check(signedIn.summary.contains("Delete Graphitree's own sign-in to Claude from the Keychain. Claude Code's sign-in stays."),
          "its own sign-in to Claude is listed, and Claude Code's is said to stay")
    check(UninstallPlan.keychainServices.contains(ClaudeSignInStore.standard.keychain.service), "the sign-in's Keychain service is one uninstalling empties")
    check(!UninstallPlan.keychainServices.contains(ClaudeCodeSignIn.service), "Claude Code's own Keychain item never is")
    var signInDeletes: [String] = []
    let signInEffects = Uninstaller.Effects(trash: { _ in }, run: { _, _ in }, deleteKeys: { signInDeletes += $0 }, removeDefaults: { _ in }, removeIndex: { _ in }, putBackNotes: { _ in [] })
    _ = Uninstaller.perform(signedIn, effects: signInEffects)
    check(signInDeletes.contains(ClaudeSignInStore.standard.keychain.service), "with only the sign-in, the Keychain is still emptied of it")
}
