import Foundation
import Security

// Uninstalling Graphitree. The plan is worked out first, so
// it's shown before anything happens and can be checked without uninstalling, and what's removed
// goes to the Trash, so it can be put back until the Trash is emptied. Graphitree's own lines come
// out of other tools' files, and a copy of each file as it was goes to the Trash with the rest.
// The projects' indexes are deleted, since codegraph can make them again from the code.
// Graphitree's folder stays: the Playbook and the decisions in it are the person's.
//
// The app runs it from Graphitree › Uninstall Graphitree…, and `graphitree uninstall` from a
// terminal when the app won't open.

/// What uninstalling Graphitree removes, and what it leaves.
struct UninstallPlan: Equatable, Sendable {
    /// Another tool's file that holds Graphitree's lines.
    struct Edit: Equatable, Sendable {
        let tool: String
        let file: String
        /// The MCP settings' format, or nil for an instructions file with one of Graphitree's blocks.
        let format: ChatApp.Format?
    }

    var appURL: URL
    var bundleIdentifier: String
    var edits: [Edit]
    /// `~/.local/bin/graphitree`, when it's the app's own link.
    var commandLinks: [String]
    /// Background jobs to stop. Their settings files are in `trash`.
    var jobLabels: [String]
    var keychainServices: [String]
    /// Graphitree's AI keys in the Keychain.
    var keyCount: Int
    /// Graphitree's own sign-in to Claude is in the Keychain (`ClaudeSignInStore`).
    var hasClaudeSignIn = false
    /// Preference domains emptied. Their files are in `trash`.
    var preferenceDomains: [String]
    /// Moved to the Trash. Only what exists, the app last.
    var trash: [URL]
    /// Copies Graphitree made of other tools' files before changing them. Moved to the Trash too.
    var backupCopies: [URL]
    /// The files those are copies of, because putting your own rules back makes one more.
    var changedFiles: [String] = []
    /// The projects and worktrees with an index, or a `codegraph.json` Graphitree wrote.
    var indexes: [URL] = []
    /// Graphitree's folders that keep notes or your own rules, which go back to where Claude Code has them.
    var notes: [URL] = []
    /// Graphitree's folders that are there, the open one first.
    var dataFolders: [URL]
    /// Repos the workflow is served to, whose links and notice stay.
    var servedRepos = 0
    /// An earlier version installed graphify, and it's still there. It stays, but the confirmation
    /// says so, with how to remove it.
    var keepsGraphify = false
    /// What to run in Terminal to remove graphify, when the uv that installed it is there.
    var graphifyRemoval: String?

    /// Everything Graphitree keeps in the Keychain: AI keys and its own sign-in to Claude.
    static let keychainServices = [AIKeychain.standard.service, ClaudeSignInStore.standard.keychain.service]
    /// The same keys the app saves under (`AppModel`, `AgentsView`).
    static let mappedRootsKey = "mappedRoots"
    /// Set by versions before 0.12 when they installed graphify.
    static let installedGraphifyKey = "installedGraphify"
    static let customAgentFilesKey = "customAgentFiles"

