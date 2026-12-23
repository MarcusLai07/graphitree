import Foundation

// Setting a served repo up, once, together with the person. Serving makes a repo follow the general
// workflow; this is where it's settled what the workflow means in that repo. Graphitree looks at
// what the repo has of its own and writes the prompt. The work happens in a session of the person's
// AI tool, and its result goes under a heading in the repo's agent file, where every later session
// reads it. Nothing here changes a repo.

enum WorkflowSetup {
    /// The heading the result goes under, which is also how Graphitree sees that it's done.
    static let heading = "Workflow in this repo"

    // MARK: What a repo has

    /// An instructions file, or a folder of rules, commands or agents.
    struct Found: Equatable, Hashable, Sendable {
        /// Relative to the repo, such as `.claude/rules`.
        var path: String
        /// How much is in it, such as "118 lines".
        var detail: String
    }

    struct Facts: Equatable, Sendable {
        var found: [Found] = []
        /// The repo's own skills, by name.
        var skills: [String] = []
        /// Files git follows.
        var files = 0
        var hasReadme = false
        /// `AGENTS.md` and `CLAUDE.md` are both there, and `CLAUDE.md` doesn't point at the other.
        /// Claude Code then reads only `CLAUDE.md`.
        var isSplit = false

        /// It has instructions, rules or skills of its own.
        var hasOwn: Bool { !found.isEmpty || !skills.isEmpty }

        /// What it has in a few words, such as "AGENTS.md, .claude/rules, 2 skills of its own".
        var words: String {
            var parts = found.prefix(3).map(\.path)
            if found.count > 3 { parts.append("\(found.count - 3) more") }
            if !skills.isEmpty { parts.append(skills.count == 1 ? "1 skill of its own" : "\(skills.count) skills of its own") }
            return parts.joined(separator: ", ")
        }
    }

