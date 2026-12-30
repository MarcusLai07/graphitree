import CryptoKit
import Foundation

// Backing up a graph: Graphitree builds the files one graph's backup holds, filtered so nothing
// from another graph gets in, copies them into its own git repo for that backup, commits with the
// identity the owner's git rules give that account, and pushes. A backup holds what the person
// decided. The index isn't in it, because it's made again from their projects.

// MARK: - A git repo Graphitree keeps for one backup

/// A git repo in Application Support that mirrors one backup. Files are copied in, then committed
/// and pushed. It never force-pushes: commits pushed from elsewhere are taken in when that's a
/// plain fast-forward, and it stops when the histories have split.
struct GitMirror {
    let directory: URL
    /// An HTTPS GitHub URL, a local path (the checks), or nil for a backup that stays on this Mac.
    let remote: String?
    private var environment: [String: String] = ["GIT_TERMINAL_PROMPT": "0"]
    private var credential: [String] = []
    /// The copy is Graphitree's own, so how the person signs, checks and converts files in their repos
    /// doesn't apply: any of it could stop a backup, or change what's in it.
    private static let settings = ["commit.gpgSign=false", "push.gpgSign=false", "merge.verifySignatures=false", "core.hooksPath=/dev/null",
                                   "core.attributesFile=/dev/null", "core.autocrlf=false"].flatMap { ["-c", $0] }

    /// Pushes with the token of the account that was picked, whichever one is active. The address stays as
    /// it is where the person's git rewrites GitHub's to SSH, because the key there can be another account's.
    static func signedIn(to remote: String, gh: String) -> [String] {
        ["credential.helper=", "credential.helper=!\(gh) auth git-credential", "url.\(remote).insteadOf=\(remote)", "url.\(remote).pushInsteadOf=\(remote)"].flatMap { ["-c", $0] }
    }

    init(directory: URL, remote: String?, login: String?) throws {
        self.directory = directory
        self.remote = remote
        if let login, let remote, remote.hasPrefix("https://"), let gh = PlaybookBackup.gh() {
            environment["GH_TOKEN"] = try PlaybookBackup.token(for: login)
            credential = Self.signedIn(to: remote, gh: gh)
        }
    }

    @discardableResult
    func git(_ arguments: [String], in folder: URL? = nil, timeout: TimeInterval = 300, allowFailure: Bool = false) throws -> ProcessOutput {
        let result = try ProcessRunner.run(PlaybookBackup.git(), Self.settings + credential + arguments, in: folder ?? directory, environment: environment, timeout: timeout)
        guard result.status == 0 || allowFailure else {
            let message = (result.errors + result.output).trimmingCharacters(in: .whitespacesAndNewlines)
            throw PlaybookError(message: message.isEmpty ? "git \(arguments.first ?? "") failed." : message)
        }
        return result
    }

