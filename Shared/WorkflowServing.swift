import Foundation

// Serving the workflow and its skills to repos without copying skill files in. This is the live
// layer beside the seeds: seeds are written once and the repo owns them; served skills stay
// Graphitree's and change everywhere when the Playbook changes.
//
// - Graphitree writes the skills the workflow's stations use into one folder per graph,
//   `graphitree-data/served/skills/<name>/`, from the Playbook.
// - A served repo gets links to that folder for the stations its own skills leave empty:
//   `.agents/skills/<name>` for every tool, and `.claude/skills/<name>` for Claude Code, which
//   doesn't read `.agents/skills` yet. Both are listed in `.git/info/exclude`, so git never sees them.
// - A notice is written into the repo's agent file once, pointing at `graphitree workflow` and the
//   MCP tool `get_workflow`, which always answer with the workflow as it is now.

enum WorkflowServing {
    static let recordName = "workflow-serving.json"
    /// Inside Graphitree's folder.
    static let storeFolder = "served/skills"
    static let excludeHeader = "# Linked by Graphitree's workflow, so they stay out of git"

    // MARK: The record

    /// What Graphitree did in one served repo.
    struct Repo: Codable, Equatable, Sendable {
        var servedAt: Date
        /// The repo's own skills that cover a station: skill name to station id.
        var covers: [String: String] = [:]
        /// Links made, relative to the repo.
        var links: [String] = []
        /// The file the notice went into, relative to the repo, or nil when one was there already.
        var notice: String?
        /// Graphitree made the notice's file, so it can take it away again.
        var madeNoticeFile = false
        /// Lines added to `.git/info/exclude`.
        var excluded: [String] = []
        /// The repo's path under the root, such as `personal/kiln`, and the id of the purpose skills
        /// go by, so the links can be kept current without asking whose it is again.
        var project: String?
        var skillPurpose: String?
        /// Whether this repo runs as a team, when it differs from the workflow: nil follows it.
        var team: Bool?
        /// When the person said the repo is set up, or needs no setup session. Nil leaves it to what
        /// its agent file says (`WorkflowSetup.state`).
        var setUpAt: Date?

        var purpose: FolderPurpose? { skillPurpose.flatMap { id in FolderPurpose.defaults.first { $0.id == id } } }
    }

    struct Book: Codable, Equatable, Sendable {
        var version = 1
        /// By the repo's full path.
        var repos: [String: Repo] = [:]

        init() {}

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            version = (try? values.decodeIfPresent(Int.self, forKey: .version)) ?? 1
            repos = try values.decodeIfPresent([String: Repo].self, forKey: .repos) ?? [:]
        }