    /// The copies Graphitree left beside files it changed.
    static func copies(of files: [String]) -> [URL] {
        files.flatMap { file -> [URL] in
            let folder = (file as NSString).deletingLastPathComponent, start = (file as NSString).lastPathComponent + ".graphitree-backup-"
            return ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasPrefix(start) }.map { URL(fileURLWithPath: folder).appendingPathComponent($0) }
        }.sorted { $0.path < $1.path }
    }

    /// The plan for an app at `appURL`. `home` is the home folder, so the checks can use a made-up one.
    static func make(appURL: URL, bundleIdentifier: String, home: String, dataFolders: [URL], customFiles: [String], keyCount: Int, hasClaudeSignIn: Bool = false, installedGraphify: Bool = false) -> UninstallPlan {
        let manager = FileManager.default
        // Not `fileExists`, which follows links: a link into a deleted app still counts.
        func exists(_ path: String) -> Bool { (try? manager.attributesOfItem(atPath: path)) != nil }
        let library = URL(fileURLWithPath: home).appendingPathComponent("Library")

        // Every file Graphitree may have changed, to find its lines and the copies it left beside them.
        var files: [String] = []
        var edits: [Edit] = []
        let instructionFiles = AICatalog.codingTools.map { ($0.name, $0.instructionsFile(home: home)) }
            + customFiles.map(AgentSetup.customTarget).map { ($0.name, $0.file) }
        for (tool, file) in instructionFiles where !files.contains(file) {
            files.append(file)
            if let text = try? String(contentsOfFile: file, encoding: .utf8), AgentSetup.isConnected(text) || RulesBlock.isIn(text) {
                edits.append(Edit(tool: tool, file: file, format: nil))
            }
        }
        for app in AICatalog.chatApps {
            let file = app.configFile(home: home)
            files.append(file)
            if let data = manager.contents(atPath: file), AgentSetup.holdsOwnServer(data, format: app.format) {
                edits.append(Edit(tool: app.name, file: file, format: app.format))
            }
        }

        var links: [String] = []
        if let target = CommandLineTool.linkTarget(home: home), target.hasSuffix("/" + CommandLineTool.executableName) {
            links.append(CommandLineTool.linkPath(home: home))
        }

        var labels: [String] = []
        var trash: [URL] = []
        for label in [UpdateAgent.label] {
            let plist = library.appendingPathComponent("LaunchAgents/\(label).plist")
            if exists(plist.path) {
                labels.append(label)
                trash.append(plist)
            }
        }
        func preferences(_ domain: String) -> URL { library.appendingPathComponent("Preferences/\(domain).plist") }
        let domains = [bundleIdentifier]
        trash += domains.map(preferences)
        trash += [
            "Application Support/\(AppSupport.folderName)",
            "Caches/\(bundleIdentifier)",
            "HTTPStorages/\(bundleIdentifier)",
            "HTTPStorages/\(bundleIdentifier).binarycookies",
            "WebKit/\(bundleIdentifier)",
            "Saved Application State/\(bundleIdentifier).savedState",
        ].map { library.appendingPathComponent($0) }
        trash.append(URL(fileURLWithPath: UpdateAgent.logPath(home: home)))
        // "Open at login". Not stopped with launchctl like the update job: the job that started
        // this Graphitree would quit it mid-uninstall.
        trash.append(MenuBarAgent.plistURL(home: home))
        // The folder Graphitree shares with its widget, named after whichever team signed it.
        let groups = library.appendingPathComponent("Group Containers")
        for name in ((try? manager.contentsOfDirectory(atPath: groups.path)) ?? []).sorted() where name.hasSuffix(".\(bundleIdentifier)") {
            trash.append(groups.appendingPathComponent(name))
        }
        // The widget's own sandbox folder, which macOS makes the first time it draws.
        trash.append(library.appendingPathComponent("Containers/\(bundleIdentifier).Widget"))
        trash.append(appURL)
        trash = trash.filter { exists($0.path) }

        let folders = dataFolders.filter { exists($0.path) }
        let keepsGraphify = installedGraphify && exists(home + "/.local/bin/graphify")
        return UninstallPlan(
            appURL: appURL,
            bundleIdentifier: bundleIdentifier,
            edits: edits,
            commandLinks: links,
            jobLabels: labels,
            keychainServices: keychainServices,
            keyCount: keyCount,
            hasClaudeSignIn: hasClaudeSignIn,
            preferenceDomains: domains,
            trash: trash,
            backupCopies: copies(of: files),
            changedFiles: files,
            indexes: indexes(of: folders),
            notes: folders.filter { NotesPlaces.problem(in: $0) != nil || !NotesPlaces.load(from: $0).places.isEmpty || OwnRules.isToPutBack(data: $0, home: home) },
            dataFolders: folders,
            servedRepos: folders.reduce(0) { $0 + WorkflowServing.load(from: $1).repos.count },
            keepsGraphify: keepsGraphify,
            graphifyRemoval: keepsGraphify ? MoveWords.removing(uv: MoveWords.uvPath(home: home, isThere: exists), home: home)?.graphify : nil
        )
    }

    /// The folders beside Graphitree's that have something of Graphitree's in them, and the worktrees
    /// that do, wherever they are. A project is the folder Graphitree's is in, one inside that, or one
    /// inside that again. Which of them it was can have changed since, so each is looked in.
    private static func indexes(of dataFolders: [URL]) -> [URL] {
        func folders(in folder: URL) -> [URL] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
                .map { folder.appendingPathComponent($0, isDirectory: true) }
        }
        var seen = Set<String>()
        return dataFolders.flatMap { folder -> [URL] in
            let root = folder.deletingLastPathComponent()
            return ([root] + folders(in: root).flatMap { [$0] + folders(in: $0) }).flatMap { project in
                [project] + FolderMoves.worktreeLinks(of: project.path).linked.map { URL(fileURLWithPath: $0, isDirectory: true) }
            }
        }.filter { ProjectIndex.isIn($0) && seen.insert($0.resolvingSymlinksInPath().path).inserted }
    }

    /// Graphitree's folders: the open one, then those the app lists and those it was asked to map.
    static func dataFolders(opened: URL, home: String, mapped: [String]) -> [URL] {
        var seen = Set<String>()
        let listed = GraphCatalog.discover(under: URL(fileURLWithPath: home + "/Documents/GitHub", isDirectory: true)) + GraphCatalog.mapped(mapped, excluding: [])
        return ([opened] + listed.map(\.outDirectory)).filter { DataFolder.isThere($0) && seen.insert($0.standardizedFileURL.path).inserted }
    }

    /// The plan for this Mac, from Graphitree's saved settings. A downloaded copy opened where it
    /// was unzipped runs from a stand-in, so the copy removed is the one in the download folder.
    static func current(appURL: URL, bundleIdentifier: String = GraphLocator.graphitreeDefaults, settings: UserDefaults?) -> UninstallPlan {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let opened = DataFolder.opened(saved: { settings?.string(forKey: $0) }, home: home)
        let customFiles = (settings?.string(forKey: customAgentFilesKey) ?? "").split(separator: "\n").map(String.init)
        return make(
            appURL: Translocation.originalURL(of: appURL), bundleIdentifier: bundleIdentifier, home: home,
            dataFolders: dataFolders(opened: opened, home: home, mapped: settings?.stringArray(forKey: mappedRootsKey) ?? []),
            customFiles: customFiles, keyCount: Uninstaller.keyAccounts(services: [AIKeychain.standard.service]).count,
            hasClaudeSignIn: !Uninstaller.keyAccounts(services: [ClaudeSignInStore.standard.keychain.service]).isEmpty,
            installedGraphify: settings?.bool(forKey: installedGraphifyKey) ?? false
        )
    }

    /// What happens, one line each, for the confirmation.
    var summary: [String] {
        var lines: [String] = []
        if !jobLabels.isEmpty { lines.append("Stop the background job that runs backups") }
        if !commandLinks.isEmpty { lines.append("Remove the graphitree command from ~/.local/bin") }
        for edit in edits {
            lines.append("Take Graphitree's \(edit.format == nil ? "lines" : "MCP server") out of \(edit.tool) (\(AgentGuide.abbreviate(edit.file)))")
        }
        if keyCount > 0 {
            lines.append("Delete \(keyCount) AI key\(keyCount == 1 ? "" : "s") from the Keychain. Keys can't be put back from the Trash.")
        }
        if hasClaudeSignIn {
            lines.append("Delete Graphitree's own sign-in to Claude from the Keychain. Claude Code's sign-in stays.")
        }
        if !notes.isEmpty { lines.append("Put the notes and rules kept in Graphitree back with Claude Code") }
        if !indexes.isEmpty {
            lines.append("Delete the index in \(indexes.count) project\(indexes.count == 1 ? "" : "s and worktrees") (\(ProjectIndex.folderName)), and any codegraph.json Graphitree wrote there")
        }
        lines.append("Reset its Privacy & Security permissions")
        var trashLine = "Move the app, its copy of codegraph, its settings, caches and logs to the Trash"
        if !backupCopies.isEmpty {
            trashLine += ", with \(backupCopies.count) backup cop\(backupCopies.count == 1 ? "y" : "ies") it made of other tools' files"
        }
        lines.append(trashLine)
        return lines
    }

    /// What stays, for the confirmation.
    var kept: [String] {
        var lines: [String] = []
        func has(_ name: String, in folder: URL) -> Bool { WorkflowServing.exists(folder.appendingPathComponent(name).path) }
        let hasPlaybook = dataFolders.contains { has(PlaybookFile.jsonName, in: $0) }
        for folder in dataFolders {
            lines.append("Your \(has(PlaybookFile.jsonName, in: folder) ? "Playbook, " : "")folder labels and decisions, in \(AgentGuide.abbreviate(folder.path))")
            let old = folder.deletingLastPathComponent().appendingPathComponent(DataFolder.oldName)
            if folder.lastPathComponent != DataFolder.oldName, WorkflowServing.exists(old.path) { lines.append("The old folder, \(AgentGuide.abbreviate(old.path))") }
        }
        if keepsGraphify {
            lines.append("graphify, which an earlier Graphitree installed and this one doesn't use" + (graphifyRemoval.map { ". To remove it, run \($0) in Terminal." } ?? ""))
        }
        if hasPlaybook { lines.append("Playbook lines in your repos' AGENTS.md or CLAUDE.md, which are part of each repo") }
        if servedRepos > 0 {
            lines.append("The workflow's links and notice in the \(servedRepos) repo\(servedRepos == 1 ? "" : "s") it's served to. The notice names the graphitree command, which goes. To take them out first, use Stop Serving in Workflow › Repos.")
        }
        return lines
    }

    /// The whole plan as text, for the terminal.
    var text: String {
        (["Uninstalling Graphitree will:"] + summary.map { "  • " + $0 }
            + (kept.isEmpty ? [] : ["", "It keeps:"]) + kept.map { "  • " + $0 }
            + ["", Uninstaller.trashNote]).joined(separator: "\n")
    }
}

