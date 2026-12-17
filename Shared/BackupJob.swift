import Foundation

// Backups that run on their own, and adding a backup's decisions back. Graphitree and its command
// line share all of it: the background job runs `graphitree backup --scheduled` while Graphitree is
// closed, and the app runs the same while it's open.

// MARK: - When a backup is due

enum BackupSchedule {
    /// "When decisions change" waits at least this long between backups.
    static let rebuildGap: TimeInterval = 3600
    /// A failed backup waits this long before trying again on its own.
    static let retryGap: TimeInterval = 3600
    /// "Daily" runs once the last backup is older than this. The background job looks every four hours.
    static let dailyGap: TimeInterval = 20 * 3600

    /// Whether a backup should run on its own now. A backup never runs on its own until the person
    /// has pressed Back Up Now once for where it goes now, so the first push, and any new repo, is
    /// always theirs. `changed` says whether a decision has changed since the last one. It's only
    /// asked when the rest fits, because telling takes a look at every folder.
    static func isDue(_ plan: BackupPlan, record: BackupStore.Record?, changed: () -> Bool, now: Date = .now) -> Bool {
        guard plan.destination != .none, plan.when != .manual, let record, let lastSuccess = record.lastSuccess else { return false }
        guard record.target == (BackupStore.remote(for: plan) ?? "this Mac") else { return false }
        if record.lastError != nil, let attempt = record.lastAttempt, now.timeIntervalSince(attempt) < retryGap { return false }
        let sinceSuccess = now.timeIntervalSince(lastSuccess)
        switch plan.when {
        case .manual:
            return false
        case .rebuild:
            return sinceSuccess >= rebuildGap && changed()
        case .daily:
            return sinceSuccess >= dailyGap
        }
    }

    /// Why a backup isn't running on its own, for the setup card. Nil when it will.
    static func waitingReason(_ plan: BackupPlan, record: BackupStore.Record?) -> String? {
        guard plan.destination != .none, plan.when != .manual else { return nil }
        guard record?.lastSuccess != nil else { return "Runs on its own once you've backed it up yourself." }
        guard record?.target == (BackupStore.remote(for: plan) ?? "this Mac") else { return "Where it goes changed, so back it up yourself once before it runs on its own." }
        return nil
    }
}

/// Keeps the app's look every ten minutes cheap. Telling whether a decision changed takes a look at
/// every folder, so a graph where nothing had isn't looked at again until a file is saved.
struct QuietBackups {
    private var seen: [String: Date] = [:]

    /// When a decision was last saved. The same content saved again counts too.
    static func lastSaved(in folder: URL) -> Date {
        BackupContents.fileNames.compactMap { (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent($0).path))?[.modificationDate] as? Date }.max() ?? .distantPast
    }

    /// The graphs that may be due.
    func worthALook(_ plans: [GraphPlan], records: [String: BackupStore.Record], lastSaved: Date, now: Date = .now) -> [GraphPlan] {
        plans.filter { plan in BackupSchedule.isDue(plan.backup, record: records[plan.id], changed: { seen[plan.id] != lastSaved }, now: now) }
    }

    mutating func foundNothing(in plans: [GraphPlan], lastSaved: Date) {
        for plan in plans { seen[plan.id] = lastSaved }
    }
}

/// The folders with backups that run on their own, so the background job knows where to look.
enum ScheduledBackups {
    static func url(in folder: URL = BackupStore.folder) -> URL { folder.appendingPathComponent("scheduled.json") }