        /// The served repo `path` is in, if any, with its key.
        func repo(containing path: String) -> (path: String, repo: Repo)? {
            let here = WorkflowServing.standard(path)
            let found = repos.filter { here == $0.key || here.hasPrefix($0.key + "/") }.max { $0.key.count < $1.key.count }
            if let found { return (found.key, found.value) }
            // A worktree outside the repo's folder follows the repo it belongs to.
            guard let main = WorkflowServing.mainCheckout(of: here), let record = repos[main] else { return nil }
            return (main, record)
        }
    }

    static func load(from outDirectory: URL) -> Book {
        (try? read(Data(contentsOf: outDirectory.appendingPathComponent(recordName)))) ?? Book()
    }

    private static func read(_ data: Data) throws -> Book {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Book.self, from: data)
    }

    static func stopIfUnreadable(in outDirectory: URL) throws {
        try DataFolder.stopIfUnreadable(recordName, in: outDirectory, read: read)
    }

    static func save(_ book: Book, to outDirectory: URL) throws {
        try stopIfUnreadable(in: outDirectory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(book).write(to: outDirectory.appendingPathComponent(recordName), options: .atomic)
    }

    /// What to say when the record is there and can't be read, so that it lists no repos.
    static func unreadable(in outDirectory: URL) -> String? {
        do { try stopIfUnreadable(in: outDirectory) } catch { return "Graphitree can't tell which repos are served. \(error.localizedDescription)" }
        return nil
    }

    /// The main checkout of the git worktree `path` is in, read from the worktree's `.git` file, or
    /// nil when it isn't in one.
    static func mainCheckout(of path: String) -> String? {
        var folder = URL(fileURLWithPath: path).standardizedFileURL
        while folder.path != "/" {
            let git = folder.appendingPathComponent(".git")
            if let text = try? String(contentsOf: git, encoding: .utf8) {
                // `gitdir: /repo/.git/worktrees/name`. A submodule's says `.git/modules/…` instead.
                guard let range = text.range(of: "/.git/worktrees/"), text.hasPrefix("gitdir: ") else { return nil }
                return standard(String(text[text.index(text.startIndex, offsetBy: 8)..<range.lowerBound]))
            }
            if FileManager.default.fileExists(atPath: git.path) { return nil }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    static func standard(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    // MARK: The store

    static func storeURL(_ outDirectory: URL) -> URL {
        outDirectory.appendingPathComponent(storeFolder, isDirectory: true)
    }

    /// Where the workflow uses a skill.
    enum Use: Equatable, Hashable, Sendable {
        case always
        case lead
        case station(String)

        /// To follow the skill's name, such as "at Shape".
        func words(in workflow: Workflow) -> String {
            switch self {
            case .always: return "for all work"
            case .lead: return "for the lead"
            case .station(let id): return "at \(workflow.name(of: id))"
            }
        }
    }

    /// Every skill the workflow names, once each, with where it's used first: for all work, then
    /// each station in line order, then the lead's. The lead's is served whether or not the
    /// workflow runs as a team now, so switching doesn't change a repo's links.
    static func uses(_ workflow: Workflow) -> [(skill: String, use: Use)] {
        var seen = Set<String>()
        let all = workflow.always.map { ($0, Use.always) }
            + workflow.stations.flatMap { station in station.skills.map { ($0, Use.station(station.id)) } }
            + [workflow.team.leadSkill].compactMap { $0 }.map { ($0, Use.lead) }
        return all.filter { seen.insert($0.0).inserted }.map { (skill: $0.0, use: $0.1) }
    }

    /// The Playbook skills the workflow uses that are ready to serve.
    static func servable(_ workflow: Workflow, playbook: Playbook) -> [PlaybookSkill] {
        let byName = Dictionary(playbook.skills.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        return uses(workflow).compactMap { byName[$0.skill] }.filter(\.isReady)
    }

    /// Writes every servable skill into the store, and takes away the folders of skills that are
    /// no longer served. Only folders inside the store are touched.
    static func writeStore(workflow: Workflow, playbook: Playbook, outDirectory: URL) throws {
        // Every way of serving starts here, and none can record what it did over a file it can't read.
        try stopIfUnreadable(in: outDirectory)
        let store = storeURL(outDirectory)
        let manager = FileManager.default
        // What isn't served any more is deleted here, so this has to be Graphitree's own folder.
        for folder in [store.deletingLastPathComponent(), store] where isLink(folder.path) {
            throw PlaybookError(message: "\(AgentGuide.abbreviate(folder.path)) is a link to another folder, so no skills were written. Take the link away, and Graphitree makes the folder again.")
        }
        try manager.createDirectory(at: store, withIntermediateDirectories: true)
        let skills = servable(workflow, playbook: playbook)
        for skill in skills {
            let folder = store.appendingPathComponent(skill.name, isDirectory: true)
            // Written fresh each time, so a file the skill no longer has goes too.
            let fresh = store.appendingPathComponent(".\(skill.name)-\(UUID().uuidString)", isDirectory: true)
            try manager.createDirectory(at: fresh, withIntermediateDirectories: true)
            try skill.skillText.write(to: fresh.appendingPathComponent(PlaybookSkill.fileName), atomically: true, encoding: .utf8)
            for file in skill.files where PlaybookSkill.isValidFilePath(file.path) {
                let url = fresh.appendingPathComponent(file.path)
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try file.text.write(to: url, atomically: true, encoding: .utf8)
            }
            if isLink(folder.path) { try manager.removeItem(at: folder) }
            if manager.fileExists(atPath: folder.path) {
                _ = try manager.replaceItemAt(folder, withItemAt: fresh)
            } else {
                try manager.moveItem(at: fresh, to: folder)
            }
        }
        let names = Set(skills.map(\.name))
        for name in (try? manager.contentsOfDirectory(atPath: store.path)) ?? [] where !names.contains(name) {
            try? manager.removeItem(at: store.appendingPathComponent(name))
        }
    }

    /// Rewrites the store from the saved playbook, once any repo is served, and keeps every served
    /// repo's links current.
    static func refreshStore(outDirectory: URL) {
        guard !load(from: outDirectory).repos.isEmpty else { return }
        let playbook = PlaybookFile.load(from: outDirectory)
        let workflow = playbook.workflow ?? .standard
        guard (try? writeStore(workflow: workflow, playbook: playbook, outDirectory: outDirectory)) != nil else { return }
        keepCurrent(workflow: workflow, playbook: playbook, outDirectory: outDirectory)
    }

    /// What saving a workflow would do in one served repo.
    struct Effect: Identifiable, Equatable, Sendable {
        /// The repo's full path.
        var path: String
        /// Its path under the root, such as `personal/kiln`.
        var project: String
        /// The links it gains and loses, and the skills whose text changes, in words. Empty when
        /// they stay as they are.
        var lines: [String]
        /// Its folder isn't there, so nothing is written for it.
        var isGone = false
        var id: String { path }
    }

    /// What saving this workflow would do in each served repo, by path. Nothing is written.
    /// With `saved`, the Playbook as it is, it also names the linked skills whose text would change.
    static func effects(of workflow: Workflow, playbook: Playbook, saved: Playbook? = nil, outDirectory: URL) -> [Effect] {
        func texts(_ book: Playbook) -> [String: String] { Dictionary(book.skills.map { ($0.name, SkillDiff.text(of: $0)) }, uniquingKeysWith: { first, _ in first }) }
        let before = saved.map(texts) ?? [:], after = saved == nil ? [:] : texts(playbook)
        return each(workflow, playbook: playbook, outDirectory: outDirectory) { _, record, plan in
            let linked = Set(record.links)
            let changed = plan.serve.filter { item in item.links.allSatisfy { linked.contains($0.path) } && before[item.skill] != after[item.skill] }.map(\.skill)
            return waiting(record, plan: plan) + (changed.isEmpty ? [] : ["New text: \(changed.joined(separator: ", "))"])
        }
    }

    /// What each served repo still lacks after a save, as it is on disk: links that couldn't be
    /// changed, broken ones, and ones git can see.
    static func leftToDo(_ workflow: Workflow, playbook: Playbook, outDirectory: URL) -> [Effect] {
        each(workflow, playbook: playbook, outDirectory: outDirectory) { path, record, plan in
            var lines = waiting(record, plan: plan)
            let wanted = Set(plan.links.map(\.path))
            let broken = broken(record, plan: plan, repo: path).filter(wanted.contains)
            if !broken.isEmpty { lines.append("Broken: \(broken.joined(separator: ", "))") }
            if !record.links.allSatisfy(record.excluded.contains) { lines.append("Its links couldn't be hidden from git, so keep them out of commits") }
            return lines
        }
    }

    private static func each(_ workflow: Workflow, playbook: Playbook, outDirectory: URL, lines: (String, Repo, Plan) -> [String]) -> [Effect] {
        let store = storeURL(outDirectory)
        return load(from: outDirectory).repos.sorted { $0.key < $1.key }.map { path, record in
            let project = record.project ?? (path as NSString).lastPathComponent
            guard isThere(path) else { return Effect(path: path, project: project, lines: [], isGone: true) }
            return Effect(path: path, project: project, lines: lines(path, record, nextPlan(record, repo: path, workflow: workflow, playbook: playbook, store: store)))
        }
    }

    /// What to tell the person after a save, from what's still left to do.
    static func savedSummary(_ left: [Effect]) -> String {
        let there = left.filter { !$0.isGone }
        let stuck = there.filter { !$0.lines.isEmpty }
        guard stuck.isEmpty else {
            let named = stuck.prefix(3).map { "\($0.project) (\($0.lines.joined(separator: ". ")))" }.joined(separator: ", ")
            return "Saved, but not every repo is up to date. Still to do: \(named)\(stuck.count > 3 ? " and \(stuck.count - 3) more" : "")."
        }
        return there.isEmpty ? "Saved." : there.count == 1 ? "Saved. \(there[0].project) is up to date." : "Saved. All \(there.count) repos are up to date."
    }

    /// A served repo's links as this workflow has them.
    private static func nextPlan(_ record: Repo, repo: String, workflow: Workflow, playbook: Playbook, store: URL) -> Plan {
        plan(workflow: workflow, playbook: playbook, repo: repo, project: record.project ?? "", purpose: record.purpose,
             own: ownSkills(in: repo, store: store), covers: record.covers, store: store)
    }

    /// Links each served repo to the skills its stations use now, and takes away links to skills
    /// they no longer use. Only links change: a notice the person took out stays out, and the
    /// station each repo's own skills cover stays as they set it. Returns problems by repo.
    @discardableResult
    static func keepCurrent(workflow: Workflow, playbook: Playbook, outDirectory: URL) -> [String: [String]] {
        let store = storeURL(outDirectory)
        var book = load(from: outDirectory)
        var problems: [String: [String]] = [:]
        var changed = false
        for (path, record) in book.repos.sorted(by: { $0.key < $1.key }) {
            guard FileManager.default.fileExists(atPath: path) else {
                problems[path] = ["It isn't there any more."]
                continue
            }
            var plan = nextPlan(record, repo: path, workflow: workflow, playbook: playbook, store: store)
            guard !waiting(record, plan: plan).isEmpty else { continue }
            plan.notice = .present(record.notice ?? Seeds.agentsFile)
            do {
                let outcome = try apply(plan, repo: path, covers: record.covers, previous: record)
                var updated = outcome.record
                updated.servedAt = record.servedAt
                updated.project = record.project
                updated.skillPurpose = record.skillPurpose
                book.repos[path] = updated
                changed = true
                if !outcome.problems.isEmpty { problems[path] = outcome.problems }
            } catch {
                problems[path] = [error.localizedDescription]
            }
        }
        if changed { try? save(book, to: outDirectory) }
        return problems
    }

    // MARK: A repo's own skills

    struct OwnSkill: Identifiable, Equatable, Sendable {
        let name: String
        let description: String
        /// Where it is, relative to the repo, such as `.claude/skills/release-notes`.
        let path: String
        var id: String { name }
    }

    /// The skills a repo has that Graphitree didn't link in, by name. A skill in two folders counts once.
    static func ownSkills(in repo: String, store: URL) -> [OwnSkill] {
        let storePath = realPath(store.path)
        var found: [OwnSkill] = []
        var names = Set<String>()
        for base in Seeds.foundSkillFolders {
            let folder = (repo as NSString).appendingPathComponent(base)
            for entry in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted() where !entry.hasPrefix(".") {
                let path = (folder as NSString).appendingPathComponent(entry)
                let resolved = realPath(path)
                guard resolved != storePath, !resolved.hasPrefix(storePath + "/"), !names.contains(entry),
                      let text = try? String(contentsOfFile: (path as NSString).appendingPathComponent(PlaybookSkill.fileName), encoding: .utf8) else { continue }
                names.insert(entry)
                let parsed = Seeds.parseSkill(text)
                found.append(OwnSkill(name: entry, description: parsed.description, path: base + "/" + entry))
            }
        }
        return found
    }

    static func realPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    // MARK: The plan

    struct Link: Equatable, Hashable, Sendable {
        /// Relative to the repo, such as `.agents/skills/release-notes`.
        var path: String
        /// What the link points at, as written into it.
        var target: String
    }

    struct Planned: Identifiable, Equatable, Sendable {
        var skill: String
        /// Where the workflow uses it first.
        var use: Use
        var links: [Link]
        var id: String { skill }
    }

    struct Skipped: Identifiable, Equatable, Sendable {
        var skill: String
        var reason: String
        var id: String { skill }
    }

    enum Notice: Equatable, Sendable {
        /// Added to the end of this file.
        case append(String)
        /// A new file. Where others share the repo it's kept out of git (`Plan.hidesNotice`).
        case create(String)
        /// This file has it already.
        case present(String)

        var file: String {
            switch self {
            case .append(let file), .create(let file), .present(let file): return file
            }
        }
    }

    struct Plan: Equatable, Sendable {
        var serve: [Planned] = []
        var skipped: [Skipped] = []
        var notice: Notice = .create(Seeds.agentsFile)
        /// Lines for `.git/info/exclude`, relative to the repo.
        var exclude: [String] = []
        /// A new file for the notice is kept out of git, so it isn't committed by accident where
        /// others would see it. In the person's own repo it shows as a change like any other.
        var hidesNotice = false

        var links: [Link] { serve.flatMap(\.links) }
    }

    /// What serving the workflow to a repo would do.
    /// - `project` and `purpose` decide which skills reach it, as for starters: `purpose` is nil
    ///   for a repo that pushes to someone else's account, so skills for personal repos stay out.
    /// - `covers` maps the repo's own skills to the stations they cover.
    /// - `isShared` keeps a new file for the notice out of git.
    static func plan(
        workflow: Workflow, playbook: Playbook, repo: String, project: String, purpose: FolderPurpose?,
        own: [OwnSkill], covers: [String: String], store: URL, isShared: Bool = false
    ) -> Plan {
        var plan = Plan()
        plan.hidesNotice = isShared
        let byName = Dictionary(playbook.skills.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let ownNames = Set(own.map(\.name)), folders = skillsFolders(in: repo)
        var coveredBy: [String: [String]] = [:]
        for (skill, station) in covers where ownNames.contains(skill) && workflow.station(station) != nil {
            coveredBy[station, default: []].append(skill)
        }
        for (name, use) in uses(workflow) {
            guard let skill = byName[name] else {
                plan.skipped.append(Skipped(skill: name, reason: "There's no skill with this name in Workflow › Skills."))
                continue
            }
            if skill.drafted {
                plan.skipped.append(Skipped(skill: name, reason: "It's a draft. Check it in Workflow › Skills first."))
                continue
            }
            if let problem = skill.problems.first {
                plan.skipped.append(Skipped(skill: name, reason: problem))
                continue
            }
            // The lead's skill reaches a repo even where the repo's own skill covers its station.
            if name != workflow.team.leadSkill, case .station(let id) = use, let mine = coveredBy[id] {
                plan.skipped.append(Skipped(skill: name, reason: "\(workflow.name(of: id)) is covered by this repo's own \(mine.sorted().joined(separator: ", "))."))
                continue
            }
            if ownNames.contains(name) {
                plan.skipped.append(Skipped(skill: name, reason: "This repo has its own skill with that name."))
                continue
            }
            if !skill.reaches(project, purpose: purpose) {
                let reason = skill.reach == .personal ? "It's for personal repos only." : "It's only for the repos it names."
                plan.skipped.append(Skipped(skill: name, reason: reason))
                continue
            }
            let target = store.appendingPathComponent(name).path, toShared = "../../\(Seeds.skillsFolder)/\(name)"
            var links: [Link] = folders.only.map { [Link(path: "\($0)/\(name)", target: target)] } ?? (skill.claudeOnly
                ? [Link(path: "\(Seeds.claudeSkillsFolder)/\(name)", target: target)]
                : [Link(path: "\(Seeds.skillsFolder)/\(name)", target: target),
                   Link(path: "\(Seeds.claudeSkillsFolder)/\(name)", target: toShared)])
            // A folder outside is someone's own, and other repos can share it. Without `.agents/skills` there's
            // nothing for Claude Code's link to point at. Without Claude Code's, other tools still get theirs.
            if let outside = folders.outside {
                links = outside == Seeds.skillsFolder ? [] : links.filter { !$0.path.hasPrefix(outside) }
                plan.skipped.append(Skipped(skill: name, reason: "\(links.isEmpty ? "" : "Claude Code won't see it: ")\(outside) is a link to a folder outside this repo."))
                if links.isEmpty { continue }
            }
            // Graphitree's own link to a folder that has since been joined with this one is replaced.
            if let taken = links.first(where: { link in
                let path = (repo as NSString).appendingPathComponent(link.path)
                return !isLink(link, in: repo) && exists(path) && (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != toShared
            }) {
                plan.skipped.append(Skipped(skill: name, reason: "Something is already at \(taken.path)."))
                continue
            }
            plan.serve.append(Planned(skill: name, use: use, links: links))
        }
        let agents = (repo as NSString).appendingPathComponent(Seeds.agentsFile)
        let claude = (repo as NSString).appendingPathComponent(Seeds.claudeFile)
        if let file = noticeFile(in: repo) {
            plan.notice = .present(file)
        } else if FileManager.default.fileExists(atPath: agents) {
            plan.notice = .append(realFile(Seeds.agentsFile, in: repo) ?? Seeds.agentsFile)
        } else if FileManager.default.fileExists(atPath: claude) {
            plan.notice = .append(realFile(Seeds.claudeFile, in: repo) ?? Seeds.claudeFile)
        } else {
            plan.notice = .create(Seeds.agentsFile)
        }
        plan.exclude = plan.links.map(\.path)
        if isShared, case .create(let file) = plan.notice { plan.exclude.append(file) }
        return plan
    }

    /// How `.agents/skills` and `.claude/skills` are joined by links, if they are. `only` is the one folder
    /// they both are, relative to the repo: a skill gets one link there, because a second would be in the
    /// first one's place, and git only knows the folder by its own path. `outside` is one that isn't in the repo.
    static func skillsFolders(in repo: String) -> (only: String?, outside: String?) {
        let inside = realPath(repo) + "/", folders = [Seeds.skillsFolder, Seeds.claudeSkillsFolder]
        let places = folders.map { place((repo as NSString).appendingPathComponent($0)) }
        if let index = places.firstIndex(where: { !$0.hasPrefix(inside) }) { return (nil, folders[index]) }
        return (places[0] == places[1] ? String(places[0].dropFirst(inside.count)) : nil, nil)
    }

    /// Where a folder really is, also through a link to one that isn't there yet, as in a fresh clone.
    private static func place(_ path: String, through links: Int = 0) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        if links < 32, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) {
            return place(target.hasPrefix("/") ? target : (parent as NSString).appendingPathComponent(target), through: links + 1)
        }
        if parent == path || FileManager.default.fileExists(atPath: path) { return realPath(path) }
        return (place(parent, through: links) as NSString).appendingPathComponent((path as NSString).lastPathComponent)
    }

    /// Whether the link is already there, pointing where it should.
    static func isLink(_ link: Link, in repo: String) -> Bool {
        let path = (repo as NSString).appendingPathComponent(link.path)
        return (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == link.target
    }

    /// The file itself when an agent file is a link, such as `AGENTS.md` to `CLAUDE.md`, relative
    /// to the repo. Nil when it isn't in the repo, so nothing outside it is ever written.
    static func realFile(_ file: String, in repo: String) -> String? {
        let inside = realPath(repo) + "/"
        let path = realPath((repo as NSString).appendingPathComponent(file))
        return path.hasPrefix(inside) ? String(path.dropFirst(inside.count)) : nil
    }

    /// Something at the path, a broken link included.
    static func exists(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)) != nil
    }

    private static func isLink(_ path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }

    // MARK: The notice

    // Tested with real sessions: without "any plan or review", three of six sessions asked for a review
    // never ran the command, so they never heard of the team or who reviews. With it, five of five did.
    static let noticeText = """
    ## Workflow

    This repo follows the owner's workflow from Graphitree. For a question or a quick fix (clear, small, reversible), go ahead and run the check that covers it. For anything bigger, and for any plan or review, run `graphitree workflow` or call `get_workflow` once before you start: it says which stations this size needs and which skill does each. This repo's own rules and skills win over it.

    Prove a change once, at the end: the focused check while you work, the whole suite before the commit. A result stands until the code it covers changes, so don't run it again to be sure.

    The skills linked into `.agents/skills/` and `.claude/skills/` are Graphitree's and kept out of git, so don't commit them.
    """

    /// The notice as earlier versions wrote it. Repos served then still have it, so it's known when
    /// the notice is taken out or compared.
    static let earlierNotices = [
        // From 0.12.1 to 0.13.1.
        """
        ## Workflow

        This repo follows the owner's workflow from Graphitree. For a question or a quick fix (clear, small, reversible), go ahead and run the check that covers it. For anything bigger, run `graphitree workflow` or call `get_workflow` once before you start: it says which stations this size needs and which skill does each. This repo's own rules and skills win over it.

        Prove a change once, at the end: the focused check while you work, the whole suite before the commit. A result stands until the code it covers changes, so don't run it again to be sure.

        The skills linked into `.agents/skills/` and `.claude/skills/` are Graphitree's and kept out of git, so don't commit them.
        """,
        // Up to 0.12.0.
        """
        ## Workflow

        This repo follows the owner's workflow from Graphitree: the stations work moves through from an idea to production, what each is for, when work leaves it, and which skill to use there. Before you start a task, run `graphitree workflow` or call Graphitree's MCP tool `get_workflow`, and follow what it says. The repo's own skills come first. Graphitree's skills for the stations they leave empty are linked into `.agents/skills/` and `.claude/skills/` and kept out of git, so don't commit them or copy them in.
        """,
    ]

    /// What `noticeText` does that the earlier ones don't, for someone deciding whether to update.
    /// Write it anew whenever `noticeText` changes.
    static let noticeNews = "the new one also asks for the workflow before any plan or review"

    /// The text with the notice taken out, whichever version wrote it. What's left is the repo's own,
    /// with one blank line where the notice stood between two parts of it.
    static func withoutNotice(_ text: String) -> String {
        for notice in [noticeText] + earlierNotices {
            guard let range = text.range(of: notice) else { continue }
            let before = text[..<range.lowerBound]
            let head = before.lastIndex { !$0.isNewline }.map { before[...$0] } ?? ""
            let tail = text[range.upperBound...].drop { $0.isNewline }
            guard !head.isEmpty else { return String(tail) }
            // The repo's own kind of line break.
            let lineBreak = before[head.endIndex...].first.map(String.init) ?? "\n"
            return head + lineBreak + (tail.isEmpty ? "" : lineBreak + tail)
        }
        return text
    }

    // MARK: Updating an earlier notice

    /// The agent file with an earlier version's notice, its bytes, and where in them the notice is.
    /// Nil when there's none, when today's is there too, when the person changed it, and when the
    /// file is outside the repo.
    private static func earlierNotice(in repo: String) -> (file: String, data: Data, range: Range<Data.Index>)? {
        guard let file = noticeFile(in: repo), realFile(file, in: repo) != nil,
              let data = FileManager.default.contents(atPath: (repo as NSString).appendingPathComponent(file)),
              data.range(of: Data(noticeText.utf8)) == nil else { return nil }
        let newline = UInt8(ascii: "\n")
        for notice in earlierNotices {
            // On lines of its own: with words added before or after it on one, it was changed.
            guard let range = data.range(of: Data(notice.utf8)),
                  range.lowerBound == data.startIndex || data[range.lowerBound - 1] == newline,
                  range.upperBound == data.endIndex || data[range.upperBound] == newline else { continue }
            return (file, data, range)
        }
        return nil
    }

    static func hasEarlierNotice(in repo: String) -> Bool { earlierNotice(in: repo) != nil }

    /// Swaps an earlier version's notice for today's where it stands, and leaves every other byte.
    /// Returns the file, or nil when there was nothing to swap.
    static func updateNotice(in repo: String) throws -> String? {
        guard var found = earlierNotice(in: repo) else { return nil }
        found.data.replaceSubrange(found.range, with: Data(noticeText.utf8))
        try found.data.write(to: URL(fileURLWithPath: repo).appendingPathComponent(found.file), options: .atomic)
        return found.file
    }

    static func earlierNoticeNote(_ repos: [String]) -> String {
        let names = repos.count > 3 ? repos.prefix(3).joined(separator: ", ") + " and \(repos.count - 3) more"
            : repos.dropLast().joined(separator: ", ") + (repos.count > 1 ? " and " : "") + (repos.last ?? "")
        return (repos.count == 1 ? "\(names) has an older notice" : "\(repos.count) of your repos have an older notice: \(names)") + ". It still works, but \(noticeNews)."
    }

    /// In a shared repo others would see the commit, and the file may be kept out of git, so there
    /// it isn't advised.
    static func updatedNoticeMessage(_ updated: [String], problems: [String], isOwn: Bool = true) -> String {
        guard !updated.isEmpty || !problems.isEmpty else { return "Nothing left to update." }
        let next = isOwn ? " Commit and push it so new sessions see it." : ""
        let done = updated.isEmpty ? [] : ["Updated the notice in \(updated.count == 1 ? updated[0] : "\(updated.count) repos").\(next)"]
        return (done + problems).joined(separator: " ")
    }

    static func hasNotice(_ path: String) -> Bool {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return false }
        return isNotice(text)
    }

    /// The agent file that holds the notice, relative to the repo.
    static func noticeFile(in repo: String) -> String? {
        [Seeds.agentsFile, Seeds.claudeFile].first { hasNotice((repo as NSString).appendingPathComponent($0)) }.map { realFile($0, in: repo) ?? $0 }
    }

    static func isNotice(_ text: String) -> Bool {
        text.contains("`graphitree workflow`") && text.contains("`get_workflow`")
    }

    // MARK: Applying

    struct Outcome: Equatable, Sendable {
        var record: Repo
        /// What couldn't be done, in words.
        var problems: [String] = []
    }

    /// Makes the plan so: links it lists, the notice, and the exclude lines. Links from `previous`
    /// that the plan no longer has are taken away. Nothing is written over a file that isn't Graphitree's.
    static func apply(_ plan: Plan, repo: String, covers: [String: String], previous: Repo?, now: Date = .now) throws -> Outcome {
        let manager = FileManager.default
        // A repo that moved or went away gets nothing: making the links would make its old folder again.
        guard isThere(repo) else { throw SeedError(message: goneMessage(repo)) }
        var outcome = Outcome(record: Repo(servedAt: now, covers: covers))
        outcome.record.team = previous?.team
        outcome.record.setUpAt = previous?.setUpAt
        let wanted = Set(plan.links.map(\.path))
        for path in (previous?.links ?? []) where !wanted.contains(path) {
            removeLink(path, in: repo)
            // Still there: it stays on record, so git doesn't see it and the next save tries again.
            guard (try? manager.destinationOfSymbolicLink(atPath: (repo as NSString).appendingPathComponent(path))) != nil else { continue }
            outcome.record.links.append(path)
            outcome.problems.append("Couldn't take \(path) away.")
        }
        for link in plan.links {
            let path = (repo as NSString).appendingPathComponent(link.path)
            if isLink(link, in: repo) {
                outcome.record.links.append(link.path)
                continue
            }
            if (try? manager.destinationOfSymbolicLink(atPath: path)) != nil, previous?.links.contains(link.path) == true {
                try manager.removeItem(atPath: path)
            }
            guard !exists(path) else {
                outcome.problems.append("Something is already at \(link.path), so it was left alone.")
                continue
            }
            try manager.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try manager.createSymbolicLink(atPath: path, withDestinationPath: link.target)
            outcome.record.links.append(link.path)
        }
        var isHidden = plan.hidesNotice
        switch plan.notice {
        case .present:
            isHidden = previous?.notice.map { previous?.excluded.contains($0) == true } ?? false
            outcome.record.notice = previous?.notice
            outcome.record.madeNoticeFile = previous?.madeNoticeFile ?? false
        case .append(let file) where realFile(file, in: repo) == nil:
            outcome.problems.append("\(file) is a link to a file outside this repo, so the notice wasn't added. Without it, sessions here don't hear of the workflow.")
        case .append(let file):
            let url = URL(fileURLWithPath: repo).appendingPathComponent(file)
            var text = try String(contentsOf: url, encoding: .utf8)
            while text.hasSuffix("\n\n") { text.removeLast() }
            if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
            text += (text.isEmpty ? "" : "\n") + noticeText + "\n"
            try text.write(to: url, atomically: true, encoding: .utf8)
            outcome.record.notice = file
        case .create(let file) where exists((repo as NSString).appendingPathComponent(file)):
            outcome.problems.append("\(file) is a link to a file that isn't there, so the notice wasn't added. Without it, sessions here don't hear of the workflow.")
        case .create(let file):
            try (noticeText + "\n").write(to: URL(fileURLWithPath: repo).appendingPathComponent(file), atomically: true, encoding: .utf8)
            outcome.record.notice = file
            outcome.record.madeNoticeFile = true
        }
        var exclude = outcome.record.links
        if isHidden, outcome.record.madeNoticeFile, let file = outcome.record.notice { exclude.append(file) }
        do {
            try setExcluded(exclude, previous: previous?.excluded ?? [], repo: repo)
            outcome.record.excluded = exclude
        } catch {
            // The lines that are there stay on record, so that they can still be taken out.
            outcome.record.excluded = previous?.excluded ?? []
            outcome.problems.append("Couldn't list the links in .git/info/exclude: \(error.localizedDescription) Keep them out of commits by hand.")
        }
        return outcome
    }

    /// A repo to serve, with what its record needs.
    struct Request: Sendable {
        /// The repo's full path.
        var path: String
        /// Under the root, such as `personal/kiln`.
        var project: String
        var purpose: FolderPurpose?
        var isShared = false
        /// One session or a team, or nil to follow the workflow.
        var team: Bool?
    }

    /// Serves the workflow to several repos. One that can't be served doesn't stop the rest: its
    /// reason is in `problems`, and it isn't recorded. Their own skills cover no station yet.
    /// With `notes`, each repo's notes come to Graphitree. Notes never stop a repo being served.
    static func serve(_ requests: [Request], workflow: Workflow, playbook: Playbook, outDirectory: URL, notes: NotesMover? = nil, now: Date = .now) throws -> (served: [String], problems: [String: String]) {
        try writeStore(workflow: workflow, playbook: playbook, outDirectory: outDirectory)
        let store = storeURL(outDirectory)
        var served: [String] = []
        var problems: [String: String] = [:]
        for request in requests {
            let path = standard(request.path)
            let previous = load(from: outDirectory).repos[path]
            let covers = previous?.covers ?? [:]
            let plan = plan(workflow: workflow, playbook: playbook, repo: path, project: request.project, purpose: request.purpose,
                            own: ownSkills(in: path, store: store), covers: covers, store: store, isShared: request.isShared)
            let already = Set(plan.links.filter { isLink($0, in: path) }.map(\.path))
            do {
                let outcome = try apply(plan, repo: path, covers: covers, previous: previous, now: now)
                var record = outcome.record
                record.project = request.project
                record.skillPurpose = request.purpose?.id
                record.team = request.team
                // Saved one by one, so what's been done is known whatever happens next.
                var book = load(from: outDirectory)
                book.repos[path] = record
                try save(book, to: outDirectory)
                served.append(request.path)
                var trouble = outcome.problems
                do { _ = try notes?.moveForServing(request.project) } catch { trouble.append("Its notes stay with Claude: \(error.localizedDescription)") }
                if !trouble.isEmpty { problems[request.path] = trouble.joined(separator: " ") }
            } catch {
                // Nothing records it, so links made before it failed don't stay behind.
                for link in plan.links where !already.contains(link.path) && isLink(link, in: path) { removeLink(link.path, in: path) }
                problems[request.path] = "Not served: \(error.localizedDescription)"
            }
        }
        return (served, problems)
    }

    /// Takes away what serving put in a repo. A notice that was changed since is left, and said so.
    static func stop(_ record: Repo, repo: String) -> [String] {
        var notes: [String] = []
        for path in record.links { removeLink(path, in: repo) }
        for folder in [Seeds.skillsFolder, Seeds.claudeSkillsFolder, ".agents"] {
            let path = (repo as NSString).appendingPathComponent(folder)
            // One that's a link is the repo's own.
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) == nil else { continue }
            if (try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty == true { try? FileManager.default.removeItem(atPath: path) }
        }
        if let file = record.notice {
            let url = URL(fileURLWithPath: repo).appendingPathComponent(file)
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                var kept = withoutNotice(text)
                if record.madeNoticeFile && kept != text && kept.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    try? FileManager.default.removeItem(at: url)
                } else if kept != text {
                    while kept.hasSuffix("\n\n") { kept.removeLast() }
                    try? kept.write(to: url, atomically: true, encoding: .utf8)
                } else {
                    notes.append("The notice in \(file) was changed, so it stays. Take it out by hand if you don't want it.")
                }
            }
        }
        do {
            try setExcluded([], previous: record.excluded, repo: repo)
        } catch {
            notes.append("Couldn't tidy .git/info/exclude: \(error.localizedDescription)")
        }
        return notes
    }

    /// Takes away a link Graphitree made. Anything that isn't a link stays.
    static func removeLink(_ path: String, in repo: String) {
        let full = (repo as NSString).appendingPathComponent(path)
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath: full)) != nil else { return }
        try? FileManager.default.removeItem(atPath: full)
    }

    // MARK: .git/info/exclude

    /// The repo's exclude file, from git itself, so a worktree's goes to the right place.
    static func excludeURL(repo: String) throws -> URL {
        let result = try RepoGit.run(["rev-parse", "--path-format=absolute", "--git-path", "info/exclude"], in: repo)
        let path = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.status == 0, path.hasPrefix("/") else { throw SeedError(message: "\(AgentGuide.abbreviate(repo)) isn't a git repo.") }
        return URL(fileURLWithPath: path)
    }

    /// Replaces the lines Graphitree added last time with `lines`, leaving everything else as it was.
    static func setExcluded(_ lines: [String], previous: [String], repo: String) throws {
        let url = try excludeURL(repo: repo)
        let text = try GitExclude.text(url)
        let ours = Set(previous.map { "/" + $0 }).union([excludeHeader])
        var kept = text.components(separatedBy: "\n").filter { !ours.contains($0) }
        while kept.last == "" { kept.removeLast() }
        if !lines.isEmpty {
            if !kept.isEmpty { kept.append("") }
            kept.append(excludeHeader)
            kept += lines.map { "/" + $0 }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (kept.joined(separator: "\n") + (kept.isEmpty ? "" : "\n")).write(to: url, atomically: true, encoding: .utf8)
    }

    /// Takes the notice's file off `.git/info/exclude`, once it's committed: git follows it now.
    static func showNotice(repo: String, outDirectory: URL) throws {
        var book = load(from: outDirectory)
        guard var record = book.repos[standard(repo)], let file = record.notice, record.excluded.contains(file) else { return }
        let kept = record.excluded.filter { $0 != file }
        try setExcluded(kept, previous: record.excluded, repo: repo)
        record.excluded = kept
        book.repos[standard(repo)] = record
        try save(book, to: outDirectory)
    }

    // MARK: The work mode

    /// Whether a served repo runs as a team: its own choice, or the workflow's.
    static func isTeam(_ workflow: Workflow, repo: Repo?) -> Bool {
        repo?.team ?? workflow.team.isOn
    }

    /// Sets how one served repo runs, or nil to follow the workflow. Its links stay as they are,
    /// and its sessions read the change the next time they read the workflow.
    static func setTeam(_ team: Bool?, repo: String, outDirectory: URL) throws {
        var book = load(from: outDirectory)
        guard book.repos[standard(repo)] != nil else { return }
        book.repos[standard(repo)]?.team = team
        try save(book, to: outDirectory)
    }

    // MARK: Moves

    /// Whether the repo's folder is still where its record says.
    static func isThere(_ repo: String) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: repo, isDirectory: &isFolder) && isFolder.boolValue
    }

    /// Points the links Graphitree made at the new folder's skills, after they've moved there from the
    /// old one. Each link is replaced in one step, and a second run finds nothing to do, so this can
    /// run at every launch: a repo on a disk that wasn't there is put right later.
    static func repoint(from old: URL, to new: URL) -> (done: [String], problems: [String]) {
        let manager = FileManager.default
        let store = storeURL(new).path
        let oldStore = storeURL(old).path
        /// What follows the old folder in a link's target, such as `/plan`. The same folder can be
        /// written in two ways, when something on the way to it is a link.
        func inOldStore(_ target: String) -> Substring? {
            [(target, oldStore), (realPath(target), realPath(oldStore))].lazy.compactMap { $0.hasPrefix($1 + "/") ? $0.dropFirst($1.count) : nil }.first
        }
        var done: [String] = [], problems: [String] = []
        for (repo, record) in load(from: new).repos.sorted(by: { $0.key < $1.key }) {
            let name = record.project ?? AgentGuide.abbreviate(repo)
            guard isThere(repo) else {
                problems.append("\(name) isn't at \(AgentGuide.abbreviate(repo)) any more, so its links to the workflow's skills weren't changed.")
                continue
            }
            var isChanged = false
            for path in record.links {
                let full = (repo as NSString).appendingPathComponent(path)
                guard let inside = (try? manager.destinationOfSymbolicLink(atPath: full)).flatMap(inOldStore) else { continue }
                let beside = (full as NSString).deletingLastPathComponent + "/.graphitree-" + (full as NSString).lastPathComponent
                do {
                    if exists(beside) { try manager.removeItem(atPath: beside) }
                    try manager.createSymbolicLink(atPath: beside, withDestinationPath: store + inside)
                    guard rename(beside, full) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    isChanged = true
                } catch {
                    try? manager.removeItem(atPath: beside)
                    problems.append("\(path) in \(name) still points at the old folder: \(error.localizedDescription)")
                }
            }
            if isChanged { done.append(name) }
        }
        return (done, problems)
    }

    static func goneMessage(_ repo: String) -> String {
        "\(AgentGuide.abbreviate(repo)) isn't there any more, so nothing was written. If it moved outside Graphitree, forget it in Workflow and serve it where it is now."
    }

    /// The served repos at `old` or inside it, which a move to `new` takes along.
    static func servedInside(_ old: String, outDirectory: URL) -> [String] {
        let from = standard(old)
        return load(from: outDirectory).repos.keys.filter { $0 == from || $0.hasPrefix(from + "/") }.sorted()
    }

    /// After Graphitree moves `old` to `new` (full paths), the served repos inside follow: their
    /// links and notice moved with the folder, so only the record changes. A move into another main
    /// folder forgets which purpose skills went by, so skills for one kind of repo only stay away
    /// until the person updates it. Returns how many followed.
    @discardableResult
    static func followMove(from old: String, to new: String, root: String, outDirectory: URL) throws -> Int {
        let from = standard(old)
        let to = standard(new)
        let base = standard(root) + "/"
        var book = load(from: outDirectory)
        let moving = book.repos.keys.filter { $0 == from || $0.hasPrefix(from + "/") }
        guard !moving.isEmpty else { return 0 }
        for path in moving {
            guard var record = book.repos.removeValue(forKey: path) else { continue }
            let target = to + path.dropFirst(from.count)
            let project = target.hasPrefix(base) ? String(target.dropFirst(base.count)) : nil
            if record.project?.split(separator: "/").first != project?.split(separator: "/").first { record.skillPurpose = nil }
            record.project = project
            book.repos[target] = record
        }
        try save(book, to: outDirectory)
        return moving.count
    }

    // MARK: Starters

    /// After a starter that follows the workflow is written: keeps its served links out of git,
    /// and records the repo as served, so Workflow lists it and Update and Stop Serving work.
    /// AGENTS.md is the repo's own, so Stop Serving takes out only the notice. With `notes`, the
    /// repo's notes come to Graphitree, as when it's served. Returns problems.
    static func recordStarter(_ items: [Seeds.Item], written: Seeds.WriteResult, repo: String, project: String? = nil, purpose: FolderPurpose? = nil, outDirectory: URL, notes: NotesMover? = nil, now: Date = .now) -> [String] {
        let linked = Set(written.linked)
        let links = items.filter { $0.isServed && linked.contains($0.path) }.map(\.path)
        let hasNotice = written.written.contains(Seeds.agentsFile) && items.contains(where: holdsNotice)
        guard !links.isEmpty || hasNotice else { return [] }
        var problems: [String] = []
        var record = Repo(servedAt: now, links: links, notice: hasNotice ? Seeds.agentsFile : nil, project: project, skillPurpose: purpose?.id)
        do {
            try setExcluded(links, previous: [], repo: repo)
            record.excluded = links
        } catch {
            problems.append("Couldn't list the served links in .git/info/exclude: \(error.localizedDescription) Keep them out of commits by hand.")
        }
        var book = load(from: outDirectory)
        book.repos[standard(repo)] = record
        do {
            try save(book, to: outDirectory)
        } catch {
            return problems + ["Couldn't record the repo as served: \(error.localizedDescription)"]
        }
        if let project {
            do { _ = try notes?.moveForServing(project) } catch { problems.append("Its notes stay with Claude: \(error.localizedDescription)") }
        }
        return problems
    }

    /// Whether writing a starter serves its repo, so that its preview can say what that does.
    static func servesStarter(_ items: [Seeds.Item]) -> Bool {
        items.contains { !$0.isTaken && ($0.isServed || holdsNotice($0)) }
    }

    private static func holdsNotice(_ item: Seeds.Item) -> Bool {
        guard item.path == Seeds.agentsFile, case .file(let text) = item.kind else { return false }
        return text.contains(noticeText)
    }

    // MARK: Health

    /// Links that are gone or point somewhere else, relative to the repo.
    static func broken(_ record: Repo, plan: Plan, repo: String) -> [String] {
        let targets = Dictionary(plan.links.map { ($0.path, $0.target) }, uniquingKeysWith: { first, _ in first })
        return record.links.filter { path in
            let full = (repo as NSString).appendingPathComponent(path)
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: full) else { return true }
            if let target = targets[path], target != destination { return true }
            return !FileManager.default.fileExists(atPath: full)
        }
    }

    /// What Update would change, in words. Empty when the repo is up to date.
    static func waiting(_ record: Repo, plan: Plan) -> [String] {
        let now = Set(record.links)
        let next = Set(plan.links.map(\.path))
        var lines: [String] = []
        let added = plan.serve.filter { $0.links.contains { !now.contains($0.path) } }.map(\.skill)
        let gone = Set(now.subtracting(next).map { ($0 as NSString).lastPathComponent }).sorted()
        if !added.isEmpty { lines.append("Link \(added.joined(separator: ", "))") }
        if !gone.isEmpty { lines.append("Take away \(gone.joined(separator: ", "))") }
        return lines
    }

    // MARK: What agents read

    /// The workflow for an AI tool. Inside a served repo, `own` and `covers` say which of the
    /// repo's own skills to use at which station, and `linked` which of Graphitree's are linked in.
    /// `team` says whether the repo runs as a team, when it's set apart from the workflow, and
    /// `needsSetup` that the session should offer to set the repo up.
    static func text(_ workflow: Workflow, playbook: Playbook, covers: [String: String] = [:], linked: Set<String>? = nil, own: Set<String> = [], team: Bool? = nil, needsSetup: Bool = false) -> String {
        let skills = Dictionary(playbook.skills.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        var lines: [String] = []
        lines.append("# How work moves")
        lines.append("")
        lines.append("The owner's workflow, from an idea to production. Work goes through these stations in order; its size decides which ones (see Routes by size). At each station, do its job, and don't move on until its gate is met.")
        if needsSetup {
            lines.append("")
            lines.append(WorkflowSetup.offer)
        }
        /// Skills an agent here can load: Graphitree's that are ready and linked in.
        func usable(_ names: [String]) -> [String] {
            names.filter { name in
                guard let skill = skills[name], skill.isReady else { return false }
                return linked.map { $0.contains(name) } ?? true
            }
        }
        func listed(_ names: [String]) -> String {
            names.map { name in
                let about = skills[name]?.description.components(separatedBy: .newlines).first ?? ""
                return "`\(name)`" + (about.isEmpty ? "" : " (\(about))")
            }.joined(separator: "; ") + "."
        }
        // These come first: an agent may read only the top of this.
        if team ?? workflow.team.isOn, !workflow.splitStations.isEmpty {
            let lead = workflow.team.leadSkill.flatMap { !usable([$0]).isEmpty || own.contains($0) ? $0 : nil }
            lines.append("")
            lines += teamLines(workflow, lead: lead)
        }
        let always = usable(workflow.always)
        if !always.isEmpty {
            lines.append("")
            lines.append("## For all work")
            lines.append("Skills: " + listed(always))
        }
        for (index, station) in workflow.stations.enumerated() {
            lines.append("")
            lines.append("## \(index + 1). \(station.name)")
            if !station.job.isEmpty { lines.append(station.job) }
            if !station.gate.isEmpty { lines.append("Leaves when \(station.gate)") }
            if !station.steps.isEmpty {
                lines.append("")
                lines.append("Steps:")
                for (number, step) in station.steps.enumerated() {
                    lines.append("\(number + 1). \(step.name)" + (step.what.isEmpty ? "" : ": \(step.what)"))
                }
            }
            let mine = covers.filter { $0.value == station.id }.keys.sorted()
            if !mine.isEmpty {
                lines.append("")
                lines.append("Skills: this repo's own " + mine.map { "`\($0)`" }.joined(separator: ", ") + ".")
            } else {
                let names = usable(station.skills)
                if !names.isEmpty {
                    lines.append("")
                    lines.append("Skills: " + listed(names))
                }
            }
        }
        if !workflow.entries.isEmpty {
            lines.append("")
            lines.append("## Ways work gets on")
            for entry in workflow.entries {
                lines.append("- \(entry.name), at \(workflow.name(of: entry.station))" + (entry.watch.isEmpty ? "." : ": \(entry.watch)"))
            }
        }
        if !workflow.returns.isEmpty {
            lines.append("")
            lines.append("## Paths back")
            for path in workflow.returns {
                lines.append("- \(workflow.name(of: path.from)) back to \(workflow.name(of: path.to))" + (path.label.isEmpty ? "." : ": \(path.label)."))
            }
        }
        if !workflow.routes.isEmpty {
            lines.append("")
            lines.append("## Routes by size")
            for route in workflow.routes {
                let names = route.stations.map { workflow.name(of: $0) }.joined(separator: ", ")
                lines.append("- \(route.name)" + (route.when.isEmpty ? "" : " (\(route.when))") + ": \(names).")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
    /// How a team works, for the session that leads it. With a skill for the lead, the skill says
    /// how; the wording that names it was tested on two models, so change it with a test. Without
    /// one, Graphitree's short instructions do.
    static func teamLines(_ workflow: Workflow, lead: String?) -> [String] {
        let team = workflow.team
        func list(_ names: [String]) -> String {
            names.count <= 1 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
        let reads = workflow.splitStations.contains { $0.split == .read }
        let lanes = workflow.splitStations.contains { $0.split == .lanes }
        let places = workflow.splitStations.map { "\($0.name) (\($0.split == .read ? "read-only workers" : "one worker per lane"))" }
        let workers = "Up to \(team.workers) worker\(team.workers == 1 ? "" : "s") at once. A split is allowed at \(list(places))."
        // Tested with real sessions: this has to come before "you are the lead" and name the cards. Told
        // after it, some sessions that another one started still offered more.
        let started = "If another session started you, you are not the lead, unless its brief names you one. Do your piece and start nothing: no worker, no session, and no card or proposal for one, even where your app invites every session to offer follow-ups. Put what more is needed and what is still open in your report, and the session that started you decides."
        let limits = "If you were already told your work mode, follow that."
        if let lead {
            // The Builder's own line may name another place, and a lead's skill may read only this one.
            let host = lanes ? " Host for build workers: \(team.host(of: .builder).told)." : ""
            return ["## Work mode: team", started, "",
                    "\(workers)\(host) Otherwise you are the lead: load the `\(lead)` skill first, before you shape, write a plan, build a plan or review. \(limits)"]
                + roleLines(workflow, places: true)
        }
        var lines = ["## Work mode: team", started, "",
                     "\(workers) Otherwise you are the lead: you decide, check and write, and your workers look things up or build their part. \(limits)",
                     "",
                     "- Split only when it pays: two or more separate areas of about ten files each to look through, a change of more than about a hundred lines to review from several angles, or a plan whose lanes are real work. Otherwise do the work yourself, and don't mention a split.",
                     "- Workers are subagents, all started in one message. A worker knows nothing of this conversation, so its brief says what to find or build and why, where to look, what to hand back, and that it starts no other worker or session, and reports what more is needed instead."]
        // Two leads need a worker each, so with one worker there's no second lead.
        let leads = team.workers < 2 ? "" : " The one exception is a task of two unrelated pieces, each big enough for workers of its own, that share no files and no decisions. Then start one lead per piece, named \"Lead · <piece>\". Its brief says it's a lead, how many workers it may use, that it starts no leads, and that its questions come to you. The most workers at once, \(team.workers), is the total across them."
        lines.append("- One lead, its workers, and nothing below them: only you start workers, and every decision comes back to you.\(leads)")
        let runsOn = roleLines(workflow, places: false)
        let roles = (reads ? [("Scout", "looking things up"), ("Reviewer", "a review")] : []) + (lanes ? [("Builder", "a lane")] : [])
            + (lanes && !runsOn.isEmpty ? [("Designer", "a lane that is mostly what people see")] : [])
        let names = roles.enumerated().map { "\"\($0.element.0) · \($0.offset == 0 ? "store · stock list" : "…")\" for \($0.element.1)" }
        // Tested with real sessions: the lead renamed itself only when told to at the moment it splits.
        lines.append("- When you split, first rename this session \"Lead · <task>\" if your app has a tool for that. Then name each worker by role, its area or lane, and the task: \(names.joined(separator: ", ")). Lists cut long names short, so keep that order.")
        if reads {
            lines.append("- A read-only worker gets one area or one angle, changes nothing, and names the file and line behind each thing it reports. Check what matters yourself, then write one answer from all the reports.")
        }
        if lanes {
            lines.append("- End every plan you write with a Lanes section: each lane's name, its tasks and the files only it changes. Two tasks are in different lanes only when they share no file and neither waits for the other. What the lanes share is a task before them, and what joins them is a task after; both are yours. Write \"Lanes: none\" when fewer than two are left.")
            lines.append("- To build lanes, make a branch for the task, and build and commit the shared task on it first. Then start one worker per lane, each in its own worktree from that commit and on its own branch. Read each lane's changes and run its tests before you accept it, and send back what fails. Join the accepted lanes on the task's branch and run the whole suite there.")
            lines.append("- Working as a team is the owner's OK to commit on those branches, and nothing more: no merge into the main branch and no push until they ask.")
        }
        return lines + runsOn
    }

    /// Who runs on what and where, for the lead to pass on, starting with a blank line. Empty when
    /// nobody set anything the line about the host doesn't already say, so a team from before roles
    /// reads as it did. Once anything is set, every worker has a line and what isn't set is the lead's
    /// own: left out, a worker outside the lead's session would start on that app's default.
    /// `places` is for a lead with a skill: Graphitree's short instructions run every worker as a subagent.
    static func roleLines(_ workflow: Workflow, places: Bool) -> [String] {
        let team = workflow.team
        let roles = workflow.teamRoles
        /// The host line is for the workers that build. The others stay with the lead unless told.
        func isNews(_ role: WorkflowRole) -> Bool {
            if team.runsOn(role).model != nil || team.runsOn(role).effort != nil { return true }
            guard places, role != .lead else { return false }
            let isBuilding = role == .builder || role == .designer
            return team.host(of: role) != (isBuilding || team.host == .auto ? team.host : .subagents)
        }
        func place(_ role: WorkflowRole) -> String? { places && role != .lead ? team.host(of: role).toldForOne : nil }
        /// The host line gives the Builder's place, so a Designer left to the lead needs a line of its own.
        let designerIsFree = places && team.host(of: .designer) == .auto && team.host(of: .builder) != .auto
        guard roles.contains(where: isNews) else { return [] }
        let lines = roles.compactMap { role -> String? in
            let set = team.runsOn(role)
            let (model, effort) = (set.model?.told, set.effort.map { "\($0.rawValue) effort" })
            if role == .lead {
                guard model != nil || effort != nil else { return nil }
                return "- Lead: \([model, effort].compactMap { $0 }.joined(separator: " at ")). That's you. If you know you run on something else, say so in one line when you split, and carry on."
            }
            let runsOn = model == nil && effort == nil ? "your own model and effort" : "\(model ?? "your own model") at \(effort ?? "your own effort")"
            let name = role == .designer ? "Designer, for a lane that is mostly what people see" : role.title
            let opens = role == .designer && designerIsFree ? "wherever your app can start it" : place(role)
            return "- \(name): \([runsOn, opens].compactMap { $0 }.joined(separator: ", "))."
        }
        let namesPlace = roles.contains { place($0) != nil }
        // Tested with real sessions: a lead can't tell its own effort, and guessed low while it ran at high.
        let own = roles.contains { $0 != .lead && team.runsOn($0).effort == nil } ? " Your own effort is what `printenv CLAUDE_EFFORT` prints: don't guess it, and if it prints nothing, leave the effort out." : ""
        return ["", "Who runs on what\(namesPlace ? " and where" : ""), as the owner set it. Pass the model and effort every time you start a worker: one started without them gets others, and nothing says so.\(own)\(namesPlace ? " Open each one in the place its line names." : "") What the owner asks for in a task wins, for that task only. Where your app can't give a worker what's named here, say so in one line and carry on with what it has."] + lines
    }
}