extension AgentSetup {
    /// Whether a chat app's MCP settings hold Graphitree's server, or one that removing it also takes out.
    static func holdsOwnServer(_ data: Data, format: ChatApp.Format) -> Bool {
        let key = format == .vscode ? "servers" : "mcpServers"
        guard let removed = try? mcpConfigRemovingServer(data, format: format),
              let before = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let after = try? JSONSerialization.jsonObject(with: removed) as? [String: Any] else { return false }
        return (before[key] as? [String: Any] ?? [:]).count != (after[key] as? [String: Any] ?? [:]).count
    }
}

/// A downloaded app that's opened before it's moved out of its download folder runs from a
/// read-only stand-in at a random path (App Translocation), which goes when the app quits.
enum Translocation {
    private typealias IsTranslocated = @convention(c) (CFURL, UnsafeMutablePointer<Bool>, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> DarwinBoolean
    private typealias OriginalPath = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?

    /// The person's own copy of the app or file at `url`, or `url` when it isn't a stand-in.
    /// Security exports these two functions without a header, so they're looked up by name
    /// (checked against a real stand-in on macOS 27.2).
    static func originalURL(of url: URL) -> URL {
        let anyImage = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT, which Swift doesn't import
        guard let isSymbol = dlsym(anyImage, "SecTranslocateIsTranslocatedURL"),
              let originalSymbol = dlsym(anyImage, "SecTranslocateCreateOriginalPathForURL") else { return url }
        var translocated = false
        guard unsafeBitCast(isSymbol, to: IsTranslocated.self)(url as CFURL, &translocated, nil).boolValue, translocated,
              let original = unsafeBitCast(originalSymbol, to: OriginalPath.self)(url as CFURL, nil)?.takeRetainedValue() else { return url }
        return original as URL
    }
}

/// Runs an uninstall plan.
enum Uninstaller {
    static let trashNote = "What goes to the Trash can be put back until you empty it. A copy of each changed file, as it was, goes there too."
    /// The folder in the Trash that holds the changed files as they were.
    static let copiesFolderName = "Files before uninstalling Graphitree"