    static func load(in folder: URL = BackupStore.folder) -> [String] {
        guard let data = try? Data(contentsOf: url(in: folder)) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    /// After a move, the folder is listed where it is now.
    static func rename(_ old: URL, to new: URL, in folder: URL = BackupStore.folder) {
        let paths = load(in: folder), from = old.standardizedFileURL.path
        guard paths.contains(from) else { return }
        save(Set(paths.filter { $0 != from } + [new.standardizedFileURL.path]), in: folder)
    }

    private static func save(_ paths: Set<String>, in folder: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try? encoder.encode(paths.sorted()).write(to: url(in: folder), options: .atomic)
    }

    /// Lists or unlists one folder, going by whether any of its graphs back up on their own.
    /// Returns whether any folder is listed afterwards.
    @discardableResult
    static func update(outDirectory: URL, plans: [GraphPlan], in folder: URL = BackupStore.folder) -> Bool {
        let path = outDirectory.standardizedFileURL.path
        var paths = load(in: folder)
        let wanted = plans.contains { $0.backup.destination != .none && $0.backup.when != .manual }
        if wanted, !paths.contains(path) { paths.append(path) }
        if !wanted { paths.removeAll { $0 == path } }
        if paths != load(in: folder) { save(Set(paths), in: folder) }
        return !paths.isEmpty
    }
}

// MARK: - Running backups without the app

enum BackupJob {
    /// Graphitree saves which login goes with each git rule under this key.
    static let confirmedLoginsKey = "gitRuleLogins"

    static func confirmedLogins(_ defaults: UserDefaults? = GraphLocator.graphitreeSettings) -> [String: String] {
        defaults?.dictionary(forKey: confirmedLoginsKey) as? [String: String] ?? [:]
    }

    /// Nodes per project, counted from graph.json.
    static func nodeCounts(_ graph: [String: Any], labels: [FolderLabel]) -> [String: Int] {
        let groups = Set(labels.filter(\.holdsProjects).map(\.path))
        var sizes: [String: Int] = [:]
        for node in graph["nodes"] as? [[String: Any]] ?? [] {
            guard let file = node["source_file"] as? String, !file.isEmpty else { continue }
            sizes[SourcePath.project(of: file, groups: groups), default: 0] += 1
        }
        return sizes
    }

    /// The arrangement as saved, with the projects on disk now. Reads no index, so it works while
    /// Graphitree is closed. `graph` is only there for the graphs that are still cut from
    /// graph.json, which count nodes.
    static func arrangement(outDirectory: URL, graph: [String: Any]?, scan givenScan: FolderScanResult? = nil, nodes givenNodes: [String: Int]? = nil) -> Arrangement {
        let source = GraphSource(outDirectory: outDirectory)
        var scan = givenScan ?? FolderScan.scan(root: source.rootPath)
        // What Graphitree and graphify made isn't a project. graphify read it as one, so its graphs have it.
        if graph == nil { scan.folders.removeAll { DataFolder.isOwnName($0.path) || [MemoryCopy.graphFolder, PlaybookFile.graphFolder].contains($0.path) } }
        let map = FolderFile.load(from: outDirectory)
        let labels = FolderScan.labels(saved: map, scan: scan)
        let nodes = givenNodes ?? graph.map { nodeCounts($0, labels: labels) } ?? [:]
        let projects = ArrangeProjects.list(root: source.rootPath, scan: scan, labels: labels, nodes: nodes)
        let graphs = GraphPlans.load(from: outDirectory).map { GraphPlans.following(labels, $0) }
        return Arrangement(map: map ?? FolderMap(folders: labels), labels: labels, graphs: graphs, projects: projects, leftOut: (try? LeftOut.now(for: source)) ?? LeftOut(lines: []))
    }

    /// The owner's git rules and gh logins, with each rule's login: confirmed ones, else a guess
    /// from the remotes of repos under it.
    static func accounts(for arrangement: Arrangement, root: String, confirmed: [String: String]) -> GitAccounts {
        var remotes: [String: String] = [:]
        for project in arrangement.projects {
            if let remote = project.remote { remotes[(root as NSString).appendingPathComponent(project.path)] = remote }
        }
        let rules = GitRules.read()
        let logins = PlaybookBackup.accounts()
        return GitAccounts(rules: rules, logins: logins, loginByFolder: GitAccounts.guess(rules: rules, logins: logins, remotesByPath: remotes, confirmed: confirmed))
    }

    /// Who a graph's backup is signed as: the git rule its login goes with, else the global identity.
    static func identity(for graph: GraphPlan, accounts: GitAccounts) -> GitIdentity? {
        graph.backup.login.flatMap(accounts.identity(forLogin:)) ?? accounts.rules.global
    }

    struct Options {
        /// One graph, by name, slug or id. Nil for every graph that backs up.
        var only: String?
        /// Only backups whose schedule says they're due.
        var ifDue = false
        /// Say what would be saved, and write nothing.
        var dryRun = false
        var ranFrom = "command line"
    }