    /// Looks at a repo's instructions, rules and skills. Graphitree's own doesn't count: the notice,
    /// the links it made, and a starter's files that are still as it wrote them (`copies`).
    static func facts(of repo: String, store: URL, copies: URL? = nil) -> Facts {
        var facts = Facts()
        let full = { (repo as NSString).appendingPathComponent($0) }
        let tracked = git(["ls-files", "-z"], repo).components(separatedBy: "\0").filter { !$0.isEmpty }
        facts.files = tracked.count
        facts.hasReadme = tracked.contains { !$0.contains("/") && $0.lowercased().hasPrefix("readme") }
        let nested = tracked.filter { $0.contains("/") && [Seeds.agentsFile, Seeds.claudeFile].contains(($0 as NSString).lastPathComponent) && !$0.hasPrefix(".") }.sorted()
        var seen = Set<String>()
        for path in Seeds.setupMarkers.filter({ !Seeds.foundSkillFolders.contains($0) }) + nested where Seeds.exists(full(path)) {
            // CLAUDE.md is often a link to AGENTS.md: one text, so it counts once.
            guard seen.insert(WorkflowServing.realPath(full(path))).inserted else { continue }
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: full(path), isDirectory: &isFolder) else {
                facts.found.append(Found(path: path, detail: "a broken link"))
                continue
            }
            if isFolder.boolValue {
                let count = filesInside(full(path), store: store)
                if count > 0 { facts.found.append(Found(path: path, detail: count == 1 ? "1 file" : "\(count) files")) }
                continue
            }
            let text = read(full(path)) ?? ""
            guard saysSomething(text) else { continue }
            if let copy = copies.flatMap({ read($0.appendingPathComponent(path).path) }), withoutNotice(copy) == withoutNotice(text) { continue }
            let lines = withoutNotice(text).components(separatedBy: "\n").count
            facts.found.append(Found(path: path, detail: lines == 1 ? "1 line" : "\(lines) lines"))
        }
        facts.skills = WorkflowServing.ownSkills(in: repo, store: store).filter { skill in
            guard let copies else { return true }
            let file = skill.path + "/" + PlaybookSkill.fileName
            return read(copies.appendingPathComponent(file).path) != read(full(file))
        }.map(\.name)
        if let claude = read(full(Seeds.claudeFile)), Seeds.exists(full(Seeds.agentsFile)),
           WorkflowServing.realPath(full(Seeds.claudeFile)) != WorkflowServing.realPath(full(Seeds.agentsFile)) {
            facts.isSplit = !claude.contains("@\(Seeds.agentsFile)") && !claude.contains("@./\(Seeds.agentsFile)")
        }
        return facts
    }

    /// Where the copies of a repo's starter are, if it got one.
    static func starterCopies(of project: String?, outDirectory: URL) -> URL? {
        guard let project, let found = Seeds.record(for: project, in: Seeds.load(from: outDirectory), moves: FolderMoves.load(from: outDirectory)) else { return nil }
        return Seeds.copiesURL(for: found.key, outDirectory: outDirectory)
    }

    private static func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    static func withoutNotice(_ text: String) -> String {
        WorkflowServing.withoutNotice(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// More than the notice, headings, and a line that only points at the other agent file.
    private static func saysSomething(_ text: String) -> Bool {
        withoutNotice(text).components(separatedBy: "\n").contains { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { return false }
            return ![Seeds.agentsFile, Seeds.claudeFile].contains { line == "@" + $0 || line == "@./" + $0 }
        }
    }

    /// Files in a folder, leaving out hidden ones and links into Graphitree's served skills.
    private static func filesInside(_ folder: String, store: URL) -> Int {
        let storePath = WorkflowServing.realPath(store.path) + "/"
        let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
        var count = 0
        while let url = walk?.nextObject() as? URL {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            if !WorkflowServing.realPath(url.path).hasPrefix(storePath) { count += 1 }
        }
        return count
    }

    private static func git(_ arguments: [String], _ repo: String) -> String {
        let result = try? ProcessRunner.run(PlaybookBackup.git(), ["-C", repo] + arguments, environment: ["GIT_OPTIONAL_LOCKS": "0"], timeout: 30)
        return result?.status == 0 ? result?.output ?? "" : ""
    }

    // MARK: Whether it's done

    enum State: Equatable, Sendable {
        case notYet
        /// The result is in the repo, but not on the main branch, where new sessions start.
        case notOnMain
        case done
    }

    /// Whether an agent file holds the result.
    static func hasResult(_ text: String) -> Bool {
        text.components(separatedBy: "\n").contains { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("#") else { return false }
            return line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(heading) == .orderedSame
        }
    }

    /// In a shared repo the result may stay uncommitted, as the person chose, so there it counts
    /// once it's in the folder.
    static func state(_ record: WorkflowServing.Repo, look: WorkflowCommit.Look?, isShared: Bool) -> State {
        if record.setUpAt != nil { return .done }
        guard let look else { return .notYet }
        if look.isSetUpOnMain || (isShared && look.hasSetup) { return .done }
        return look.hasSetup || look.isSetupCommitted ? .notOnMain : .notYet
    }

    /// What a served repo's row says: what to do first there. The bar above the rows names the
    /// person's own repos with an older notice, so theirs say it last. Any other isn't in that bar,
    /// and its notice may stay out of git for good, so its row says it first.
    enum RowState: Equatable, Sendable { case notCommitted, notPushed, needsSetup, setupNotOnMain, olderNotice, ready }

    static func rowState(_ look: WorkflowCommit.Look, setup: State?, isOwn: Bool) -> RowState {
        if !isOwn && look.isNoticeOlder { return .olderNotice }
        switch look.state {
        case .notCommitted: return .notCommitted
        case .notPushed: return .notPushed
        case .ready: break
        }
        switch setup {
        case .notYet: return .needsSetup
        case .notOnMain: return .setupNotOnMain
        case .done, nil: return look.isNoticeOlder ? .olderNotice : .ready
        }
    }

    /// The same from inside a session: the result in this checkout, in the repo's main one, or on
    /// its main branch is enough.
    static func isSetUp(_ record: WorkflowServing.Repo, repo: String, from folder: String) -> Bool {
        if record.setUpAt != nil { return true }
        for place in Set([checkout(of: folder) ?? repo, repo]) {
            for file in [Seeds.agentsFile, Seeds.claudeFile] {
                if let text = read((place as NSString).appendingPathComponent(file)), hasResult(text) { return true }
            }
        }
        return WorkflowCommit.look(WorkflowServing.noticeFile(in: repo) ?? Seeds.agentsFile, repo: repo).isSetUpOnMain
    }

    /// The top of the checkout a folder is in, a worktree's own included.
    private static func checkout(of path: String) -> String? {
        var folder = URL(fileURLWithPath: path).standardizedFileURL
        while folder.path != "/" {
            if Seeds.exists(folder.appendingPathComponent(".git").path) { return folder.path }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    /// The person says these repos need no setup session, or that it's done.
    static func markSetUp(_ repos: [String], outDirectory: URL, now: Date = .now) throws {
        var book = WorkflowServing.load(from: outDirectory)
        for repo in repos { book.repos[WorkflowServing.standard(repo)]?.setUpAt = now }
        try WorkflowServing.save(book, to: outDirectory)
    }

    // MARK: The prompt

    /// What the prompt is written from.
    struct Brief: Sendable {
        var workflow: Workflow
        var facts: Facts
        /// The agent file with the notice, relative to the repo.
        var file = Seeds.agentsFile
        /// The repo's own skills that cover a station: skill name to station id.
        var covers: [String: String] = [:]
        var isTeam = false
        var isShared = false
        /// The agent file is listed in `.git/info/exclude`, so a plain `git add` refuses it.
        var isHidden = false
        /// It was set up before.
        var isAgain = false
        /// What the session should call itself, or nil for one that was opened for something else.
        var sessionName: String?
        /// Served skills that help here, each with its folder.
        var helpers: [(name: String, folder: String)] = []
    }

    /// A setup session's name: what it is, then the repo. Lists cut long names short, so the role
    /// comes first.
    static func sessionName(for repo: String) -> String { "Setup · " + (repo as NSString).lastPathComponent }

    /// Everything the prompt needs, read from a served repo.
    static func brief(for repo: String, record: WorkflowServing.Repo, workflow: Workflow, isShared: Bool, facts: Facts, outDirectory: URL) -> Brief {
        let store = WorkflowServing.storeURL(outDirectory)
        let file = WorkflowServing.noticeFile(in: repo) ?? record.notice ?? Seeds.agentsFile
        let linked = Set(record.links.map { ($0 as NSString).lastPathComponent })
        let text = read((repo as NSString).appendingPathComponent(file)) ?? ""
        return Brief(
            workflow: workflow, facts: facts, file: file, covers: record.covers, isTeam: WorkflowServing.isTeam(workflow, repo: record),
            isShared: isShared, isHidden: !isShared && record.excluded.contains(file), isAgain: hasResult(text),
            helpers: (workflow.stations.first?.skills ?? []).filter(linked.contains).map { ($0, store.appendingPathComponent($0).path) }
        )
    }

    static func prompt(_ brief: Brief) -> String {
        let facts = brief.facts
        let workflow = brief.workflow
        var lines = ["Set this repo up for my workflow, together with me. This is a conversation: ask me one question at a time, and write nothing until I say yes. Work as one session: don't split this up, whatever the workflow says about teams."]
        if let name = brief.sessionName {
            lines.append("")
            lines.append("Name this session \"\(name)\" if your app lets a session rename itself. If it doesn't, carry on.")
        }
        lines.append("")
        if facts.hasOwn {
            var has = facts.found.map { "\($0.path) (\($0.detail))" }
            if !facts.skills.isEmpty {
                let more = facts.skills.count > 12 ? " and \(facts.skills.count - 12) more" : ""
                has.append("skills of its own (\(facts.skills.prefix(12).joined(separator: ", "))\(more))")
            }
            lines.append("What this repo has already: \(has.joined(separator: ", ")).")
        } else {
            lines.append("This repo has no instructions for AI tools of its own yet.")
        }
        let covers = brief.covers.filter { workflow.station($0.value) != nil }.sorted { $0.key < $1.key }
        if !covers.isEmpty {
            lines.append("Set in Graphitree so far: " + covers.map { "\($0.key) does \(workflow.name(of: $0.value))'s job" }.joined(separator: ", ") + ".")
        }
        if facts.isSplit {
            lines.append("AGENTS.md and CLAUDE.md are separate texts here, and Claude Code reads only CLAUDE.md. Settle with me which one is the source, and have the other point to it.")
        }
        if brief.isAgain {
            lines.append("It was set up before. Check whether \"\(heading)\" in \(brief.file) still holds, and change only what doesn't.")
        }

        let lookup = "Run `graphitree workflow`, or call Graphitree's MCP tool `get_workflow`, for my general workflow. If it says this repo isn't set up yet, this is that setup."
        var steps: [String] = []
        if facts.hasOwn {
            steps.append("Read all of those in full, then the README, the docs they point to, the build scripts and CI. \(lookup)")
            steps.append("Show me a short table: what this repo's rules settle, where they and the workflow agree, where they clash, and what neither covers. This repo's rules win unless I say otherwise.")
            steps.append("Go through the clashes and gaps with me, the ones that change most first. For each, give your suggestion and why, and bring up what I haven't thought of.")
        } else {
            steps.append("Read the README, the code, the build scripts, CI and the last commits. \(lookup) If the repo is empty, start from what I want to build.")
            steps.append("What's specific: tell me what you worked out, then ask what you can't see. What this is and who uses it, what you must not touch, how it's released, what has gone wrong before. Suggest what I haven't thought of.")
            steps.append("What's general: show me my workflow in a few lines (the stations, the sizes, the skills for all work, one session or a team). Ask me to confirm it for this repo, or to say what's different here.")
        }
        steps.append("Settle with me what each station means here: the commands for the checks, where plans live, how a release goes, and which stations don't apply" + (facts.skills.isEmpty ? "." : ". Settle too which of the repo's own skills do a station's job."))
        steps.append("Show me the diff before you write." + (facts.hasOwn ? " Keep existing rules word for word unless we changed them." : "") + " Put what we settled in \(brief.file) under the heading \"## \(heading)\", after the Workflow notice, and leave the notice as it is. " + (facts.hasOwn ? "Keep what you add short." : "Aim for under 400 words in the whole file.") + " Leave out what the code, git or a script already tells, and which skills don't apply. Say why for each rule you add. Longer detail goes in a file it points to.")
        steps.append("Test it: take a likely next task, and tell me which stations, skills and commands a new session would use, going by the files alone. Fix what's unclear.")
        if brief.isShared {
            steps.append("Others work in this repo and read these files. Say what they'd notice, and don't commit or push unless I ask.")
        } else {
            steps.append("Ask before you commit, and follow this repo's rules for commits. New sessions start from the main branch, so it has to get there." + (brief.isHidden ? " \(brief.file) is listed in .git/info/exclude, so add it with `git add --force`." : ""))
        }
        steps.append("Last, tell me what to change in Graphitree's Workflow, under Repos, if anything: " + (facts.skills.isEmpty ? "" : "which of the repo's own skills does which station's job (Change Stations…), and ") + "whether this repo should run as one session or a team. It runs as \(brief.isTeam ? "a team" : "one session") now.")
        lines.append("")
        lines += steps.enumerated().map { "\($0.offset + 1). \($0.element)" }

        if !brief.helpers.isEmpty {
            lines.append("")
            lines.append("Skills that help with this: \(brief.helpers.map(\.name).joined(separator: ", ")). If your tool won't load one by itself, read its SKILL.md:")
            lines += brief.helpers.map { "- \($0.folder)/\(PlaybookSkill.fileName)" }
        }
        return lines.joined(separator: "\n")
    }

    /// What a session in a served repo that isn't set up reads first. The wording is tested with
    /// real sessions, so change it with a test.
    static let offer = "**This repo isn't set up for the workflow yet.** If you're talking with the owner, offer it once, before you start their first task: ask whether to set this repo up with them now, or go on with the task. On a yes, run `graphitree workflow --setup`, or call `get_workflow` with `setup` true, and follow what it says. On a no, go on with the task and don't bring it up again. If another session started you, or no one is there to answer, skip this and do the task."

    static let notServed = "This folder isn't in a repo the workflow is served to. The owner can serve it in Graphitree, under Workflow › Repos."

    // MARK: Starting it

    /// A link that opens a new Code session in the Claude app, in `folder`, with the prompt filled
    /// in for the person to send. See support.claude.com, "Open Claude Desktop with a link". The app
    /// cuts prompts off at about 14,000 characters.
    static func claudeLink(prompt: String, folder: String) -> URL? {
        var allowed = CharacterSet(charactersIn: "a"..."z")
        allowed.formUnion(CharacterSet(charactersIn: "A"..."Z"))
        allowed.formUnion(CharacterSet(charactersIn: "0123456789-._~"))
        guard let q = prompt.addingPercentEncoding(withAllowedCharacters: allowed), let path = folder.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "claude://code/new?q=\(q)&folder=\(path)")
    }
}