    /// Clones the remote when it already has history, otherwise starts an empty repo, then points
    /// origin at the remote. Returns whether this made the copy.
    @discardableResult
    func prepare() throws -> Bool {
        let fileManager = FileManager.default
        let parent = directory.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        var isNew = !fileManager.fileExists(atPath: directory.appendingPathComponent(".git").path)
        // Two repos can get the same folder, as jane/work-kb and jane-work/kb do. The other one's
        // copy goes, because its history would be pushed to this one.
        if !isNew, let remote {
            let origin = try git(["config", "--get", "remote.origin.url"], allowFailure: true).output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !origin.isEmpty, origin != remote {
                try fileManager.removeItem(at: directory)
                isNew = true
            }
        }
        if isNew {
            let heads = try remote.map { try git(["ls-remote", "--heads", $0], in: parent, timeout: 60, allowFailure: true) }
            if let remote, let heads, heads.status == 0, !heads.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if fileManager.fileExists(atPath: directory.path) { try fileManager.removeItem(at: directory) }
                try git(["clone", "--quiet", remote, directory.path], in: parent, timeout: 600)
            } else {
                if let heads, heads.status != 0, let remote, !remote.hasPrefix("/") {
                    throw PlaybookError(message: "Couldn't reach \(remote): \((heads.errors + heads.output).trimmingCharacters(in: .whitespacesAndNewlines))")
                }
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                try git(["init", "--quiet", "-b", "main"])
            }
        }
        guard let remote else { return isNew }
        let remotes = try git(["remote"]).output.split(separator: "\n")
        try git(remotes.contains("origin") ? ["remote", "set-url", "origin", remote] : ["remote", "add", "origin", remote])
        return isNew
    }

    /// Learns what the remote has now. What it no longer has is forgotten, so a repo that was deleted
    /// and made again is seen to be empty, and gets everything.
    func fetch(_ remote: String) throws {
        let fetch = try git(["fetch", "--quiet", "--prune", "origin"], timeout: 600, allowFailure: true)
        guard fetch.status == 0 else {
            throw PlaybookError(message: "Couldn't fetch \(remote): \((fetch.errors + fetch.output).trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// Takes in commits pushed from elsewhere when that's a fast-forward. Throws when the histories
    /// have split, rather than overwrite anything.
    func catchUp() throws {
        guard let remote else { return }
        try fetch(remote)
        guard try git(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/main"], allowFailure: true).status == 0 else { return }
        guard try git(["rev-parse", "--verify", "--quiet", "HEAD"], allowFailure: true).status == 0 else {
            try git(["checkout", "--quiet", "-B", "main", "origin/main"])
            return
        }
        if try git(["merge-base", "--is-ancestor", "origin/main", "HEAD"], allowFailure: true).status == 0 { return }
        if try git(["merge-base", "--is-ancestor", "HEAD", "origin/main"], allowFailure: true).status == 0 {
            try git(["merge", "--quiet", "--ff-only", "origin/main"])
            return
        }
        throw PlaybookError(message: "\(remote) has commits this Mac's copy doesn't, and the two histories have split. Nothing was changed or pushed. Pick a new repo for this backup, or sort out the copy in \(directory.path).")
    }

    /// Stops when the repo holds files that aren't a backup's, because a backup replaces everything
    /// in it. `others` picks those out of a commit's files. A copy made just now goes again.
    func stopAtOthersFiles(madeNow: Bool, others: (_ files: [String], _ commit: String) -> [String]) throws {
        var commits = commitID("HEAD").map { [$0] } ?? []
        // With no main there, what the repo holds is on another branch, such as master.
        if remote != nil, commitID("refs/remotes/origin/main") == nil {
            commits += try git(["for-each-ref", "--format=%(objectname)", "refs/remotes/origin"]).output.split(separator: "\n").map(String.init)
        }
        for commit in commits {
            let names = others(try git(["ls-tree", "-r", "--name-only", "-z", commit]).output.split(separator: "\0").map(String.init), commit)
            guard !names.isEmpty else { continue }
            if madeNow { try? FileManager.default.removeItem(at: directory) }
            let more = names.count > 3 ? " and \(names.count - 3) more" : ""
            throw PlaybookError(message: "\(remote ?? directory.path) already holds other files: \(names.prefix(3).joined(separator: ", "))\(more). A backup would take them out, so nothing was changed or pushed. Pick a repo name that isn't used yet, or move them somewhere else first.")
        }
    }

    /// A file's text in a commit, or nil when it has none by that name.
    func text(of name: String, at commit: String) -> String? {
        guard let shown = try? git(["show", "\(commit):\(name)"], allowFailure: true), shown.status == 0 else { return nil }
        return shown.output
    }

    /// Commits whatever changed. Returns the new commit, or nil when nothing did. With no identity,
    /// git's own is used, and Graphitree's only when git has none.
    func commit(message: String, identity: GitIdentity?) throws -> String? {
        // Forced, so that a name the person's git ignores everywhere is still backed up.
        try git(["add", "-A", "-f"])
        guard !(try git(["status", "--porcelain"]).output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) else { return nil }
        var signing: [String] = []
        if let identity {
            signing = ["-c", "user.name=\(identity.name)", "-c", "user.email=\(identity.email)"]
        } else if (try? git(["config", "--get", "user.email"])) == nil {
            signing = ["-c", "user.name=Graphitree", "-c", "user.email=graphitree@localhost"]
        }
        try git(signing + ["commit", "--quiet", "-m", message])
        return try git(["rev-parse", "HEAD"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Commits on this Mac that the remote doesn't have yet.
    func unpushed() throws -> Int {
        guard remote != nil, try git(["rev-parse", "--verify", "--quiet", "HEAD"], allowFailure: true).status == 0 else { return 0 }
        guard try git(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/main"], allowFailure: true).status == 0 else {
            return Int(try git(["rev-list", "--count", "HEAD"]).output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1
        }
        return Int(try git(["rev-list", "--count", "origin/main..HEAD"]).output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    func push() throws {
        guard remote != nil else { return }
        try git(["push", "--quiet", "-u", "origin", "main"], timeout: 900)
    }

    /// Replaces everything in the copy, except git's own folder, with these files.
    func replaceContents(with files: [String: Data]) throws {
        let fileManager = FileManager.default
        for name in (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [] where name != ".git" {
            try fileManager.removeItem(at: directory.appendingPathComponent(name))
        }
        for (path, data) in files {
            let url = directory.appendingPathComponent(path)
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
    }
}

// MARK: - What a backup holds

/// One row in "Saved" or "Not in the backup".
struct BackupItem: Identifiable, Hashable, Sendable {
    let title: String
    let detail: String
    let why: String
    var bytes = 0
    var isSaved = true

    var id: String { title }
}

/// Everything one graph's backup would write, ready to copy into its repo.
struct BackupBundle: Sendable {
    let graphID: String
    /// Name → contents.
    let files: [String: Data]
    let items: [BackupItem]
    /// The projects it's about, less the ones left out.
    let projects: [String]
    /// How many cleanup decisions and left-out paths it has.
    let decisions: Int
    /// The decisions that go in no graph's backup, because whose they are can't be told, in words.
    let untold: [String]
    /// The notes that stay on this Mac though their folder is ticked, and why.
    var notesLeftOut: [String] = []
    /// What can be ticked for its notes.
    var notesRows: [NotesBackup.Row] = []

    var savedBytes: Int { files.values.reduce(0) { $0 + $1.count } }

    /// Stays the same until a decision changes. The README isn't one: it lists the projects there are.
    var fingerprint: String {
        var hasher = SHA256()
        for (name, data) in files.sorted(by: { $0.key < $1.key }) where name != BackupContents.readmeName {
            hasher.update(data: Data("\(name) \(data.count)\n".utf8))
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

enum BackupContents {
    static let readmeName = "README.md", rulesName = "curation.jsonl"
    static let fileNames: Set<String> = [readmeName, FolderFile.fileName, GraphPlans.fileName, rulesName, LeftOut.fileName]
    /// What a README says that tells Restore whose backup it is. Older ones say the same.
    static let mark = "written by Graphitree", severalMark = "one of several separate graphs"
    /// What every backup had before 0.12, when it held the graph as well.
    static let oldGraphFile = "graph/_index.json"

    /// Which of a repo's files a graph's backup didn't write: all of them when it isn't a backup,
    /// and in one, what someone added, or a README they wrote over its own. `text` reads a file. The
    /// names at the top will do, but then what's inside a backup's own folders goes unseen.
    static func others(_ files: [String], text: (String) -> String?) -> [String] {
        let isOld = files.contains { $0.hasPrefix("graph") } && text(oldGraphFile) != nil, isMarked = text(readmeName)?.contains(mark) == true
        guard isOld || isMarked || files.contains(rulesName) else { return files }
        let isOwnNote = notes(in: files, text: text)
        // Your own rules are a backup's only where its README says it has them. The names at the top
        // have only their folder.
        let hasRules = isMarked && text(readmeName)?.contains("`\(NotesBackup.rulesFile)`") == true
        func isOwnRules(_ file: String) -> Bool { hasRules && (file == NotesBackup.rulesFile || file == OwnRules.folderName && text(NotesBackup.rulesFile) != nil) }
        return files.filter { $0 == readmeName ? !isMarked : !fileNames.contains($0) && !(isOld && OldGraph.isInBackup($0)) && !isOwnNote($0) && !isOwnRules($0) }
    }

    /// Whether a file is in the folder of notes a backup wrote. Without its record, that folder is someone else's.
    private static func notes(in files: [String], text: (String) -> String?) -> (String) -> Bool {
        let folder = NotesPlaces.folderName, record = "\(folder)/\(NotesPlaces.fileName)"
        guard files.contains(where: { $0 == folder || $0 == record }), let places = text(record).flatMap({ try? NotesPlaces.read(Data($0.utf8)) }) else { return { _ in false } }
        return { file in file == folder || file == record || places.places.keys.contains { file.hasPrefix("\(folder)/\($0)/") } }
    }

    /// Builds one graph's backup: what the person decided about it, and nothing that can be made
    /// again. With several graphs, each has only its own, because each can go to another account.
    static func build(graphID: String, arrangement: Arrangement, outDirectory: URL, isPlaybookBackedUp: Bool = true) throws -> BackupBundle {
        guard DataFolder.isOne(outDirectory) else { throw PlaybookError(message: notMoved(outDirectory)) }
        guard let plan = arrangement.graphs.first(where: { $0.id == graphID }) else { throw PlaybookError(message: "That graph isn't there any more.") }
        /// A file's contents, or nil when there isn't one. One that can't be read never counts as
        /// empty, because that would go over a good backup.
        func saved(_ name: String) throws -> Data? {
            let url = outDirectory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            do { return try Data(contentsOf: url) } catch { throw unreadable(name) }
        }
        func unreadable(_ name: String) -> PlaybookError { PlaybookError(message: "\(name) can't be read, so nothing was backed up. The last backup stays as it is.") }

        let mapData = try saved(FolderFile.fileName), plansData = try saved(GraphPlans.fileName), leftOutData = try saved(LeftOut.fileName), rulesData = try saved(rulesName)
        let map = FolderFile.load(from: outDirectory), plans = GraphPlans.load(from: outDirectory)
        if mapData != nil, map == nil { throw unreadable(FolderFile.fileName) }
        if plansData != nil, plans == nil { throw unreadable(GraphPlans.fileName) }
        guard let rulesText = String(data: rulesData ?? Data(), encoding: .utf8) else { throw unreadable(rulesName) }
        let source = GraphSource(outDirectory: outDirectory)
        let leftOut: LeftOut
        do { leftOut = try LeftOut.now(for: source) } catch { throw unreadable(LeftOut.fileName) }

        var files: [String: Data]
        var kept: (rules: [CurationEntry], lines: [LeftOut.Line]) = ([], leftOut.lines)
        var untold: [String] = []
        let owners = DecisionOwners(arrangement: arrangement, map: map, plans: plans, leftOut: leftOut, rules: rulesText, repo: source.scheme.singleRepoName, root: source.rootPath)
        if owners.isSplit {
            let (rules, unknownRules) = owners.rules(of: graphID)
            let (lines, unknownLines) = owners.leftOut(of: graphID)
            let (own, unknownFolders) = owners.map(of: graphID)
            kept = (rules, lines)
            untold = unknownRules + unknownLines + unknownFolders
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            files = [
                FolderFile.fileName: try json(own), GraphPlans.fileName: try json(Graphs(graphs: [owners.plan(plan)])), LeftOut.fileName: try json(LeftOut(lines: lines)),
                rulesName: try rules.reduce(into: Data()) { $0 += try encoder.encode($1) + Data("\n".utf8) },
            ]
        } else {
            files = [
                FolderFile.fileName: try mapData ?? json(FolderMap()), GraphPlans.fileName: try plansData ?? json(Graphs(graphs: arrangement.graphs)),
                LeftOut.fileName: try leftOutData ?? json(leftOut), rulesName: Data(rulesText.utf8),
            ]
            kept.rules = owners.entries
        }
        let projects = arrangement.projects.map(\.path).filter {
            !leftOut.isLeftOut($0) && !arrangement.placement(of: $0).isLeftOut && (!owners.isSplit || owners.graph(ofProject: $0) == graphID)
        }
        // What's ticked is what was saved, also when a folder was moved since this arrangement was opened.
        let ticked = plans?.first { $0.id == graphID } ?? plan
        let notes = try NotesBackup.files(for: ticked, owners: owners, data: outDirectory)
        files.merge(notes.files) { own, _ in own }
        let noteFiles = notes.files.filter { $0.key.hasPrefix(NotesPlaces.folderName + "/") }
        let hasRules = notes.files[NotesBackup.rulesFile] != nil
        files[readmeName] = Data(readmeText(plan: plan, projects: owners.isSplit ? projects : nil, hasNotes: !noteFiles.isEmpty, hasRules: hasRules).utf8)

        let rules = RuleSet(entries: kept.rules).active.count
        func size(_ name: String) -> Int { files[name]?.count ?? 0 }
        var items = [
            BackupItem(title: "Folder labels", detail: FolderFile.fileName, why: "What each main folder is for, and where you put each project.", bytes: size(FolderFile.fileName)),
            BackupItem(title: "Separate graphs", detail: GraphPlans.fileName, why: "Which folders go together, and where each graph is backed up.", bytes: size(GraphPlans.fileName)),
            BackupItem(title: "Cleanup decisions", detail: "\(rulesName) · \(rules) in force", why: "What you hid, rejected or kept. Nothing else can bring these back.", bytes: size(rulesName)),
            BackupItem(title: "What you left out", detail: "\(LeftOut.fileName) · \(counted(kept.lines.count, "path"))", why: "So it's never indexed on another Mac either.", bytes: size(LeftOut.fileName)),
            BackupItem(title: "How to restore", detail: readmeName, why: "Says what each file is.", bytes: size(readmeName)),
            BackupItem(title: "The index", detail: "made from your projects", why: "Graphitree reads your projects again and makes it.", isSaved: false),
            BackupItem(title: "Your code", detail: "in your own repos", why: "It's never copied into a backup.", isSaved: false),
            BackupItem(title: "Your Playbook", detail: "\(PlaybookFile.markdownName), \(PlaybookFile.jsonName)", why: isPlaybookBackedUp ? "It has a backup of its own, set up in the Playbook." : "It isn't backed up anywhere now. Set that up in the Playbook.", isSaved: false),
        ]
        if !noteFiles.isEmpty {
            let count = noteFiles.keys.filter { Note.isNote(($0 as NSString).lastPathComponent) }.count
            items.insert(BackupItem(title: "Notes", detail: "\(NotesPlaces.folderName)/ · \(counted(count, "note"))", why: "What your AI tools noted about the projects in the folders you ticked.", bytes: noteFiles.values.reduce(0) { $0 + $1.count }), at: 4)
        } else if NotesPlaces.hasSome(in: outDirectory) {
            items.append(BackupItem(title: "Notes", detail: "in \(NotesPlaces.folderName)/ on this Mac", why: "They stay here until you tick a folder above.", isSaved: false))
        }
        if hasRules {
            items.insert(BackupItem(title: "Your own rules", detail: NotesBackup.rulesFile, why: "Your own text from .claude/CLAUDE.md. It goes with the general notes.", bytes: size(NotesBackup.rulesFile)), at: 4)
        } else if NotesBackup.hasRules(outDirectory), !ticked.backup.notesFrom.contains(NotesBackup.general) {
            items.append(BackupItem(title: "Your own rules", detail: "in \(NotesBackup.rulesFile) on this Mac", why: "They go along where General is ticked.", isSaved: false))
        }
        return BackupBundle(graphID: graphID, files: files, items: items, projects: projects, decisions: rules + kept.lines.count, untold: untold,
                            notesLeftOut: notes.leftOut, notesRows: NotesBackup.folders(for: ticked, owners: owners, data: outDirectory))
    }

    static func notMoved(_ folder: URL) -> String {
        "Graphitree's files haven't moved out of \(folder.lastPathComponent) yet."
    }

    /// `graphs.json`, as GraphPlans writes it.
    private struct Graphs: Encodable {
        let version = GraphPlans.version
        let graphs: [GraphPlan]
    }

    private static func json(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// `projects` is nil when there's only one graph. No date: git records when each backup was made.
    private static func readmeText(plan: GraphPlan, projects: [String]?, hasNotes: Bool, hasRules: Bool) -> String {
        var text = """
        # \(plan.name)

        A backup \(mark). It holds what its owner decided about these projects, and nothing that can be made again from the code.

        ## What's here

        - `\(FolderFile.fileName)`: what each main folder is for, and where each project goes.
        - `\(GraphPlans.fileName)`: which folders go together, and where each graph is backed up.
        - `\(rulesName)`: what was hidden, rejected or kept, one decision on each line.\(projects == nil ? " Undoing one adds a line." : "")
        - `\(LeftOut.fileName)`: what's left out of the index.\(hasNotes ? "\n- `\(NotesPlaces.folderName)/`: what your AI tools noted about these projects. `\(NotesPlaces.fileName)` says which folder is whose." : "")\(hasRules ? "\n- `\(NotesBackup.rulesFile)`: your own rules for AI tools, from `.claude/CLAUDE.md`." : "")

        ## Restore

        In Graphitree, open Folders, then Back Up, then Restore from Backup, and pick this repo. Its decisions are added to the ones you have. The index is made again from the projects.

        """
        guard let projects else { return text }
        text += "\n## Projects\n\nThis is \(severalMark)."
        if !projects.isEmpty { text += " It covers only these projects:\n\n" + projects.map { "- `\($0)`" }.joined(separator: "\n") }
        return text + "\n"
    }
}

/// "1 decision", "3 decisions".
func counted(_ count: Int, _ thing: String) -> String { "\(count.formatted()) \(thing)\(count == 1 ? "" : "s")" }

// MARK: - Whose a decision is

/// Says which separate graph each decision is about. It goes by the project that's named, and then
/// by the graph that project's folder is in. What can't be told is in no graph, and never in the
/// home graph by default: it could be about anything.
struct DecisionOwners {
    enum Owner: Equatable {
        /// It's for every project.
        case every
        case graphs(Set<String>)
        case unknown
    }

    private let arrangement: Arrangement
    /// The labels and graphs as they were saved, because that's what the person said. The arrangement
    /// also has a label suggested for each new folder, and it hasn't got the folders that are away.
    private let map: FolderMap?
    private let plans: [GraphPlan]
    private let list: LeftOut
    private let groups: Set<String>
    /// The one project of a map of a single repo, where paths start in the repo.
    private let repo: String?
    /// Where the projects are, or empty when that wasn't said.
    private let projectsRoot: String
    let entries: [CurationEntry]
    /// Less the ones that were undone. Those aren't decisions any more, and after a folder moves they
    /// still have its old name, when nothing says whose that was.
    private let inForce: [CurationEntry]
    private let unreadable: Int
    /// What a pattern or a note can give away: the projects and main folders of each graph, and of none.
    private var names: [String?: Set<String>] = [:]
    /// The graphs that have something of that name in their projects, for each pattern that could be about any.
    private var having: [String: Set<String>] = [:]

    /// `root` is where the projects are, to look for those names in them.
    init(arrangement: Arrangement, map: FolderMap?, plans saved: [GraphPlan]?, leftOut: LeftOut = LeftOut(lines: []), rules: String = "", repo: String? = nil, root: String? = nil) {
        (self.arrangement, self.map, list, self.repo, projectsRoot) = (arrangement, map, leftOut, repo, root ?? "")
        plans = saved.flatMap { $0.count > 1 ? $0 : nil } ?? arrangement.graphs
        let labels = arrangement.labels + (map?.folders ?? [])
        groups = Set(labels.filter(\.holdsProjects).map(\.path))
        let lines = rules.split(separator: "\n", omittingEmptySubsequences: true).map { try? JSONDecoder().decode(CurationEntry.self, from: Data($0.utf8)) }
        entries = lines.compactMap { $0 }
        unreadable = lines.count - entries.count
        let undone = Set(entries.compactMap { $0.op == CurationEntry.Op.revoke ? $0.rule : nil })
        inForce = entries.filter { $0.op != CurationEntry.Op.revoke && !undone.contains($0.id) }
        let known = arrangement.projects.map(\.path) + (map?.placement.keys.map { $0 } ?? []) + labels.map(\.path)
            + leftOut.lines.map(\.project).filter { $0 != LeftOut.everyProject } + inForce.compactMap(path(of:)).map(project(of:))
        for name in Set(known) { names[graph(ofProject: name), default: []].insert(name) }
        guard isSplit else { return }
        let patterns = inForce.filter { $0.op == CurationEntry.Op.hidePath }.compactMap(\.glob)
            + leftOut.lines.filter { [LeftOut.everyProject, repo].contains($0.project) }.map { pattern(of: $0) }
        let loose = Dictionary(patterns.map { ($0, PathPattern($0)) }.filter { $1.start == nil && !$1.telling.isEmpty }, uniquingKeysWith: { first, _ in first })
        let projects = Dictionary(grouping: arrangement.projects.map(\.path), by: graph(ofProject:))
        for (graph, own) in names {
            guard let graph else { continue }
            let folders = root.map { root in (projects[graph] ?? []).map { (root as NSString).appendingPathComponent($0) } } ?? []
            for pattern in Self.found(loose, named: own, in: folders) { having[pattern, default: []].insert(graph) }
        }
    }

    /// The patterns whose telling names a graph has every one of: in the names of its projects and main
    /// folders, or of a file or folder somewhere in those projects.
    private static func found(_ patterns: [String: PathPattern], named own: Set<String>, in folders: [String]) -> Set<String> {
        var missing = patterns.mapValues(\.telling), found = Set<String>(), seen = Set<String>()
        func see(_ name: String) {
            guard seen.insert(name).inserted else { return }
            for (pattern, names) in missing {
                let left = names.filter { !$0.matches(name) }
                missing[pattern] = left.isEmpty ? nil : left
                if left.isEmpty { found.insert(pattern) }
            }
        }
        for part in own.flatMap({ $0.split(separator: "/") }) { see(String(part)) }
        for folder in folders {
            let walker = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            while !missing.isEmpty, let url = walker?.nextObject() as? URL {
                let name = url.lastPathComponent
                // Only on a folder: on a file, macOS skips the next folder instead.
                if StackScan.skippedFolders.contains(name), (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { walker?.skipDescendants() }
                see(name)
            }
        }
        return found
    }

    var isSplit: Bool { plans.count > 1 }

    // MARK: A project

    /// The graph a project is in, left out or gone from this Mac included, or nil when nobody has said.
    func graph(ofProject project: String) -> String? {
        switch (map ?? arrangement.folderMap).placement[project] {
        case .area(let area): return graph(ofFolder: area)
        case .leftOut(_, let area): return area.flatMap(graph(ofFolder:))
        case nil:
            // A worktree is its repo's, which can be inside a project. It's nobody's when that isn't in any.
            if let repo = arrangement.project(project)?.worktreeOf {
                return arrangement.projects.map(\.path).first { repo == $0 || repo.hasPrefix($0 + "/") }.flatMap(graph(ofProject:))
            }
            return graph(ofFolder: String(project.prefix { $0 != "/" }))
        }
    }

    /// The graph of a main folder, or of an area made in Arrange.
    private func graph(ofFolder folder: String) -> String? { plans.first { $0.areaIDs.contains(folder) }?.id }

    /// The main folders shown in a graph that nobody has put in one, as a new folder is.
    func newFolders(in graph: GraphPlan) -> [String] {
        isSplit ? graph.areaIDs.compactMap(arrangement.area).flatMap(\.labelPaths).filter { self.graph(ofFolder: $0) == nil } : []
    }

    /// `work/shop` for a path in it, and `work` for a pattern that covers the folder.
    private func project(of path: String) -> String {
        let parts = path.split(separator: "/").prefix(2)
        return groups.contains(String(parts.first ?? "")) ? parts.joined(separator: "/") : String(parts.first ?? "")
    }

    // MARK: A decision

    /// The path or item a decision names, as far as it names one project. Patterns come apart later.
    private func path(of entry: CurationEntry) -> String? {
        switch entry.op {
        case CurationEntry.Op.hidePath: return entry.glob.flatMap { PathPattern($0).start }
        case CurationEntry.Op.hideNode: return path(ofItem: entry.node)
        case CurationEntry.Op.keep: return path(ofFinding: entry.finding)
        default: return nil
        }
    }

    /// An item's id starts with its project. The ids from before 0.12 say nothing.
    private func path(ofItem id: String?) -> String? {
        guard let parts = id?.components(separatedBy: "|"), parts.count > 1 else { return nil }
        return parts[0] == repo ? parts[1] : parts[0]
    }

    private func path(ofFinding finding: String?) -> String? {
        guard let finding, let colon = finding.firstIndex(of: ":") else { return nil }
        let rest = String(finding[finding.index(after: colon)...])
        return ["generated", "duplicate"].contains(String(finding[..<colon])) ? rest : nil
    }

    func owner(of entry: CurationEntry) -> Owner {
        switch entry.op {
        case CurationEntry.Op.hidePath:
            return entry.glob.map(owner(ofPattern:)) ?? .unknown
        case CurationEntry.Op.rejectEdge:
            let ends = [entry.source, entry.target].map { path(ofItem: $0).flatMap { graph(ofProject: project(of: $0)) } }
            // A link between two graphs is about both, so either backup would give the other away.
            return ends[0] == ends[1] ? ends[0].map { .graphs([$0]) } ?? .unknown : .unknown
        default:
            return path(of: entry).flatMap { graph(ofProject: project(of: $0)) }.map { .graphs([$0]) } ?? .unknown
        }
    }

    private func owner(ofPattern written: String) -> Owner {
        let pattern = PathPattern(written)
        if let start = pattern.start { return graph(ofProject: project(of: start)).map { .graphs([$0]) } ?? .unknown }
        // Any name can be a client's, so it goes only where there's something of that name. `**/shop/**`
        // is for everywhere, and still says there's a project called shop.
        guard pattern.telling.isEmpty else { return having[written].map { .graphs($0) } ?? .unknown }
        // A project can be called what a tool calls its folder, such as `build`.
        let named = names.filter { _, names in names.contains { name in name.split(separator: "/").contains { part in pattern.names.contains { $0.matches(String(part)) } } } }
        let graphs = Set(named.keys.compactMap { $0 })
        return named.isEmpty ? .every : graphs.isEmpty ? .unknown : .graphs(graphs)
    }

    /// A left-out line's pattern as a rule would have it. In a single repo, a slash before it says it starts there.
    private func pattern(of line: LeftOut.Line) -> String { line.project == repo && line.pattern.hasPrefix("/") ? String(line.pattern.dropFirst()) : line.pattern }

    private func owner(of line: LeftOut.Line) -> Owner {
        if line.project == LeftOut.everyProject || (line.project == repo && !line.pattern.isEmpty) { return owner(ofPattern: pattern(of: line)) }
        return graph(ofProject: line.project).map { .graphs([$0]) } ?? .unknown
    }

    // MARK: One graph's share

    private func isIn(_ graph: String, _ owner: Owner) -> Bool {
        switch owner {
        case .every: return true
        case .graphs(let graphs): return graphs.contains(graph)
        case .unknown: return false
        }
    }

    /// A graph's cleanup decisions in force, with the ones that are in no graph, in words.
    func rules(of graph: String) -> (kept: [CurationEntry], unknown: [String]) {
        var kept: [CurationEntry] = [], unknown: [String] = []
        for entry in inForce {
            let owner = owner(of: entry)
            if isIn(graph, owner) {
                var entry = entry
                if let note = entry.note, givesAway(note, from: graph) { entry.note = nil }
                kept.append(entry)
            } else if owner == .unknown {
                unknown.append(entry.inWords)
            }
        }
        if unreadable > 0 { unknown += Array(repeating: "A line that can't be read", count: unreadable) }
        return (kept, unknown)
    }

    func leftOut(of graph: String) -> (kept: [LeftOut.Line], unknown: [String]) {
        let owned = list.lines.map { ($0, owner(of: $0)) }
        return (owned.filter { isIn(graph, $0.1) }.map(\.0), owned.filter { $0.1 == .unknown }.map { "Leave out \($0.0.project)\($0.0.pattern.isEmpty ? "" : ": \($0.0.pattern)")" })
    }

    /// A graph's main folders, areas and placements, and only the labels of your own that those use.
    func map(of graph: String) -> (kept: FolderMap, unknown: [String]) {
        let whole = map ?? arrangement.folderMap
        var kept = whole
        kept.folders = whole.folders.filter { self.graph(ofProject: $0.path) == graph }
        kept.arrangedAreas = whole.arrangedAreas.filter { self.graph(ofFolder: $0.id) == graph }
        var unnamed: [String] = []
        for (project, place) in kept.placement {
            kept.placement[project] = self.graph(ofProject: project) == graph ? place : nil
            // An area is called after its first folder, which can be a project of another graph.
            guard kept.placement[project] != nil, let area = place.areaID ?? place.leftOutFrom, self.graph(ofProject: area) != graph, let name = whole.label(area)?.areaName.lowercased() else { continue }
            let own = kept.folders.first { $0.isIncluded && $0.areaName.lowercased() == name }
            kept.placement[project] = own.map { place.moved(to: $0.path) }
            if own == nil { unnamed.append(project) }
        }
        let used = Set(kept.folders.map(\.purpose.id) + kept.arrangedAreas.map(\.purpose.id))
        kept.kinds = whole.kinds.compactMap { kind in used.contains(kind.id) ? kind : FolderPurpose.defaults.first { $0.id == kind.id } }
        // Only what was saved is a decision. The rest are suggestions for new folders.
        guard let map else { return (kept, []) }
        let inUse = Set(map.folders.map(\.purpose.id) + map.arrangedAreas.map(\.purpose.id))
        // A folder that isn't here can't be put in a graph, and its label stays on this Mac.
        let here = Set(arrangement.labels.map(\.path))
        var unknown = map.folders.filter { here.contains($0.path) && self.graph(ofProject: $0.path) == nil }.map { "The label on \($0.path)" }
            + (map.placement.keys.filter { self.graph(ofProject: $0) == nil } + unnamed).sorted().map { "Where \($0) goes" }
            + map.kinds.filter { kind in !inUse.contains(kind.id) && !FolderPurpose.defaults.contains { $0.isSame(as: kind) } }.map { "The label \($0.title), which no folder has" }
        for place in kept.folders.indices where givesAway(kept.folders[place].note, from: graph) {
            unknown.append("The note on \(kept.folders[place].path)")
            kept.folders[place].note = ""
        }
        return (kept, unknown)
    }

    /// A graph as it was saved, so with the folders that aren't on this Mac now and without new ones. A
    /// folder that's a project of another graph isn't named, though its label gives it this one's area.
    func plan(_ plan: GraphPlan) -> GraphPlan {
        guard var saved = plans.first(where: { $0.id == plan.id }) else { return plan }
        saved.areaIDs.removeAll { self.graph(ofProject: $0) != plan.id }
        saved.backup.notesFrom.removeAll { $0 != NotesBackup.general && self.graph(ofProject: $0) != plan.id }
        return saved
    }

    // MARK: Notes

    /// The main folder or area whose tick a project's notes go by in a graph's backup. Nil when the
    /// project isn't in that graph, or nobody has labelled its folder. It's a stray when it was put there from
    /// a work or client folder, or one without a label: its notes can still be the job's or the client's.
    func notesPlace(of project: String, in graph: String) -> (folder: String, isStray: Bool)? {
        let main = ProjectPlaces.mainFolder(of: project), place = map?.placement[project], folder = place?.areaID ?? place?.leftOutFrom ?? main
        guard !project.isEmpty, purpose(of: folder) != nil, !isSplit || self.graph(ofProject: project) == graph else { return nil }
        return (folder, folder != main && purpose(of: main)?.isShared != false)
    }

    func isLabelled(_ folder: String) -> Bool { purpose(of: folder) != nil }

    func folderName(_ folder: String) -> String { map?.arrangedAreas.first { $0.id == folder }?.name ?? folder }

    private func purpose(of folder: String) -> FolderPurpose? {
        map?.label(folder)?.purpose ?? map?.arrangedAreas.first { $0.id == folder }?.purpose
    }

    /// Finds the projects and main folders of every other graph, and of none, in a note's text. Nil with one
    /// graph, which has no others. Notes have whole paths in them, and often only a project's name.
    /// `also` is projects that may not be on this Mac any more.
    func namesOfOthers(than graph: String, also: [String]) -> NSRegularExpression? {
        guard isSplit else { return nil }
        func last(_ name: String) -> String { (name as NSString).lastPathComponent }
        let known = names.values.reduce(into: Set(also.filter { !$0.isEmpty })) { $0.formUnion($1) }
        let own = known.filter { self.graph(ofProject: $0) == graph }, ownNames = Set(own.map { last($0).lowercased() })
        let root = (projectsRoot as NSString).lastPathComponent
        func isClients(_ folder: String?) -> Bool { folder.flatMap(purpose).map { $0.isShared && $0.id != FolderPurpose.work.id } ?? false }
        var parts: [String] = [], clients: [String] = []
        func words(_ name: String) -> [Substring] {
            name.replacingOccurrences(of: "(?<=[a-z0-9])(?=[A-Z])", with: "-", options: .regularExpression).split { "-_. ".contains($0) }
        }
        /// Whether a name says nothing by itself, such as `app`, `my-work` or `2024`.
        func isGeneral(_ name: String) -> Bool { words(name).allSatisfy { Self.generalWords.contains($0.lowercased()) || $0.allSatisfy(\.isNumber) } }
        /// A client's name counts in every way it's written, also at the start of a longer one: `acme_orders`, `AcmeCorp`.
        func addClient(_ name: String) {
            clients.append(words(name).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[-_.\\s]*"))
        }
        for name in known.subtracting(own).map(NotesBackup.withoutAccents).sorted() {
            let plain = NSRegularExpression.escapedPattern(for: name), isMain = !name.contains("/")
            if isMain {
                // An ordinary word until a slash follows it, or the projects folder comes before it.
                parts.append("(?<![/.-])\(plain)/")
                if !root.isEmpty { parts.append("\(NSRegularExpression.escapedPattern(for: root))/\(plain)(?![\\w-])") }
                // It can be the client itself, or the company you work for.
                if purpose(of: name)?.isShared == true, !isGeneral(name) { addClient(name) }
            } else {
                // Also as Claude Code writes a path in its own folder's name.
                parts += ["\(plain)(?![\\w-])", "\(NSRegularExpression.escapedPattern(for: ClaudeNotes.folderName(for: name)))(?!\\w)"]
            }
            let word = last(name)
            guard !groups.contains(name), !ownNames.contains(word.lowercased()) else { continue }
            // `shop` is a word like any other. `shop-portal` isn't, and any name can be a client's.
            if !isGeneral(word), isClients(ProjectPlaces.mainFolder(of: name)) || isClients(map?.placement[name]?.areaID) {
                addClient(word)
            } else if word.contains(where: \.isLetter), word.contains(where: { !$0.isLetter }) || word.dropFirst().contains(where: \.isUppercase) {
                parts.append(NSRegularExpression.escapedPattern(for: word) + "(?![\\w-])")
            }
        }
        var patterns: [String] = []
        if !parts.isEmpty { patterns.append("(?<!\\w)(?:\(parts.joined(separator: "|")))") }
        if !clients.isEmpty { patterns.append("(?:(?<![\\p{L}\\d])|(?-i:(?<=\\p{Ll})(?=\\p{Lu})))(?:\(clients.joined(separator: "|")))(?-i:(?!\\p{Ll}))") }
        return patterns.isEmpty ? nil : try? NSRegularExpression(pattern: patterns.joined(separator: "|"), options: .caseInsensitive)
    }

    /// What folders are called that aren't named after a client, a company or a product.
    private static let generalWords: Set<String> = [
        "client", "clients", "customer", "customers", "job", "jobs", "gig", "gigs", "work", "project", "projects", "contract", "contracts", "freelance", "freelancing", "consulting", "agency",
        "external", "shared", "team", "teams", "other", "office", "company", "business", "employer", "corp", "day", "my", "our", "the", "old", "new", "archive", "archived", "misc", "repos", "code", "dev",
        "app", "apps", "api", "apis", "web", "website", "websites", "site", "sites", "landing", "page", "pages", "docs", "documentation", "server", "servers", "backend", "frontend", "admin", "dashboard",
        "infra", "infrastructure", "deploy", "ops", "scripts", "script", "design", "mobile", "ios", "android", "desktop", "data", "database", "tools", "tool", "test", "tests", "demo", "prototype",
        "common", "core", "ui", "lib", "libs", "service", "services",
    ]

    /// Whether a note names a project or a main folder of another graph, as "Duplicate of work/shop" does.
    private func givesAway(_ note: String, from graph: String) -> Bool {
        names.contains { other, names in
            other != graph && names.contains { name in
                // A main folder's name is an ordinary word until a slash follows it.
                let end = groups.contains(name) ? "/" : "(?![\\w-])"
                return note.range(of: "(?<![\\w/.-])" + NSRegularExpression.escapedPattern(for: name) + end, options: [.regularExpression, .caseInsensitive]) != nil
            }
        }
    }
}

/// A `PathGlob`'s parts, to tell which project it's about.
private struct PathPattern {
    /// The folders it starts with, or nil when it can match anywhere.
    let start: String?
    /// The names in it that say something, and the ones of those that can give away whose it is: not a
    /// folder a tool makes, such as `dist`, nor a kind of file, such as `*.snap` or `*.min.js`.
    let names: [PathGlob], telling: [PathGlob]

    init(_ pattern: String) {
        let parts = (pattern.contains("/") ? pattern : "**/" + pattern).split(separator: "/").map(String.init)
        let fixed = parts.prefix { !$0.contains("*") }
        start = fixed.isEmpty ? nil : fixed.joined(separator: "/")
        let said = parts.filter { part in !part.allSatisfy { $0 == "*" } }
        names = said.map { PathGlob("/" + $0) }
        telling = said.filter { !StackScan.skippedFolders.contains($0) && $0.wholeMatch(of: /\*\.((min|d|gen|generated|g|pb|test|spec)\.)?\w+/) == nil }.map { PathGlob("/" + $0) }
    }
}

extension CurationEntry {
    /// A decision as a person would say it.
    var inWords: String {
        func named(_ fallback: String?) -> String { "\"\(OldItem(path: "", label: note.flatMap { $0.isEmpty ? nil : $0 } ?? fallback ?? "").name)\"" }
        switch op {
        case Op.hidePath: return "Hide \(glob ?? "")"
        case Op.hideNode: return "Hide \(named(node))"
        case Op.rejectEdge: return "Reject the link \(named("\(source ?? "") to \(target ?? "")"))"
        case Op.keep: return "Keep \(named(finding))"
        default: return "A decision from a newer Graphitree"
        }
    }
}

extension GraphPlans {
    /// Saves a change to the graphs that are saved.
    static func change(in folder: URL, _ edit: ([GraphPlan]?) -> [GraphPlan]) throws {
        try save(edit(load(from: folder)), to: folder)
    }

    /// The saved graphs with the backups shown in Back Up. What's in each stays as it was: a graph
    /// whose folders aren't on this Mac now isn't shown, and a new folder is shown in the first
    /// graph though nobody has put it there.
    static func updating(_ saved: [GraphPlan]?, with shown: [GraphPlan]) -> [GraphPlan] {
        guard let saved, !saved.isEmpty else { return shown }
        let ticked = Set(shown.flatMap(\.backup.notesFrom))
        return ownTicks(saved.map { old in
            var new = old
            if let backup = shown.first(where: { $0.id == old.id })?.backup { new.backup = backup } else { new.backup.notesFrom.removeAll(where: ticked.contains) }
            return new
        } + shown.filter { new in !saved.contains { $0.id == new.id } })
    }

    /// With only the ticks for notes of folders that are in the graph, so that one that leaves and comes
    /// back isn't ticked. With one graph, every folder is in it.
    private static func ownTicks(_ graphs: [GraphPlan]) -> [GraphPlan] {
        guard graphs.count > 1 else { return graphs }
        return graphs.map { graph in
            var graph = graph
            graph.backup.notesFrom.removeAll { $0 != NotesBackup.general && !graph.areaIDs.contains($0) }
            return graph
        }
    }

    /// Puts main folders in a graph, so that what's decided about them goes in its backup.
    static func placing(_ folders: [String], in graphID: String, _ saved: [GraphPlan]) -> [GraphPlan] {
        ownTicks(saved.map { graph in
            var graph = graph
            graph.areaIDs.removeAll(where: folders.contains)
            if graph.id == graphID { graph.areaIDs += folders }
            return graph
        })
    }

    /// The graphs to save after a change in Arrange, where `shown` is what it opened with. Each main
    /// folder that was moved is where it was put, and every other one is where it was saved: a folder that
    /// isn't on this Mac now or is switched off, and one that's only shown somewhere. A new folder that's
    /// still where it was shown stays in none, until the person says where it belongs. `gone` is the areas
    /// that were removed, and `joined` is for when all graphs were made one.
    static func saving(_ draft: [GraphPlan], shown: [GraphPlan], saved: [GraphPlan]?, gone: Set<String> = [], joined: Bool = false) -> [GraphPlan] {
        // With one graph, there's nowhere else for a folder to go.
        guard let saved, saved.count > 1 else { return ownTicks(draft) }
        func graph(_ folder: String, in graphs: [GraphPlan]) -> String? { graphs.first { $0.areaIDs.contains(folder) }?.id }
        var result = draft
        if joined {
            result[0].areaIDs += saved.flatMap(\.areaIDs).filter { graph($0, in: draft) == nil && !gone.contains($0) }
            return result
        }
        for index in result.indices {
            let id = result[index].id, folders = result[index].areaIDs
            result[index].areaIDs = folders.filter { graph($0, in: shown) != id || graph($0, in: saved) == id }
            // A new one that's all that's left in a graph you took the others out of is what that graph is now.
            if result[index].areaIDs.isEmpty, shown.first(where: { $0.id == id })?.areaIDs.contains(where: { graph($0, in: saved) == id && ![id, nil].contains(graph($0, in: draft)) }) == true {
                result[index].areaIDs = folders.filter { graph($0, in: saved) == nil }
            }
        }
        for old in saved {
            let rest = old.areaIDs.filter { graph($0, in: result) == nil && !gone.contains($0) }
            guard !rest.isEmpty else { continue }
            if let index = result.firstIndex(where: { $0.id == old.id }) {
                result[index].areaIDs += rest
            } else {
                var graph = old
                graph.areaIDs = rest
                graph.isHome = false
                result.append(graph)
            }
        }
        // What looks different only because some aren't shown isn't a change: which one is home, the name
        // a graph gets when it's the only one, and the order.
        func home(_ graphs: [GraphPlan]) -> String? { graphs.first(where: \.isHome)?.id }
        let keepsHome = home(draft) == home(shown) && result.contains { $0.id == home(saved) }
        for index in result.indices {
            if keepsHome { result[index].isHome = result[index].id == home(saved) }
            guard result.count > 1, result[index].name == defaultName, let old = saved.first(where: { $0.id == result[index].id }) else { continue }
            result[index].name = old.name
        }
        // Two graphs that became one hold more than what was ticked for, and what named the other one's
        // projects would go in.
        for old in saved where result.first(where: { $0.id == old.id })?.areaIDs.isEmpty != false {
            for index in result.indices where !Set(result[index].areaIDs).isDisjoint(with: old.areaIDs) { result[index].backup.notesFrom = [] }
        }
        return ownTicks(uniquelyNamed(saved.compactMap { old in result.first { $0.id == old.id } } + result.filter { new in !saved.contains { $0.id == new.id } }))
    }

    /// The graphs of a file from before 0.12 with every main folder in them. It listed only the first of
    /// the folders with one area name, and the others were in the same graph. One with the area name of
    /// folders in several graphs is in none. Folders that are switched off aren't in an area, so their
    /// labels say nothing. `only` is for a single new folder.
    static func byName(_ graphs: [GraphPlan], _ labels: [FolderLabel], only: String? = nil) -> [GraphPlan] {
        let placed = Set(graphs.flatMap(\.areaIDs)), labels = labels.filter(\.isIncluded)
        var result = graphs
        for label in labels where !placed.contains(label.path) && (only == nil || label.path == only) {
            let same = labels.filter { $0.areaName.lowercased() == label.areaName.lowercased() }.map(\.path)
            let having = result.indices.filter { index in result[index].areaIDs.contains(where: same.contains) }
            if having.count == 1 { result[having[0]].areaIDs.append(label.path) }
        }
        return result
    }
}

// MARK: - Running a backup

/// Where each backup's own repo lives, and what happened last time.
enum BackupStore {
    static var folder: URL { AppSupport.root.appendingPathComponent("\(AppSupport.folderName)/Backups", isDirectory: true) }

    static func mirror(for plan: BackupPlan, graph: GraphPlan, in folder: URL = folder) -> URL {
        let name = plan.destination == .github ? "\(plan.login ?? "github")-\(plan.repo)" : "local-\(graph.slug)"
        return folder.appendingPathComponent(GraphPlan.slug(name), isDirectory: true)
    }

    static func remote(for plan: BackupPlan) -> String? {
        guard plan.destination == .github, let login = plan.login, !plan.repo.isEmpty else { return nil }
        return "https://github.com/\(login)/\(plan.repo).git"
    }

    struct Record: Codable, Hashable, Sendable {
        var lastAttempt: Date?
        var lastSuccess: Date?
        var lastCommit: String?
        var lastError: String?
        var target: String?
        /// The mark of the decisions in the last successful backup. Records from before 0.12 have none.
        var decisions: String?
        /// "app" or "background", for the status line.
        var ranFrom: String?
    }

    static func stateURL(in folder: URL = folder) -> URL { folder.appendingPathComponent("backup-state.json") }

    static func records(in folder: URL = folder) -> [String: Record] {
        guard let data = try? Data(contentsOf: stateURL(in: folder)) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: Record].self, from: data)) ?? [:]
    }

    static func save(_ record: Record, for graphID: String, in folder: URL = folder) {
        var all = records(in: folder)
        all[graphID] = record
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? encoder.encode(all).write(to: stateURL(in: folder), options: .atomic)
    }

    /// Notes a failure from before there was anything to back up, so that Back Up shows it, and it
    /// isn't tried again right away.
    static func save(_ failure: Error, for graphID: String, ranFrom: String, in folder: URL = folder) {
        var record = records(in: folder)[graphID] ?? Record()
        (record.lastAttempt, record.lastError, record.ranFrom) = (.now, failure.localizedDescription, ranFrom)
        save(record, for: graphID, in: folder)
    }

    /// One backup at a time, between Graphitree and its command line.
    static func withLock<T>(in folder: URL = folder, _ work: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let descriptor = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else { throw PlaybookError(message: "Couldn't open the backup lock.") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw BackupBusy() }
        defer { flock(descriptor, LOCK_UN) }
        return try work()
    }
}

/// Another backup holds the lock: Graphitree's own, or its command line run by the background job.
struct BackupBusy: LocalizedError {
    var errorDescription: String? { "Another backup is running. Try again when it's done." }
}

struct BackupOutcome: Sendable {
    let commit: String?
    let pushed: Bool
    let message: String
}

enum BackupRunner {
    /// Copies a built backup into its repo, commits as `identity` and pushes. What an older backup
    /// had and this one doesn't comes out in the same commit, and stays in the repo's history.
    /// `remote` overrides the GitHub URL (the checks use a local repo).
    static func run(
        bundle: BackupBundle,
        graph: GraphPlan,
        identity: GitIdentity?,
        message: String,
        store: URL = BackupStore.folder,
        remote overrideRemote: String? = nil,
        createRepo: Bool = true,
        look: BackupRemote.Look? = nil,
        ranFrom: String = "app",
        log: (String) -> Void = { _ in }
    ) throws -> BackupOutcome {
        let plan = graph.backup
        guard plan.destination != .none else { throw PlaybookError(message: "\(graph.name) isn't set to be backed up.") }
        let remote = overrideRemote ?? BackupStore.remote(for: plan)
        if plan.destination == .github, remote == nil { throw PlaybookError(message: "Pick an account and a repo name for \(graph.name) first.") }
        return try BackupStore.withLock(in: store) {
            var record = BackupStore.records(in: store)[graph.id] ?? BackupStore.Record()
            record.lastAttempt = .now
            record.target = remote ?? "this Mac"
            record.ranFrom = ranFrom
            do {
                let outcome = try perform()
                record.lastSuccess = .now
                record.lastCommit = outcome.commit ?? record.lastCommit
                record.lastError = nil
                record.decisions = bundle.fingerprint
                BackupStore.save(record, for: graph.id, in: store)
                return outcome
            } catch {
                record.lastError = error.localizedDescription
                BackupStore.save(record, for: graph.id, in: store)
                throw error
            }
        }

        func perform() throws -> BackupOutcome {
            if plan.destination == .github, let login = plan.login, let remote, try !BackupRemote.isThereAndPrivate(remote, as: login, look: look) {
                guard createRepo else { throw PlaybookError(message: "\(login)/\(plan.repo) isn't on GitHub any more, so nothing was backed up. Back up from Graphitree's window to make it again.") }
                try BackupRemote.create(login: login, repo: plan.repo, graphName: graph.name)
                log("Created the private repo \(login)/\(plan.repo)")
            }
            let mirror = try GitMirror(directory: BackupStore.mirror(for: plan, graph: graph, in: store), remote: remote, login: plan.login)
            let madeNow = try mirror.prepare()
            try mirror.catchUp()
            try mirror.stopAtOthersFiles(madeNow: madeNow) { files, commit in BackupContents.others(files) { mirror.text(of: $0, at: commit) } }
            try mirror.replaceContents(with: bundle.files)
            log("Wrote \(bundle.files.count.formatted()) files (\(ByteCountFormatter.string(fromByteCount: Int64(bundle.savedBytes), countStyle: .file)))")
            let commit = try mirror.commit(message: message, identity: identity)
            if let commit {
                log("Committed \(commit.prefix(7))" + (identity.map { " as \($0.display)" } ?? ""))
            } else {
                log("Nothing changed since the last backup")
            }
            let waiting = try mirror.unpushed()
            if waiting > 0 {
                try mirror.push()
                log("Pushed to \(remote ?? "")")
            }
            let summary = commit == nil && waiting == 0 ? "\(graph.name) was already backed up." : (remote == nil ? "\(graph.name) is committed on this Mac." : "\(graph.name) is backed up.")
            return BackupOutcome(commit: commit, pushed: waiting > 0, message: summary)
        }
    }
}

/// Asking GitHub about a backup repo, as the account that owns it.
enum BackupRemote {
    /// Who can see a repo, or that there isn't one by that name. `onlyOwner` takes in the people the
    /// owner invited to it.
    enum Visibility: Equatable, Sendable { case missing, onlyOwner, everyone }

    /// Who can see the repo at an address. The checks answer for GitHub.
    typealias Look = (_ remote: String) throws -> Visibility

    /// Asked before every push, because a repo can be made public at any time. False when there's no
    /// repo there, and an error when anyone but its owner can see it or GitHub can't say. Only one on
    /// this Mac, as in the checks, needs no asking.
    static func isThereAndPrivate(_ remote: String, as account: String, look: Look?) throws -> Bool {
        if look == nil, remote.hasPrefix("/") { return true }
        switch try look?(remote) ?? Self.look(at: remote, as: account) {
        case .onlyOwner: return true
        case .missing: return false
        case .everyone: throw PlaybookError(message: "\(remote) is public, so nothing was pushed: a backup names your projects and holds your notes. Make the repo private on GitHub, or pick another name.")
        }
    }

    static func look(at remote: String, as account: String) throws -> Visibility {
        guard let repo = repo(at: remote) else { throw PlaybookError(message: "\(remote) isn't a GitHub address, so whether it's private can't be checked. Nothing was pushed.") }
        guard let gh = PlaybookBackup.gh() else { throw PlaybookError(message: "The GitHub command (gh) isn't installed. Install it from cli.github.com and sign in.") }
        let token = try PlaybookBackup.token(for: account)
        let result = try ProcessRunner.run(gh, ["api", "repos/\(repo.login)/\(repo.name)", "--jq", "\"\\(.visibility) \\(.owner.login)\""], environment: ["GH_TOKEN": token], timeout: 30)
        if result.status == 0 { return try visibility(result.output, of: repo.login, name: repo.name) }
        let text = result.errors + result.output
        if text.contains("404") || text.contains("Not Found") { return .missing }
        throw PlaybookError(message: "Couldn't ask GitHub about \(repo.login)/\(repo.name): \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
    }

    /// GitHub's words for who sees a repo and whose it is, such as "private jane". Only a plain
    /// "private" counts as that. GitHub also answers for a repo that has moved, and an
    /// organization's members may see theirs, so one with another owner is an error.
    static func visibility(_ answer: String, of login: String, name: String) throws -> Visibility {
        let words = answer.split(whereSeparator: \.isWhitespace)
        guard words.first == "private" else { return .everyone }
        guard words.count == 2, words[1].lowercased() == login.lowercased() else {
            throw PlaybookError(message: "\(login)/\(name) belongs to \(words.count == 2 ? String(words[1]) : "someone else") now, so others may see it. Nothing was pushed. Pick another repo name.")
        }
        return .onlyOwner
    }

    /// The account and name in an address Graphitree writes, `https://github.com/<account>/<name>.git`.
    static func repo(at remote: String) -> (login: String, name: String)? {
        let start = "https://github.com/"
        guard remote.hasPrefix(start) else { return nil }
        let parts = remote.dropFirst(start.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty else { return nil }
        let name = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : parts[1]
        return name.isEmpty ? nil : (parts[0], name)
    }

    /// Whether the repo holds files that aren't a backup's. Nil when GitHub can't say.
    static func holdsOthersFiles(login: String, repo: String) -> Bool? {
        guard let gh = PlaybookBackup.gh(), let token = try? PlaybookBackup.token(for: login) else { return nil }
        var isUnanswered = false
        /// What's at a path, or nil when nothing is.
        func read(_ path: String, _ options: [String]) -> String? {
            let result = try? ProcessRunner.run(gh, ["api", "repos/\(login)/\(repo)/contents\(path)"] + options, environment: ["GH_TOKEN": token], timeout: 30)
            if let result, result.status == 0 { return result.output }
            // An empty repo gives a 404 as well.
            if result.map({ ($0.errors + $0.output).contains("404") }) != true { isUnanswered = true }
            return nil
        }
        guard let names = read("", ["--jq", ".[].name"])?.split(separator: "\n").map(String.init) else { return isUnanswered ? nil : false }
        let others = BackupContents.others(names) { read("/" + $0, ["-H", "Accept: application/vnd.github.raw+json"]) }
        return isUnanswered ? nil : !others.isEmpty
    }

    static func create(login: String, repo: String, graphName: String) throws {
        guard let gh = PlaybookBackup.gh() else { throw PlaybookError(message: "The GitHub command (gh) isn't installed.") }
        let token = try PlaybookBackup.token(for: login)
        let result = try ProcessRunner.run(gh, ["repo", "create", "\(login)/\(repo)", "--private", "--description", "\(graphName), backed up by Graphitree"], environment: ["GH_TOKEN": token], timeout: 60)
        guard result.status == 0 else {
            let message = result.errors.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PlaybookError(message: message.isEmpty ? "gh couldn't create \(login)/\(repo)." : message)
        }
    }
}

// MARK: - Warnings

/// Facts about a backup worth acting on. Nothing here guesses who owns code from folder names:
/// accounts come from the owner's git rules.
struct BackupWarning: Identifiable, Hashable, Sendable {
    enum Action: Hashable, Sendable {
        case splitByAccount
        case useLogin(String)
        case newRepo(String)
        /// Say that these main folders belong in the graph they're shown in.
        case place([String])
        case dismiss(String)
    }

    struct Button: Hashable, Sendable {
        let action: Action
        let title: String
    }

    let id: String
    let title: String
    let detail: String
    let buttons: [Button]
}

enum BackupWarnings {
    /// `newFolders` are the ones `DecisionOwners` finds. `visibility` and `holdsOthersFiles`
    /// are what GitHub says about the chosen repo, once it's been asked.
    static func warnings(graph: GraphPlan, arrangement: Arrangement, accounts: GitAccounts, root: String, newFolders: [String], visibility: BackupRemote.Visibility? = nil, holdsOthersFiles: Bool = false, dismissed: Set<String>) -> [BackupWarning] {
        let plan = graph.backup
        var result: [BackupWarning] = []
        if !newFolders.isEmpty {
            let isOne = newFolders.count == 1
            result.append(BackupWarning(
                id: "new-" + graph.id,
                title: "\(newFolders.joined(separator: ", ")) \(isOne ? "isn't" : "aren't") in a graph yet",
                detail: "\(isOne ? "It's" : "They're") only shown here. Until you say where \(isOne ? "it belongs" : "they belong"), what you decide about \(isOne ? "it" : "them") is in no backup. To pick another graph, press Change.",
                buttons: [BackupWarning.Button(action: .place(newFolders), title: "Keep in \(graph.name)")]
            ))
        }
        let byLogin = loginsByFolder(graph: graph, arrangement: arrangement, accounts: accounts, root: root)
        if plan.destination == .github {
            let logins = byLogin.keys.sorted()
            if logins.count > 1, !dismissed.contains("mix-" + graph.id) {
                let lines = logins.map { login in "\(byLogin[login]!.folders.joined(separator: ", ")) → \(login) (\(byLogin[login]!.count) project\(byLogin[login]!.count == 1 ? "" : "s"))" }
                result.append(BackupWarning(
                    id: "mix-" + graph.id,
                    title: "Your git rules send these folders to different accounts",
                    detail: lines.joined(separator: " and ") + ". A backup goes to one account, so as set, all of it goes to \(plan.login ?? "the account you pick").",
                    buttons: [BackupWarning.Button(action: .splitByAccount, title: "Split by Account"), BackupWarning.Button(action: .dismiss("mix-" + graph.id), title: "Keep Them Together")]
                ))
            } else if logins.count == 1, let only = logins.first, let chosen = plan.login, chosen != only {
                result.append(BackupWarning(
                    id: "follow-" + graph.id,
                    title: "Your git rules send \(byLogin[only]!.folders.joined(separator: ", ")) to \(only)",
                    detail: "This backup goes to \(chosen) instead.",
                    buttons: [BackupWarning.Button(action: .useLogin(only), title: "Use \(only)")]
                ))
            }
        }
        if plan.destination == .github, visibility == .everyone || holdsOthersFiles {
            let fresh = GraphPlan.suggestedRepo(for: graph.name)
            // Neither can be waved through: the backup itself stops at both.
            result.append(BackupWarning(
                id: "repo-" + graph.id,
                title: visibility == .everyone ? "\(plan.repo) is public" : "\(plan.repo) already holds other files",
                detail: visibility == .everyone
                    ? "Anyone could read this backup, so it won't be pushed there. Make the repo private on GitHub, or pick another name."
                    : "A backup replaces everything in its repo, so it won't be pushed there. Pick a name that isn't used yet.",
                buttons: fresh == plan.repo ? [] : [BackupWarning.Button(action: .newRepo(fresh), title: "Start \(fresh)")]
            ))
        }
        return result
    }

    /// Which login the git rules give each of this graph's projects, with the rule folders behind it.
    static func loginsByFolder(graph: GraphPlan, arrangement: Arrangement, accounts: GitAccounts, root: String) -> [String: (folders: [String], count: Int)] {
        var result: [String: (folders: Set<String>, count: Int)] = [:]
        for project in arrangement.projects(inGraph: graph.id) {
            let path = (root as NSString).appendingPathComponent(project.path)
            guard let login = accounts.login(for: path) else { continue }
            let folder = accounts.rules.rule(for: path).map { describe($0.folder, root: root) } ?? "everything else"
            result[login, default: ([], 0)].folders.insert(folder)
            result[login, default: ([], 0)].count += 1
        }
        return result.mapValues { (folders: $0.folders.sorted(), count: $0.count) }
    }

    /// `personal/` for a rule folder under the root, or the folder with `~` for one outside it.
    static func describe(_ folder: String, root: String) -> String {
        let base = root.hasSuffix("/") ? root : root + "/"
        if folder.hasPrefix(base) { return String(folder.dropFirst(base.count)) }
        return AgentGuide.abbreviate(folder)
    }

    /// The login most of a graph's projects go to by the git rules, to suggest for a new backup.
    static func suggestedLogin(graph: GraphPlan, arrangement: Arrangement, accounts: GitAccounts, root: String) -> String? {
        loginsByFolder(graph: graph, arrangement: arrangement, accounts: accounts, root: root).max { $0.value.count < $1.value.count }?.key
    }
}

enum BackupMessages {
    /// "Back up Personal: 12 decisions, 17 Dec 2026".
    static func defaultMessage(graph: GraphPlan, decisions: Int, now: Date = .now) -> String {
        "Back up \(graph.name): \(counted(decisions, "decision")), \(now.formatted(date: .abbreviated, time: .omitted))"
    }

    /// "2 notes stay on this Mac".
    static func notesLeftOut(_ count: Int) -> String { "\(counted(count, "note")) \(count == 1 ? "stays" : "stay") on this Mac: Back Up says why" }

    /// "1 decision is in no backup".
    static func untold(_ count: Int) -> String { "\(counted(count, "decision")) \(count == 1 ? "is" : "are") in no backup" }
}

/// What a backup would change in its repo, compared with the copy from the last backup. A folder
/// of many files, like the `graph/` older backups had, is one line.
enum BackupDiff {
    /// What to say before the backup that takes the graph out of an older one.
    static func note(_ lines: [Line]) -> String? {
        guard lines.contains(where: { $0.status == "D" && $0.path == "graph/" }) else { return nil }
        return "Backups used to hold the graph as well. It's made from your projects now, so an ordinary commit takes those files out. The repo's history keeps them."
    }

    struct Line: Hashable, Identifiable, Sendable {
        /// "A" added, "M" changed, "D" removed.
        let status: String
        let path: String
        let detail: String
        var id: String { status + path }
    }

    static func lines(bundle: BackupBundle, mirror: URL) -> [Line] {
        let fileManager = FileManager.default
        var existing: [String: URL] = [:]
        if fileManager.fileExists(atPath: mirror.appendingPathComponent(".git").path),
           let enumerator = fileManager.enumerator(at: mirror, includingPropertiesForKeys: [.isRegularFileKey]) {
            let base = mirror.standardizedFileURL.path + "/"
            for case let url as URL in enumerator {
                let path = String(url.standardizedFileURL.path.dropFirst(base.count))
                if path == ".git" || path.hasPrefix(".git/") { enumerator.skipDescendants(); continue }
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { existing[path] = url }
            }
        }
        func group(_ path: String) -> String {
            for folder in ["graph/", "cache/semantic/"] where path.hasPrefix(folder) { return folder }
            let parts = path.split(separator: "/")
            return parts.count > 2 && parts[0] == NotesPlaces.folderName ? "\(parts[0])/\(parts[1])/" : path
        }
        var counts: [String: (added: Int, changed: Int, removed: Int, bytes: Int)] = [:]
        for (path, data) in bundle.files {
            var entry = counts[group(path)] ?? (0, 0, 0, 0)
            entry.bytes += data.count
            if let url = existing[path] {
                if (try? Data(contentsOf: url)) != data { entry.changed += 1 }
            } else {
                entry.added += 1
            }
            counts[group(path)] = entry
        }
        for path in existing.keys where bundle.files[path] == nil {
            counts[group(path), default: (0, 0, 0, 0)].removed += 1
        }
        let size = { (bytes: Int) in ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }
        return counts.sorted { $0.key < $1.key }.compactMap { path, entry in
            guard entry.added + entry.changed + entry.removed > 0 else { return nil }
            // A project's notes can come and go at once.
            if path.hasPrefix(NotesPlaces.folderName + "/"), path.hasSuffix("/"), entry.added + entry.changed > 0 {
                let parts = [(entry.added, "new"), (entry.changed, "changed"), (entry.removed, "no longer saved")].filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
                return Line(status: entry.added > 0 ? "A" : "M", path: path, detail: parts.joined(separator: ", ") + " · " + size(entry.bytes))
            }
            if entry.removed > 0 {
                let files = path.hasSuffix("/") ? counted(entry.removed, "file") + ", no" : "No"
                return Line(status: "D", path: path, detail: files + " longer saved. The repo's history keeps \(entry.removed == 1 ? "it" : "them").")
            }
            return Line(status: entry.added > 0 ? "A" : "M", path: path, detail: size(entry.bytes))
        }
    }
}