    struct Line: Equatable {
        let graph: String
        let message: String
        var failed = false
    }

    /// Whether a graph's decisions changed since its last backup. A record from before 0.12 doesn't
    /// say what that held, so what's there now is taken as known. Otherwise every graph would be
    /// backed up at the first look.
    private static func haveChanged(_ mark: String, since record: BackupStore.Record, for graphID: String, store: URL, dryRun: Bool) -> Bool {
        guard let before = record.decisions else {
            var record = record
            record.decisions = mark
            if !dryRun { BackupStore.save(record, for: graphID, in: store) }
            return false
        }
        return before != mark
    }

    /// Backs up one folder's graphs. Throws only when nothing could start; each graph's own failure
    /// is a line in the result.
    static func run(outDirectory named: URL, options: Options, store: URL = BackupStore.folder, now: Date = .now, confirmed: [String: String], log: (String) -> Void = { _ in }) throws -> [Line] {
        let outDirectory = DataFolder.named(named.path) ?? named
        guard let saved = GraphPlans.load(from: outDirectory) else {
            if options.ifDue { return [] }
            throw PlaybookError(message: "No backups are set up for \(AgentGuide.abbreviate(outDirectory.path)). Set them up in Graphitree: Folders › Back Up.")
        }
        var plans = saved.filter { $0.backup.destination != .none }
        if let only = options.only {
            let wanted = only.lowercased()
            plans = saved.filter { $0.name.lowercased() == wanted || $0.slug == wanted || $0.id == only }
            guard let plan = plans.first else {
                throw PlaybookError(message: "There's no graph called \(only). Graphs here: \(saved.map(\.name).joined(separator: ", ")).")
            }
            guard plan.backup.destination != .none else { throw PlaybookError(message: "\(plan.name) is set to Don't Back Up.") }
        }
        guard !plans.isEmpty || options.ifDue else { throw PlaybookError(message: "None of this graph's backups are switched on.") }
        guard DataFolder.isOne(outDirectory) else {
            // Decisions change form in the move, and what's left out isn't in this folder at all.
            return plans.filter { !options.ifDue || $0.backup.when != .manual }.map { Line(graph: $0.name, message: "Skipped. \(BackupContents.notMoved(outDirectory)) Move them in Graphitree, and backups go on from there.") }
        }

        lazy var arrangement = arrangement(outDirectory: outDirectory, graph: nil)
        if options.ifDue {
            let records = BackupStore.records(in: store)
            plans = plans.filter { plan in
                BackupSchedule.isDue(plan.backup, record: records[plan.id], changed: {
                    // One that can't be built is due, so that what's wrong is said.
                    guard let record = records[plan.id], let bundle = try? BackupContents.build(graphID: plan.id, arrangement: arrangement, outDirectory: outDirectory) else { return true }
                    return haveChanged(bundle.fingerprint, since: record, for: plan.id, store: store, dryRun: options.dryRun)
                }, now: now)
            }
            guard !plans.isEmpty else { return [] }
        }

        let root = GraphSource(outDirectory: outDirectory).rootPath
        // A backup that stays on this Mac has no account, so gh isn't asked for any.
        let usesAccounts = plans.contains { $0.backup.destination == .github || $0.backup.login != nil }
        let accounts = usesAccounts ? accounts(for: arrangement, root: root, confirmed: confirmed) : GitAccounts(rules: GitRules.read(), logins: [], loginByFolder: [:])
        var lines: [Line] = []
        for plan in plans {
            guard let current = arrangement.graphs.first(where: { $0.id == plan.id }) else {
                lines.append(Line(graph: plan.name, message: "Skipped. None of its projects are in \(AgentGuide.abbreviate(root)) now."))
                continue
            }
            log("\(current.name): gathering files")
            let bundle: BackupBundle
            do {
                bundle = try BackupContents.build(graphID: current.id, arrangement: arrangement, outDirectory: outDirectory)
            } catch {
                if !options.dryRun { BackupStore.save(error, for: current.id, ranFrom: options.ranFrom, in: store) }
                lines.append(Line(graph: current.name, message: error.localizedDescription, failed: true))
                continue
            }
            do {
                if options.dryRun {
                    let size = ByteCountFormatter.string(fromByteCount: Int64(bundle.savedBytes), countStyle: .file)
                    let target = BackupStore.remote(for: current.backup) ?? "this Mac"
                    var text = "\(counted(bundle.decisions, "decision")) in \(counted(bundle.files.count, "file")), \(size), to \(target)"
                    text += "; signs as \(identity(for: current, accounts: accounts)?.display ?? "git's own identity")"
                    if !bundle.untold.isEmpty { text += "; \(BackupMessages.untold(bundle.untold.count))" }
                    lines.append(Line(graph: current.name, message: text))
                    let newFolders = DecisionOwners(arrangement: arrangement, map: FolderFile.load(from: outDirectory), plans: saved).newFolders(in: current)
                    for warning in BackupWarnings.warnings(graph: current, arrangement: arrangement, accounts: accounts, root: root, newFolders: newFolders, repoHasOtherHistory: nil, dismissed: []) {
                        lines.append(Line(graph: current.name, message: "\(warning.title). \(warning.detail)"))
                    }
                    continue
                }
                let outcome = try BackupRunner.run(
                    bundle: bundle, graph: current, identity: identity(for: current, accounts: accounts),
                    message: BackupMessages.defaultMessage(graph: current, decisions: bundle.decisions, now: now),
                    store: store, createRepo: !options.ifDue, ranFrom: options.ranFrom, log: { log("  " + $0) }
                )
                lines.append(Line(graph: current.name, message: outcome.message))
            } catch is BackupBusy {
                lines.append(Line(graph: current.name, message: "Skipped: another backup is running."))
            } catch {
                lines.append(Line(graph: current.name, message: error.localizedDescription, failed: true))
            }
        }
        return lines
    }