    /// What the uninstall does to the Mac. The checks swap these out, so they run it without
    /// touching anything real.
    struct Effects {
        var trash: (URL) throws -> Void
        var run: (String, [String]) -> Void
        var deleteKeys: ([String]) -> Void
        var removeDefaults: (String) -> Void
        /// Waits for an index that's being written, and gives up after a while.
        var removeIndex: (URL) throws -> Void
        /// Returns what couldn't be put back.
        var putBackNotes: (URL) -> [String]

        static let live = Effects(
            trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
            run: { _ = try? ProcessRunner.run($0, $1, timeout: 20) },
            deleteKeys: { Uninstaller.deleteKeys(services: $0) },
            removeDefaults: { domain in
                UserDefaults.standard.removePersistentDomain(forName: domain)
                CFPreferencesAppSynchronize(domain as CFString)
            },
            removeIndex: { try ProjectIndex(folder: $0, program: .at(CodegraphSetup.programPath(support: AppSupport.root)), locks: AppSupport.locks).remove() },
            putBackNotes: { NotesMover.live($0).putBackEverything() }
        )
    }

    /// Runs the plan and returns what couldn't be done. Only after the person confirmed it.
    static func perform(_ plan: UninstallPlan, effects: Effects = .live) -> [String] {
        let manager = FileManager.default
        var problems: [String] = []
        let abbreviate = AgentGuide.abbreviate

        for label in plan.jobLabels {
            effects.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
        }
        for link in plan.commandLinks {
            do { try manager.removeItem(atPath: link) } catch { problems.append("Couldn't remove \(abbreviate(link)): \(error.localizedDescription)") }
        }

        // Before Graphitree's own folder goes, because that's where projects and notes are locked.
        for folder in plan.notes { problems += effects.putBackNotes(folder) }
        for folder in plan.indexes {
            do { try effects.removeIndex(folder) } catch { problems.append("Couldn't remove the index in \(abbreviate(folder.path)): \(error.localizedDescription)") }
        }

        // Each file is copied as it was into one folder, which goes to the Trash with the rest.
        var trash = plan.trash
        if !plan.edits.isEmpty {
            let copies = manager.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
                .appendingPathComponent(copiesFolderName, isDirectory: true)
            var edits = plan.edits
            do {
                try manager.createDirectory(at: copies, withIntermediateDirectories: true)
                trash.insert(copies, at: 0)
            } catch {
                problems.append("Couldn't make a folder for copies of the changed files, so none were changed: \(error.localizedDescription)")
                edits = []
            }
            for edit in edits {
                do {
                    let data = try Data(contentsOf: URL(fileURLWithPath: edit.file))
                    var name = "\(edit.tool) – \((edit.file as NSString).lastPathComponent)".replacingOccurrences(of: "/", with: "-")
                    while manager.fileExists(atPath: copies.appendingPathComponent(name).path) { name = "Another " + name }
                    try data.write(to: copies.appendingPathComponent(name))
                    if let format = edit.format {
                        try AgentSetup.write(AgentSetup.mcpConfigRemovingServer(data, format: format), to: edit.file)
                    } else {
                        let updated = RulesBlock.removing(from: AgentSetup.removing(from: try AgentSetup.text(at: edit.file) ?? ""))
                        // A file that held nothing but Graphitree's block goes; its copy is kept.
                        if updated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            try manager.removeItem(atPath: edit.file)
                        } else {
                            try AgentSetup.write(updated, to: edit.file)
                        }
                    }
                } catch {
                    problems.append("Couldn't take Graphitree's lines out of \(edit.tool) (\(abbreviate(edit.file))): \(error.localizedDescription)")
                }
            }
        }

