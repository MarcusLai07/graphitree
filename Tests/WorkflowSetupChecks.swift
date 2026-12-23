import Foundation

// Checks for setting a served repo up: what a repo has of its own, the prompt for each kind, and
// when it's done. Every repo is made up, in a temporary folder. Called from main.swift.

func workflowSetupChecks() throws {
    let manager = FileManager.default
    let base = manager.temporaryDirectory.appendingPathComponent("graphitree-setup-\(UUID().uuidString)")
    defer { try? manager.removeItem(at: base) }
    let out = base.appendingPathComponent("graphify-out")
    try manager.createDirectory(at: out, withIntermediateDirectories: true)
    let store = WorkflowServing.storeURL(out)
    let notice = WorkflowServing.noticeText

    @discardableResult
    func git(_ repo: String, _ arguments: String...) throws -> String {
        let result = try ProcessRunner.run("/usr/bin/git", ["-C", repo] + arguments, timeout: 60)
        if result.status != 0 { check(false, "made-up repo: git \(arguments.joined(separator: " ")): \(result.errors)") }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func write(_ text: String, _ path: String) throws {
        try manager.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
    func read(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
    func makeRepo(_ path: String, _ files: [String: String] = [:]) throws -> String {
        let repo = WorkflowServing.standard(base.appendingPathComponent(path).path)
        try manager.createDirectory(atPath: repo, withIntermediateDirectories: true)
        try git(repo, "init", "-q", "-b", "main")
        for (key, value) in [("user.name", "Potter"), ("user.email", "potter@example.com"), ("commit.gpgsign", "false"), ("core.hooksPath", ".git/hooks")] { try git(repo, "config", key, value) }
        for (file, text) in files { try write(text, repo + "/" + file) }
        if !files.isEmpty {
            try git(repo, "add", "-A")
            try git(repo, "commit", "-q", "-m", "start")
        }
        return repo
    }
    func facts(_ repo: String, copies: URL? = nil) -> WorkflowSetup.Facts { WorkflowSetup.facts(of: repo, store: store, copies: copies) }

    var orient = PlaybookSkill(name: "get-bearings")
    orient.description = "Find your way in a repo."
    orient.body = "Read first."
    var workflow = Workflow.standard
    let first = workflow.stations[0]
    workflow.stations[0].skills = ["get-bearings", "not-linked"]
    var book = Playbook()
    book.skills = [orient]
    book.workflow = workflow
    try PlaybookFile.save(book, to: out)
    func serve(_ repo: String, project: String, purpose: FolderPurpose = .personal) throws -> WorkflowServing.Repo? {
        let result = try WorkflowServing.serve([WorkflowServing.Request(path: repo, project: project, purpose: purpose, isShared: purpose.isShared)], workflow: workflow, playbook: book, outDirectory: out)
        check(result.problems.isEmpty, "made-up repo \(project) is served: \(result.problems)")
        return WorkflowServing.load(from: out).repos[repo]
    }
    func record(_ repo: String) -> WorkflowServing.Repo { WorkflowServing.load(from: out).repos[repo] ?? WorkflowServing.Repo(servedAt: .now) }
    func state(_ repo: String, _ file: String = "AGENTS.md", isShared: Bool = false) -> WorkflowSetup.State {
        WorkflowSetup.state(record(repo), look: WorkflowCommit.look(file, repo: repo), isShared: isShared)
    }

    // What a served repo's row says, the first thing to do first.
    var there = WorkflowCommit.Look(file: "AGENTS.md")
    there.isCommitted = true
    for (setup, says) in [(.done, .ready), (nil, .ready), (.notYet, .needsSetup), (.notOnMain, .setupNotOnMain)] as [(WorkflowSetup.State?, WorkflowSetup.RowState)] {
        expectEqual(WorkflowSetup.rowState(there, setup: setup, isOwn: true), says, "with today's notice, a row says \(says)")
        expectEqual(WorkflowSetup.rowState(there, setup: setup, isOwn: false), says, "and in a shared repo too: \(says)")
    }
    there.isNoticeOlder = true
    expectEqual(WorkflowSetup.rowState(there, setup: .done, isOwn: true), .olderNotice, "with an earlier one, a repo that's ready says so")
    expectEqual(WorkflowSetup.rowState(there, setup: .notYet, isOwn: true), .needsSetup, "after its setup, as the bar names it already")
    there.isCommitted = false
    expectEqual(WorkflowSetup.rowState(there, setup: .done, isOwn: true), .notCommitted, "and after its commit")
    expectEqual(WorkflowSetup.rowState(there, setup: .notYet, isOwn: false), .olderNotice, "a shared repo isn't in that bar, and its notice may never be committed, so its row says it first")

    // Whose repo it is decides whether one click for all may change it.
    func repo(_ purpose: FolderPurpose?, others: String? = nil) -> Seeds.Repo {
        var repo = Seeds.Repo(path: "x/till", folder: "x", purpose: purpose, state: .notSetUp, isNew: false)
        repo.othersAccount = others
        return repo
    }
    check(repo(.personal).isKnownOwn, "a personal repo is the person's own")
    check(!repo(.personal, others: "clay").isKnownOwn && !repo(.work).isKnownOwn, "one under someone else's account isn't, nor a shared one")
    check(!repo(nil).isKnownOwn, "nor one nothing is known of, such as one moved to an archive")

    // What a repo has of its own.
    let empty = try makeRepo("personal/empty")
    check(!facts(empty).hasOwn && facts(empty).files == 0, "an empty repo has nothing of its own")
    let bare = try makeRepo("personal/glaze", ["README.md": "# Glaze\n", "src/a.txt": "1\n", "docs/rules.md": "Be nice.\n"])
    check(!facts(bare).hasOwn && facts(bare).files == 3 && facts(bare).hasReadme, "a README and docs aren't instructions for AI tools")
    _ = try serve(bare, project: "personal/glaze")
    check(!facts(bare).hasOwn, "and neither are Graphitree's notice and links: \(facts(bare).words)")
    try write("# Glaze\n\n" + notice + "\n", bare + "/AGENTS.md")
    check(!facts(bare).hasOwn, "nor a heading above the notice")
    try write("@AGENTS.md\n", bare + "/CLAUDE.md")
    check(!facts(bare).hasOwn && !facts(bare).isSplit, "nor a CLAUDE.md that only points at AGENTS.md")

    let kiln = try makeRepo("personal/kiln", [
        "AGENTS.md": "# Kiln\n\nRun the tests.\nNever fire on Sundays.\n", ".claude/rules/firing.md": "Slowly.\n", ".claude/rules/glazes/blue.md": "Cobalt.\n",
        ".claude/skills/kiln-review/SKILL.md": "---\nname: kiln-review\ndescription: Review changes.\n---\n\nBody.\n", ".cursor/rules/one.mdc": "One.\n",
        "apps/web/AGENTS.md": "Web only.\n", "CLAUDE.md": "@AGENTS.md\n",
    ])
    try manager.removeItem(atPath: kiln + "/CLAUDE.md")
    try manager.createSymbolicLink(atPath: kiln + "/CLAUDE.md", withDestinationPath: "AGENTS.md")
    _ = try serve(kiln, project: "personal/kiln")
    let has = facts(kiln)
    expectEqual(has.found.map(\.path), ["AGENTS.md", ".claude/rules", ".cursor/rules", "apps/web/AGENTS.md"], "instructions, rules folders and agent files in subfolders count, and a link to one doesn't count twice")
    expectEqual(has.found.map(\.detail), ["4 lines", "2 files", "1 file", "1 line"], "with how much is in each, without the notice")
    expectEqual(has.skills, ["kiln-review"], "its own skills count, and Graphitree's linked ones don't")
    expectEqual(has.words, "AGENTS.md, .claude/rules, .cursor/rules, 1 more, 1 skill of its own", "in a few words")
    check(!has.isSplit, "a CLAUDE.md that's a link to AGENTS.md is one text")

    let split = try makeRepo("personal/slip", ["AGENTS.md": "One thing.\n", "CLAUDE.md": "Another thing.\n"])
    check(facts(split).isSplit && facts(split).found.count == 2, "two separate agent files are noticed")
    let lost = try makeRepo("personal/lost", ["README.md": "# Lost\n"])
    try manager.createSymbolicLink(atPath: lost + "/CLAUDE.md", withDestinationPath: "NOWHERE.md")
    expectEqual(facts(lost).found, [WorkflowSetup.Found(path: "CLAUDE.md", detail: "a broken link")], "a link to nothing is said to be one")

    // A starter's files are the owner's general ones until they're changed.
    let started = try makeRepo("personal/started", ["README.md": "# Started\n"])
    var copied = PlaybookSkill(name: "kiln-habits")
    copied.description = "How the owner works."
    copied.body = "Body."
    var starterBook = book
    starterBook.skills.append(copied)
    let items = Seeds.starter(for: "personal/started", root: base.path, purpose: .personal, playbook: starterBook, tools: [Seeds.claudeCode], served: store)
    let written = try Seeds.write(items, project: "personal/started", folder: "personal", tools: [Seeds.claudeCode], root: base.path, outDirectory: out)
    check(written.written.contains("AGENTS.md") && written.written.contains { $0.hasSuffix("kiln-habits/SKILL.md") }, "made-up starter is written")
    let copies = WorkflowSetup.starterCopies(of: "personal/started", outDirectory: out)
    check(copies != nil && !facts(started, copies: copies).hasOwn, "a repo with only its starter has nothing of its own: \(facts(started, copies: copies).words)")
    try write(read(started + "/AGENTS.md") + "\nTests run with make.\n", started + "/AGENTS.md")
    expectEqual(facts(started, copies: copies).found.map(\.path), ["AGENTS.md"], "until its file is changed")
    check(WorkflowSetup.starterCopies(of: "personal/kiln", outDirectory: out) == nil, "a repo with no starter has no copies")

    // The prompt.
    func prompt(_ repo: String, isShared: Bool = false) -> String {
        WorkflowSetup.prompt(WorkflowSetup.brief(for: repo, record: record(repo), workflow: workflow, isShared: isShared, facts: facts(repo), outDirectory: out))
    }
    var covered = WorkflowServing.load(from: out)
    covered.repos[kiln]?.covers = ["kiln-review": "review"]
    covered.repos[kiln]?.team = true
    try WorkflowServing.save(covered, to: out)
    let own = prompt(kiln), new = prompt(bare)
    for (text, kind) in [(own, "with rules of its own"), (new, "with none")] {
        check(text.contains("ask me one question at a time") && text.contains("write nothing until I say yes"), "the prompt for a repo \(kind) is a conversation")
        check(text.contains("## \(WorkflowSetup.heading)") && text.contains("leave the notice as it is"), "and says where the result goes")
        check(text.contains("get-bearings: ") == false && text.contains("- \(store.path)/get-bearings/SKILL.md") && !text.contains("not-linked"), "and names the linked skills at the first station, with their files")
        check(text.contains("graphitree workflow") && text.contains("Ask before you commit"), "and the workflow, and asking before a commit")
        check(text.contains("don't split this up"), "and that it's one session")
        check((WorkflowSetup.claudeLink(prompt: text, folder: kiln)?.absoluteString.count ?? .max) < 14_000, "and fits in a link to the Claude app")
    }
    check(own.contains("AGENTS.md (4 lines), .claude/rules (2 files)") && own.contains("skills of its own (kiln-review)"), "a repo's own rules are named")
    check(own.contains("This repo's rules win unless I say otherwise") && own.contains("Keep existing rules word for word"), "they come first, and stay as they are")
    check(own.contains("kiln-review does Review's job") && own.contains("It runs as a team now"), "what Graphitree knows goes along")
    check(new.contains("What's specific") && new.contains("What's general") && !new.contains("word for word") && !new.contains("Change Stations"), "a repo with none is asked what's specific, and to confirm the general part")
    check(new.contains("It runs as one session now"), "and how it runs")
    check(!own.contains("--force") && !own.contains("Others work in this repo") && !own.contains("separate texts"), "with nothing said that isn't so")
    check(prompt(kiln, isShared: true).contains("don't commit or push unless I ask") && !prompt(kiln, isShared: true).contains("Ask before you commit"), "in a shared repo nothing is committed unless asked")
    // The session's name: what it is, then where. Lists cut long names short.
    expectEqual(WorkflowSetup.sessionName(for: "/a/personal/kiln"), "Setup · kiln", "a setup session is named by its role, then the repo's folder")
    var named = WorkflowSetup.brief(for: kiln, record: record(kiln), workflow: workflow, isShared: false, facts: facts(kiln), outDirectory: out)
    check(!WorkflowSetup.prompt(named).contains("Name this session"), "a session that was opened for something else keeps its name")
    named.sessionName = "Setup · kiln"
    expectEqual(WorkflowSetup.prompt(named).components(separatedBy: "\n").prefix(3).last, "Name this session \"Setup · kiln\" if your app lets a session rename itself. If it doesn't, carry on.", "one started for the setup is asked to name itself, near the top")
    check(prompt(split).contains("Claude Code reads only CLAUDE.md"), "two separate agent files are to be settled")
    var hidden = WorkflowServing.load(from: out)
    hidden.repos[bare]?.excluded.append("AGENTS.md")
    try WorkflowServing.save(hidden, to: out)
    check(prompt(bare).contains("git add --force") && !prompt(bare, isShared: true).contains("--force"), "a file kept out of git needs adding by force")

    let link = WorkflowSetup.claudeLink(prompt: "Fix it & \"go\"?\nNow", folder: "/a b/kiln&co")
    expectEqual(link?.absoluteString, "claude://code/new?q=Fix%20it%20%26%20%22go%22%3F%0ANow&folder=%2Fa%20b%2Fkiln%26co", "the link carries the prompt and the folder whole")
    let parts = link.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
    expectEqual(parts.map(\.value), ["Fix it & \"go\"?\nNow", "/a b/kiln&co"], "and they read back the same")

    // When it's done.
    check(WorkflowSetup.hasResult("# A\n\n## Workflow in this repo\n\nText.") && WorkflowSetup.hasResult("### workflow in this repo  "), "the heading is found at any depth")
    check(!WorkflowSetup.hasResult("We keep the workflow in this repo.\n## Workflow in this repository") && !WorkflowSetup.hasResult(notice), "and only as a heading")
    let origin = base.appendingPathComponent("remotes/kiln.git").path
    try manager.createDirectory(atPath: origin, withIntermediateDirectories: true)
    try git(origin, "init", "-q", "--bare", "-b", "main")
    try git(kiln, "remote", "add", "origin", origin)
    try git(kiln, "add", "-A")
    try git(kiln, "commit", "-q", "-m", "notice")
    try git(kiln, "push", "-q", "-u", "origin", "main")
    check(state(kiln) == .notYet, "a served repo isn't set up yet")
    func tools(_ folder: String, isAttended: Bool = true) -> GraphitreeTools {
        GraphitreeTools(source: GraphSource(outDirectory: out), cwd: folder, isAttended: isAttended)
    }
    check(tools(kiln).workflow().contains(WorkflowSetup.offer), "so a session there is told to offer it")
    check(WorkflowSetup.offer.hasSuffix("If another session started you, or no one is there to answer, skip this and do the task."), "and one that another session started is told to skip it")
    check(!tools(kiln, isAttended: false).workflow().contains(WorkflowSetup.offer), "but not one with nobody there to answer")
    let result = "\n## Workflow in this repo\n\nCheck: make test.\n"
    let worktree = kiln + "/.claude/worktrees/one"
    try git(kiln, "worktree", "add", "-q", worktree, "-b", "one")
    try write(read(worktree + "/AGENTS.md") + result, worktree + "/AGENTS.md")
    check(!tools(worktree).workflow().contains(WorkflowSetup.offer) && tools(kiln).workflow().contains(WorkflowSetup.offer), "written in a worktree, only that checkout knows")
    try git(worktree, "commit", "-q", "-am", "set up")
    try git(worktree, "push", "-q", "origin", "one:main")
    try git(kiln, "fetch", "-q", "origin")
    check(state(kiln) == .done && !tools(kiln).workflow().contains(WorkflowSetup.offer), "on the remote's main branch it's done, even before the folder is pulled")

    try write(read(bare + "/AGENTS.md") + result, bare + "/AGENTS.md")
    check(state(bare) == .notOnMain, "in the folder only, it isn't on the main branch yet")
    check(state(bare, isShared: true) == .done, "which is enough in a shared repo, where it may stay uncommitted")
    try git(bare, "add", "--force", "AGENTS.md")
    try git(bare, "commit", "-q", "-m", "set up")
    check(state(bare) == .done, "with no remote, a commit is enough")
    check(prompt(bare).contains("It was set up before"), "and setting it up again starts from what's there")
    expectEqual(WorkflowServing.stop(record(bare), repo: bare), [], "serving stops there without a fuss")
    check(WorkflowSetup.hasResult(read(bare + "/AGENTS.md")) && !WorkflowServing.isNotice(read(bare + "/AGENTS.md")), "and what was settled stays, as it's the repo's own")

    check(state(empty) == .notYet, "a repo is set up when the person says so too")
    _ = try serve(empty, project: "personal/empty")
    try WorkflowSetup.markSetUp([empty, "/not/served"], outDirectory: out)
    check(state(empty) == .done && !tools(empty).workflow().contains(WorkflowSetup.offer), "and then sessions don't bring it up")
    check(WorkflowServing.load(from: out).repos["/not/served"] == nil, "a repo that isn't served isn't recorded by that")
    _ = try serve(empty, project: "personal/empty")
    check(state(empty) == .done, "serving again keeps it")
    WorkflowServing.keepCurrent(workflow: .standard, playbook: book, outDirectory: out)
    check(state(empty) == .done, "and so does a change to the workflow")

    // For any tool, from inside the repo.
    check(tools(kiln + "/apps").workflowSetup().contains("skills of its own (kiln-review)"), "`graphitree workflow --setup` gives the prompt anywhere in the repo")
    check(tools(base.path).workflowSetup().contains(WorkflowSetup.notServed) && !tools(base.path).workflow().contains(WorkflowSetup.offer), "and says when the repo isn't served")
    let server = MCPServer(tools: tools(kiln))
    check(server.call("get_workflow", ["setup": true]).0.hasPrefix("Set this repo up") && server.call("get_workflow", [:]).0.hasPrefix("# How work moves"), "the MCP tool gives both")
    check(WorkflowServing.text(workflow, playbook: book, needsSetup: true).range(of: "isn't set up").map { $0.lowerBound } ?? "".endIndex
          < (WorkflowServing.text(workflow, playbook: book, needsSetup: true).range(of: first.name).map { $0.lowerBound } ?? "".startIndex), "the offer comes before the stations")
    let old = #"{"version":1,"repos":{"/kiln":{"servedAt":"2026-12-16T00:00:00Z","covers":{},"links":[],"madeNoticeFile":false,"excluded":[]}}}"#
    try write(old, out.path + "/" + WorkflowServing.recordName)
    check(WorkflowServing.load(from: out).repos["/kiln"] != nil, "records from before this still load")
}