    /// What the background job runs: every listed folder's due backups.
    static func runScheduled(store: URL = BackupStore.folder, now: Date = .now, confirmed: [String: String], log: (String) -> Void = { _ in }) -> [Line] {
        var lines: [Line] = []
        var seen = Set<String>()
        for path in ScheduledBackups.load(in: store) {
            guard let out = DataFolder.named(path) else {
                log("\(AgentGuide.abbreviate(path)) isn't there any more, so it was skipped.")
                continue
            }
            // A folder can be listed by its old name and its new one.
            guard seen.insert(out.standardizedFileURL.path).inserted else { continue }
            do {
                let options = Options(ifDue: true, ranFrom: "background")
                lines += try run(outDirectory: out, options: options, store: store, now: now, confirmed: confirmed, log: log)
            } catch {
                lines.append(Line(graph: AgentGuide.abbreviate(path), message: error.localizedDescription, failed: true))
            }
        }
        return lines
    }
}

// MARK: - Restoring

/// Adds what one or more backups hold to the folder in use. The index isn't in a backup, because
/// it's made again from the projects.
enum BackupRestore {
    struct Source: Hashable, Identifiable, Sendable {
        /// "MarcusLai07/personal-kb", or a graph's name for a copy on this Mac.
        var name: String
        /// An HTTPS GitHub URL or a local repo path.
        var remote: String
        var login: String?
        var id: String { remote }

        /// A GitHub repo by owner and name, read as `login`.
        static func github(login: String, repo: String) -> Source {
            Source(name: "\(login)/\(repo)", remote: "https://github.com/\(login)/\(repo).git", login: login)
        }
    }

    /// The backups set up for this folder: each one's GitHub repo, or its copy on this Mac.
    static func sources(plans: [GraphPlan], store: URL = BackupStore.folder) -> [Source] {
        plans.compactMap { plan in
            switch plan.backup.destination {
            case .github:
                guard let login = plan.backup.login, !plan.backup.repo.isEmpty else { return nil }
                return .github(login: login, repo: plan.backup.repo)
            case .local:
                let mirror = BackupStore.mirror(for: plan.backup, graph: plan, in: store)
                guard FileManager.default.fileExists(atPath: mirror.appendingPathComponent(".git").path) else { return nil }
                return Source(name: "\(plan.name) (this Mac)", remote: mirror.path, login: nil)
            case .none:
                return nil
            }
        }
    }