        if plan.keyCount > 0 || plan.hasClaudeSignIn { effects.deleteKeys(plan.keychainServices) }
        for domain in plan.preferenceDomains { effects.removeDefaults(domain) }

        let copies = Set(plan.backupCopies + UninstallPlan.copies(of: plan.changedFiles)).sorted { $0.path < $1.path }
        for url in trash + copies.filter({ !trash.contains($0) }) {
            // The app goes last, below, so the rest is gone before it is.
            guard url != plan.appURL else { continue }
            do { try effects.trash(url) } catch { problems.append("Couldn't move \(abbreviate(url.path)) to the Trash: \(error.localizedDescription)") }
        }
        if trash.contains(plan.appURL) {
            do { try effects.trash(plan.appURL) } catch { problems.append("Couldn't move \(abbreviate(plan.appURL.path)) to the Trash: \(error.localizedDescription)") }
        }

        // Works with the app in the Trash, where macOS still knows its identifier. The command
        // line's own Documents access can't be reset this way: tccutil only takes registered
        // bundle identifiers, and the command has none (checked on macOS 27.2).
        effects.run("/usr/bin/tccutil", ["reset", "All", plan.bundleIdentifier])
        return problems
    }

    // MARK: - Keychain

    /// The accounts saved under each service, such as `anthropic.ANTHROPIC_API_KEY`.
    static func keyAccounts(services: [String]) -> [(service: String, account: String)] {
        services.flatMap { service -> [(service: String, account: String)] in
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitAll,
            ]
            var result: AnyObject?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let items = result as? [[String: Any]] else { return [] }
            return items.compactMap { ($0[kSecAttrAccount as String] as? String).map { (service, $0) } }
        }
    }

    /// One at a time, by account, since a delete by service alone may stop at the first match.
    static func deleteKeys(services: [String]) {
        for (service, account) in keyAccounts(services: services) {
            let match: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
            SecItemDelete(match as CFDictionary)
        }
    }
}