    /// Clones one backup's latest version into `folder` and checks it's one Graphitree wrote.
    static func fetch(_ source: Source, into folder: URL) throws {
        let parent = folder.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let isLocal = source.remote.hasPrefix("/")
        let git = try GitMirror(directory: folder, remote: source.remote, login: source.login)
        try git.git(["clone", "--quiet"] + (isLocal ? [] : ["--depth", "1"]) + [source.remote, folder.path], in: parent, timeout: 900)
        let readme = (try? String(contentsOf: folder.appendingPathComponent(BackupContents.readmeName), encoding: .utf8)) ?? ""
        guard readme.contains(BackupContents.mark) || FileManager.default.fileExists(atPath: folder.appendingPathComponent(BackupContents.oldGraphFile).path) else {
            throw PlaybookError(message: "\(source.name) isn't a backup Graphitree wrote, so nothing was restored.")
        }
    }

    // MARK: What a backup has

    /// A cleanup decision, with the day it was made.
    struct Rule: Hashable, Sendable {
        let action: CurationAction
        let at: String
    }

    struct Decisions: Sendable {
        var rules: [Rule] = []
        var leftOut: [LeftOut.Line] = []
        var map: FolderMap?
        var graphs: [GraphPlan] = []
        /// Whether the folder it's from had more graphs than this one.
        var isOneOfSeveral = false
        /// What can't come back, in words.
        var lost: [String] = []
        /// Decisions about things the new index doesn't have, in words.
        var notNeeded: [String] = []
    }

    /// Reads a fetched backup. One from before 0.12 names items by graphify's ids, which the graph in
    /// it can still turn into the new ones. `index` is only opened for those.
    static func decisions(from folder: URL, index: @autoclosure () throws -> GraphIndex) throws -> Decisions {
        var found = Decisions()
        func url(_ name: String) -> URL { folder.appendingPathComponent(name) }
        /// One damaged file doesn't keep the others from coming back.
        func read<T>(_ name: String, _ load: (URL) throws -> T?) -> T? {
            guard FileManager.default.fileExists(atPath: url(name).path) else { return nil }
            if let value = try? load(url(name)) { return value }
            found.lost.append("\(name) can't be read, so nothing in it comes back")
            return nil
        }
        found.map = read(FolderFile.fileName) { _ in FolderFile.load(from: folder) }
        found.graphs = read(GraphPlans.fileName) { _ in GraphPlans.load(from: folder) } ?? []
        found.leftOut = read(LeftOut.fileName) { try JSONDecoder().decode(LeftOut.self, from: Data(contentsOf: $0)).lines } ?? []
        found.isOneOfSeveral = read(BackupContents.readmeName) { try String(contentsOf: $0, encoding: .utf8) }?.contains(BackupContents.severalMark) == true

        guard let log = read(BackupContents.rulesName, { try CurationLog(url: $0) }) else { return found }
        var entries = log.entries
        let isOld = FileManager.default.fileExists(atPath: url(BackupContents.oldGraphFile).path)
        if isOld {
            let carried = try CarriedDecisions.carry(log, old: oldItems(in: url("graph")), index: index(), now: .now)
            entries += carried.add
            found.lost += carried.lost
            found.notNeeded += carried.notNeeded
        }
        for entry in RuleSet(entries: entries).active {
            guard let action = CurationAction(entry) else { continue }
            if action.fitsNewIndex {
                found.rules.append(Rule(action: action, at: entry.at))
            } else if !isOld {
                // The move couldn't match these either, so there's no graph left to ask.
                switch action {
                case .hideNode, .rejectLink: found.lost.append("\(entry.inWords): only the old graph knew where it was")
                default: found.notNeeded.append("\(entry.inWords): the new index has nothing like it")
                }
            }
        }
        let undone = Set(entries.compactMap { $0.op == CurationEntry.Op.revoke ? $0.rule : nil })
        found.lost += log.entries.filter { !CurationEntry.Op.known.contains($0.op) && !undone.contains($0.id) }.map(\.inWords)
        found.lost += Array(repeating: "A line of \(BackupContents.rulesName) that can't be read", count: log.unreadableLines)
        return found
    }

    /// What graphify knew, from the parts an old backup has its graph in.
    private static func oldItems(in folder: URL) -> [String: OldItem] {
        var items: [String: OldItem] = [:]
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            // Some parts have only links.
            guard file.pathExtension == "json", let part = try? OldGraph.items(in: file) else { continue }
            items.merge(part) { first, _ in first }
        }
        return items
    }

    // MARK: Adding it

    struct Added: Equatable, Sendable {
        /// What happened to something a folder has only one of.
        enum Setting: Sendable {
            /// The backup had none.
            case none
            case taken
            /// The folder in use had its own.
            case kept
        }

        var rules = 0
        var leftOut = 0
        var labels = Setting.none
        var graphs = Setting.none
        /// Whether some folders can be in no restored graph.
        var hasRest = false
        var lost: [String] = []
        var notNeeded: [String] = []

        /// What was done, for the person to read.
        var summary: [String] {
            var lines: [String] = []
            let counts = [(rules, "cleanup decision"), (leftOut, "left-out path")].filter { $0.0 > 0 }.map { counted($0.0, $0.1) }
            if !counts.isEmpty {
                lines.append("Added \(counts.joined(separator: " and ")).")
            } else if labels != .taken, graphs != .taken {
                lines.append(lost.isEmpty ? "Everything in it was here already." : "Nothing was added.")
            }
            for (name, setting) in [("Folder labels", labels), ("Separate graphs", graphs)] where setting != .none {
                lines.append("\(name): \(setting == .taken ? "taken from the backup" : "yours stay as they were").")
            }
            if hasRest { lines.append("Folders that aren't in the backup go in a graph called \(restName), which isn't backed up.") }
            return lines
        }
    }

    /// The graph for what the restored ones don't cover.
    static let restName = "Everything else"
    private static let restID = "everything-else"

    /// Adds what backups have to the folder in use. Nothing that's there is replaced or taken away,
    /// and what's there already isn't added again.
    static func add(_ backups: [Decisions], to folder: URL, now: Date) throws -> Added {
        guard !backups.isEmpty else { throw PlaybookError(message: "Pick at least one backup to restore.") }
        guard DataFolder.isOne(folder) else { throw PlaybookError(message: "\(BackupContents.notMoved(folder)) Move them first, then restore.") }
        func isMissing(_ name: String) -> Bool { !FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) }

        // Read before anything is written, so that a file that can't be read stops all of it.
        var log = try CurationLog(url: folder.appendingPathComponent(BackupContents.rulesName))
        _ = try LeftOut.now(for: GraphSource(outDirectory: folder))

        var added = Added(lost: unique(backups.flatMap(\.lost)), notNeeded: unique(backups.flatMap(\.notNeeded)))
        if let map = mergedMap(backups.compactMap(\.map)) {
            added.labels = isMissing(FolderFile.fileName) ? .taken : .kept
            if added.labels == .taken { try FolderFile.save(map, to: folder) }
        }
        var graphs = unique(backups.flatMap(\.graphs), by: \.id)
        if !graphs.isEmpty {
            added.graphs = isMissing(GraphPlans.fileName) ? .taken : .kept
            if added.graphs == .taken {
                added.hasRest = backups.contains(where: \.isOneOfSeveral) && !graphs.contains { $0.id == restID }
                // A folder nobody has put in a graph joins the first one. Without this, that could be
                // one that's backed up to an account the folder has nothing to do with.
                if added.hasRest { graphs.insert(GraphPlan(id: restID, name: restName, areaIDs: [], isHome: !graphs.contains(where: \.isHome)), at: 0) }
                try GraphPlans.save(graphs, to: folder)
            }
        }

        // Asked again, because the labels say which folders hold projects.
        let source = GraphSource(outDirectory: folder)
        let here = try LeftOut.now(for: source).lines
        let lines = unique(backups.flatMap(\.leftOut)).filter { !here.contains($0) }
        _ = try LeftOut.change(in: source, adding: lines)
        added.leftOut = lines.count

        let known = Set(RuleSet(entries: log.entries).active.compactMap { CurationAction($0)?.meaning })
        let rules = unique(backups.flatMap(\.rules).filter { !known.contains($0.action.meaning) }, by: \.action.meaning)
        added.rules = rules.count
        guard !rules.isEmpty else { return added }
        var entries = log.entries(for: rules.map(\.action), at: now)
        for place in entries.indices { entries[place].at = rules[place].at }
        try log.append(entries)
        return added
    }

    /// Folder labels, made areas, placements and labels of your own from every backup, the first one
    /// winning. Nil when none has any.
    static func mergedMap(_ maps: [FolderMap]) -> FolderMap? {
        guard var result = maps.first else { return nil }
        for map in maps.dropFirst() {
            result.folders += map.folders.filter { folder in !result.folders.contains { $0.path == folder.path } }
            result.arrangedAreas += map.arrangedAreas.filter { area in !result.arrangedAreas.contains { $0.id == area.id } }
            result.placement.merge(map.placement) { first, _ in first }
            for kind in map.kinds {
                if let place = result.kinds.firstIndex(of: kind) {
                    // A graph's backup only has your version of the labels its own folders use.
                    if FolderPurpose.defaults.contains(where: { $0.isSame(as: result.kinds[place]) }) { result.kinds[place] = kind }
                } else {
                    result.kinds.append(kind)
                }
            }
        }
        let isEmpty = result.folders.isEmpty && result.arrangedAreas.isEmpty && result.placement.isEmpty && result.kinds.isSame(as: FolderPurpose.defaults)
        return isEmpty ? nil : FolderMap(folders: result.folders, arrangedAreas: result.arrangedAreas, placement: result.placement, kinds: result.kinds)
    }

    private static func unique<T>(_ list: [T], by key: (T) -> some Hashable) -> [T] {
        var seen = Set<AnyHashable>()
        return list.filter { seen.insert(AnyHashable(key($0))).inserted }
    }

    private static func unique<T: Hashable>(_ list: [T]) -> [T] { unique(list, by: { $0 }) }
}

private extension CurationEntry.Op {
    static let known: Set<String> = [hidePath, hideNode, hideConfigLabel, rejectEdges, rejectEdge, keep, revoke]
}

extension CurationAction {
    /// The decision a line of the log makes, or nil when it makes none.
    init?(_ entry: CurationEntry) {
        let note = entry.note ?? ""
        switch entry.op {
        case CurationEntry.Op.hidePath:
            guard let glob = entry.glob else { return nil }
            self = .hidePath(glob: glob, note: note)
        case CurationEntry.Op.hideNode:
            guard let node = entry.node else { return nil }
            self = .hideNode(id: node, label: note)
        case CurationEntry.Op.hideConfigLabel:
            guard let label = entry.label else { return nil }
            self = .hideConfigLabel(key: label)
        case CurationEntry.Op.rejectEdges:
            guard let target = entry.target else { return nil }
            self = .rejectCrossLinks(node: target, label: note)
        case CurationEntry.Op.rejectEdge:
            guard let source = entry.source, let target = entry.target, let relation = entry.relation else { return nil }
            self = .rejectLink(source: source, target: target, relation: relation, note: note)
        case CurationEntry.Op.keep:
            guard let finding = entry.finding else { return nil }
            self = .keep(findingID: finding, note: note)
        default:
            return nil
        }
    }

    /// The same for two decisions that say the same: a note adds nothing, and a link has no direction.
    var meaning: CurationAction {
        switch self {
        case .hidePath(let glob, _): return .hidePath(glob: glob, note: "")
        case .hideNode(let id, _): return .hideNode(id: id, label: "")
        case .hideConfigLabel: return self
        case .rejectCrossLinks(let node, _): return .rejectCrossLinks(node: node, label: "")
        case .rejectLink(let source, let target, let relation, _): return .rejectLink(source: min(source, target), target: max(source, target), relation: relation, note: "")
        case .keep(let finding, _): return .keep(findingID: finding, note: "")
        }
    }

    /// Whether it's about something the new index can have. Its ids are made of parts, and graphify's
    /// aren't.
    var fitsNewIndex: Bool {
        switch self {
        case .hidePath: return true
        case .hideNode(let id, _): return id.contains("|")
        case .rejectLink(let source, let target, _, _): return source.contains("|") && target.contains("|")
        case .keep(let finding, _): return ["generated:", "duplicate:"].contains(where: finding.hasPrefix)
        case .hideConfigLabel, .rejectCrossLinks: return false
        }
    }
}
