// Run with Scripts/test.sh, which covers the fixture checks below.
// `GraphitreeChecks --real <graphify-out>` prints the overview of a real graph as JSON.
import Foundation
import GRDB

/// `DispatchQueue.sync` would stay on the main thread and trip the importer's main-thread guard.
func onBackgroundQueue<T>(_ body: @escaping () throws -> T) throws -> T {
    var result: Result<T, Error>?
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
        result = Result(catching: body)
        done.signal()
    }
    done.wait()
    return try result!.get()
}

setbuf(stdout, nil)

// `--stack <root>` prints what the stack scan finds, read-only.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--stack" {
    let root = CommandLine.arguments[2]
    var projects: [String] = []
    for owner in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] where !owner.hasPrefix(".") {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: (root as NSString).appendingPathComponent(owner))) ?? [] where !name.hasPrefix(".") {
            projects.append("\(owner)/\(name)")
        }
    }
    let started = Date()
    let result = StackScan.scan(root: root, projects: projects)
    print("scanned \(result.projectsScanned) projects in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    for question in PlaybookQuestions.stack {
        let found = (result.stack[question.id] ?? [:]).map { "\($0.key) \($0.value.count)" }.sorted()
        print(question.title + ": " + found.joined(separator: ", "))
    }
    print("Libraries: " + result.libraries.map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", "))
    print("Other packages: " + result.otherPackages.filter { $0.value.count > 1 }.map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", "))
    exit(0)
}

// Hands-on runs of the workflow: see Tests/WorkflowJourney.swift.
if CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--workflow-journey" {
    exit(try workflowJourney() == 0 ? 0 : 1)
}
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--workflow-import-dry" {
    workflowImportDry(CommandLine.arguments[2])
    exit(0)
}
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--workflow-import" {
    exit(try workflowImportJourney(CommandLine.arguments[2]) == 0 ? 0 : 1)
}
if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--workflow-session" {
    try workflowSessionDry(CommandLine.arguments[2], folder: CommandLine.arguments[3], CommandLine.arguments[4])
    exit(0)
}
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--workflow-text" {
    workflowTextDry(CommandLine.arguments[2], placing: CommandLine.arguments[3])
    exit(0)
}
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--workflow-suggest" {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    guard case .success(let engine) = ChatEngine.engine(for: "claude-code", home: home, store: .standard) else {
        print("Claude Code isn't installed where Graphitree looks for it.")
        exit(2)
    }
    let found = WorkflowSkillImport.find(in: CommandLine.arguments[2], source: "")
    let skills = found.map { WorkflowServing.OwnSkill(name: $0.skill.name, description: $0.skill.description, path: $0.path) }
    let outcome = try onBackgroundQueue { () -> Result<[String: String], Error> in
        let done = DispatchSemaphore(value: 0)
        var result: Result<[String: String], Error> = .failure(PlaybookError(message: "No answer"))
        Task.detached {
            do { result = .success(try await WorkflowChat.suggestCoverage(skills, workflow: .standard, forPlaybook: true, engine: engine)) } catch { result = .failure(error) }
            done.signal()
        }
        done.wait()
        return result
    }
    switch outcome {
    case .success(let stations):
        for skill in skills { print("- \(skill.name) -> \(stations[skill.name].map { Workflow.standard.name(of: $0) } ?? "no station")") }
        exit(0)
    case .failure(let error):
        print("error: \(error.localizedDescription)")
        exit(1)
    }
}

// `--workflow-ask "<request>"` sends one request about the default workflow to Claude Code, the way
// Workflow's Change the workflow box does, and prints the reply and what would change. Nothing is saved.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--workflow-ask" {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    guard case .success(let engine) = ChatEngine.engine(for: "claude-code", home: home, store: .standard) else {
        print("Claude Code isn't installed where Graphitree looks for it.")
        exit(2)
    }
    let request = CommandLine.arguments[2]
    let outcome = try onBackgroundQueue { () -> Result<WorkflowProposal, Error> in
        let done = DispatchSemaphore(value: 0)
        var result: Result<WorkflowProposal, Error> = .failure(PlaybookError(message: "No answer"))
        Task.detached {
            do { result = .success(try await WorkflowChat.send(request, workflow: .standard, engine: engine)) } catch { result = .failure(error) }
            done.signal()
        }
        done.wait()
        return result
    }
    switch outcome {
    case .success(let proposal):
        print("reply: \(proposal.reply)")
        print("changes:")
        for change in proposal.changes { print("  - \(change)") }
        for line in proposal.removed { print("  left out: \(line)") }
        print("stations: " + (proposal.workflow?.stations.map { "\($0.name) [\($0.id)]" }.joined(separator: ", ") ?? "unchanged"))
        exit(0)
    case .failure(let error):
        print("error: \(error.localizedDescription)")
        exit(1)
    }
}

// `--memory <root>` prints where Claude Code's memory would be copied, read-only: nothing is written.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--memory" {
    let root = CommandLine.arguments[2]
    let outDirectory = URL(fileURLWithPath: root).appendingPathComponent("graphify-out")
    let plan = MemoryCopy.plan(root: root, home: NSHomeDirectory(), map: FolderFile.load(from: outDirectory),
                               places: MemoryCopy.loadPlaces(from: outDirectory), moves: FolderMoves.load(from: outDirectory))
    print("can copy: \(MemoryCopy.canCopy(root: root))")
    print("copied: \(plan.copiedNotes) notes from \(plan.copiedProjects) places")
    for (project, notes) in Dictionary(grouping: plan.copied, by: \.project).sorted(by: { $0.key < $1.key }) {
        print("  \(project.isEmpty ? "(the root itself)" : project): \(notes.reduce(0) { $0 + $1.files.count })")
    }
    for (title, list) in [("left out", plan.leftOut), ("unmatched", plan.unmatched), ("outside the root", plan.outside)] {
        print("\(title): \(list.reduce(0) { $0 + $1.files.count }) notes")
        for notes in list {
            let name = notes.project.isEmpty ? notes.folderName : notes.project
            let offered = notes.suggestion.isEmpty ? "" : ", offered: \(notes.suggestion)"
            print("  \(name): \(notes.files.count)\(offered)")
        }
    }
    for notes in plan.copied where !notes.oldPlace.isEmpty {
        print("moved: \(notes.oldPlace) -> \(notes.project): \(notes.files.count)")
    }
    exit(0)
}

// `--seeds <root>` prints which repos would be offered a starter and what it would hold, from the
// saved playbook. Read-only: nothing is written into any repo.
if (3...4).contains(CommandLine.arguments.count), CommandLine.arguments[1] == "--seeds" {
    let root = CommandLine.arguments[2]
    let outDirectory = URL(fileURLWithPath: root).appendingPathComponent("graphify-out")
    let book = Seeds.load(from: outDirectory)
    let owners = Seeds.Owners.read()
    let survey = Seeds.survey(root: root, map: FolderFile.load(from: outDirectory), book: book, moves: FolderMoves.load(from: outDirectory), owners: owners)
    let playbook = PlaybookFile.load(from: outDirectory)
    // `--seeds <root> <project>` prints that project's AGENTS.md instead.
    if CommandLine.arguments.count == 4 {
        print(Seeds.agentsText(playbook: playbook, folder: String(CommandLine.arguments[3].split(separator: "/").first ?? "")), terminator: "")
        exit(0)
    }
    for repo in survey.repos {
        switch repo.state {
        case .notSetUp:
            let items = Seeds.starter(for: repo.path, root: root, purpose: repo.purpose, playbook: playbook, tools: [Seeds.claudeCode])
            print("offer: \(repo.path): \(items.map(\.path).joined(separator: ", "))")
        case .ownSetup(let markers): print("own setup: \(repo.path): \(markers.joined(separator: ", "))")
        case .seeded(let record): print("seeded: \(repo.path) on \(PlaybookFile.day(record.seededAt))")
        case .skipped: print("skipped: \(repo.path)")
        }
    }
    print("logins: \(owners.logins.count), SSH aliases: \(owners.hostNames.count)")
    for repo in survey.shared {
        if let account = repo.othersAccount { print("shared, pushes to \(account), not one of your logins: \(repo.path) (purpose \(repo.purpose?.title ?? "none"))") }
        switch repo.state {
        case .notSetUp: print("shared, by hand only: \(repo.path)")
        case .ownSetup: print("shared, own setup: \(repo.path)")
        case .seeded(let record): print("shared, seeded: \(repo.path) on \(PlaybookFile.day(record.seededAt))")
        case .skipped: print("shared, skipped: \(repo.path)")
        }
    }
    print("no label: \(survey.unlabelled.joined(separator: ", "))")
    print("skills found in repos: \(Seeds.foundSkills(root: root, map: FolderFile.load(from: outDirectory), book: book, moves: []).filter { !$0.isShared }.map(\.id).joined(separator: ", "))")
    exit(0)
}

// `--chat-claude <graphify-out> <message>` and `--chat-openai <url> <model> <graphify-out> <message>`
// send one chat message about a real playbook and print the reply. Nothing is saved.
if CommandLine.arguments.count >= 4, ["--chat-claude", "--chat-openai"].contains(CommandLine.arguments[1]) {
    let arguments = CommandLine.arguments
    let engine: ChatEngine
    let outDirectory: String
    let message: String
    if arguments[1] == "--chat-claude" {
        guard let claude = ToolLocator.command(["claude"], home: FileManager.default.homeDirectoryForCurrentUser.path) else { print("no claude command"); exit(2) }
        engine = ChatEngine(id: "claude-code", name: "Claude Code", backend: .claudeCode(command: claude), searchesWeb: true, billing: .plan)
        outDirectory = arguments[2]
        message = arguments[3]
    } else {
        guard arguments.count == 6 else { print("usage: --chat-openai <url> <model> <graphify-out> <message>"); exit(2) }
        engine = ChatEngine(id: "openai-compatible", name: "Test server", backend: .openAI(url: arguments[2], headers: [:], model: arguments[3]), searchesWeb: false, billing: .thisMac)
        outDirectory = arguments[4]
        message = arguments[5]
    }
    let playbook = PlaybookFile.load(from: URL(fileURLWithPath: outDirectory))
    let root = GraphSource(outDirectory: URL(fileURLWithPath: outDirectory)).rootPath
    let started = Date()
    let reply = try await PlaybookChat.send([ChatTurn(role: .user, text: message)], playbook: playbook, scan: StackScan.scan(root: root, projects: []), engine: engine)
    print("--- reply (\(Int(Date().timeIntervalSince(started))) s) ---")
    print(reply.text)
    print("--- changes ---")
    for change in reply.changes {
        print("\(PlaybookChat.label(change, in: playbook)) | \(change.reason)")
    }
    exit(0)
}

// `--folders <graphify-out>` prints the suggested folder labels and tidy-up tips, read-only.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--folders" {
    let source = GraphSource(outDirectory: URL(fileURLWithPath: CommandLine.arguments[2]))
    let started = Date()
    let scan = FolderScan.scan(root: source.rootPath)
    let labels = FolderScan.labels(saved: FolderFile.load(from: source.outDirectory), scan: scan)
    print("scanned in \(String(format: "%.1f", Date().timeIntervalSince(started)))s; groups now: \(source.scheme.groups.sorted())")
    for label in labels {
        let info = scan.folders.first { $0.path == label.path }
        print("- \(label.path)/ \(label.purpose.title)\(label.holdsProjects ? " (group of \(info?.children.count ?? 0))" : "")\(label.isIncluded ? "" : " LEFT OUT")")
    }
    print("tips:")
    for tip in TidyTips.tips(scan: scan, labels: labels, leftOut: try LeftOut.now(for: source), root: source.rootPath) {
        print("- \(tip.title) | \(tip.detail)")
    }
    exit(0)
}

// What the move sheet would say for a real folder. Reads only: git, lsof and files.
// Usage: GraphitreeChecks --move-check <graphify-out> <item> <new parent, or "" for the top> [new name]
if CommandLine.arguments.count >= 5, CommandLine.arguments[1] == "--move-check" {
    let out = URL(fileURLWithPath: CommandLine.arguments[2])
    let source = GraphSource(outDirectory: out)
    let started = Date()
    let request = MoveRequest(item: CommandLine.arguments[3], newParent: CommandLine.arguments[4], newName: CommandLine.arguments.count >= 6 ? CommandLine.arguments[5] : nil)
    let arrangement = BackupJob.arrangement(outDirectory: out, graph: nil)
    let accounts = BackupJob.accounts(for: arrangement, root: source.rootPath, confirmed: BackupJob.confirmedLogins())
    let found = FolderMoves.check(request, root: source.rootPath, outDirectory: out, arrangement: arrangement, rules: accounts.rules, accounts: accounts, busy: nil, playbook: PlaybookFile.load(from: out))
    print("\(request.item) → \(request.target)\(found.canMove ? "" : " (can't move)")")
    for line in found.blockers { print("  stop: \(line)") }
    for line in found.updates { print("  updates: \(line)") }
    for line in found.rules { print("  git: \(line)") }
    if let choice = found.remoteChoice { print("  remote: could point at \(choice.suggested)") }
    for line in found.yours { print("  yours: \(line)") }
    print("took \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
    exit(0)
}

// `--sessions <graphify-out> [days]` prints what the last days of Claude Code sessions show,
// read-only: counts, graph questions and packages, never the person's messages.
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--sessions" {
    let source = GraphSource(outDirectory: URL(fileURLWithPath: CommandLine.arguments[2]))
    let days = CommandLine.arguments.count > 3 ? Double(CommandLine.arguments[3]) ?? 30 : 30
    let started = Date()
    let scan = SessionReader.scan(since: Date().addingTimeInterval(-days * 24 * 3600))
    print("read \(scan.files) session files in \(String(format: "%.1f", Date().timeIntervalSince(started)))s: \(scan.messages.count) typed messages, \(scan.questions.count) graph questions, \(scan.installs.count) installs")
    let insights = UsageInsights.build(events: UsageLog.load(since: Date().addingTimeInterval(-days * 24 * 3600)), sessions: scan, playbook: PlaybookFile.load(from: source.outDirectory), root: source.rootPath, scheme: source.scheme)
    print("questions \(insights.questions), picks asked \(insights.picksAsked)")
    print("empty:", insights.emptyQuestions.prefix(5))
    print("projects:", insights.projects.map { "\($0.name) \($0.count)" })
    print("unlisted packages:", insights.unlistedPackages.map { "\($0.name) \($0.count)" })
    print("digest characters:", SessionDigest.make(scan, root: source.rootPath, scheme: source.scheme).count)
    exit(0)
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--real" {
    let source = GraphSource(outDirectory: URL(fileURLWithPath: CommandLine.arguments[2]))
    let cache = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: cache) }
    let started = Date()
    let overview = try onBackgroundQueue {
        try GraphIndex.open(source: source, cacheDirectory: cache).overview()
    }
    FileHandle.standardError.write(Data("indexed in \(String(format: "%.1f", Date().timeIntervalSince(started)))s\n".utf8))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    print(String(decoding: try encoder.encode(overview), as: UTF8.self))
    exit(0)
}

var failures = 0

func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    if condition() {
        print("ok    \(name)")
    } else {
        failures += 1
        print("FAIL  \(name)")
    }
}

func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ name: String) {
    check(actual == expected, "\(name): got \(actual), expected \(expected)")
}

/// Every defaults suite the checks make. They're removed at the end, so they don't pile up in
/// ~/Library/Preferences.
var checkSuites: [String] = []

// `--codegraph <program> [samples.md]` tries the real codegraph on made-up repos: see Tests/RealCodegraph.swift.
if CommandLine.arguments.count >= 3, CommandLine.arguments[1] == "--codegraph" {
    try realCodegraphChecks(CommandLine.arguments[2], samples: CommandLine.arguments.dropFirst(3).first)
    print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
    exit(failures == 0 ? 0 : 1)
}

// `--made-up <folder>` makes a home folder to draw pictures from: see Tests/MadeUpFolder.swift.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--made-up" {
    do {
        print(try MadeUpFolder.make(at: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)).path)
        exit(0)
    } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(1)
    }
}

func checkSuiteName(_ kind: String) -> String {
    let name = "graphitree-\(kind)-\(UUID().uuidString)"
    checkSuites.append(name)
    return name
}

func checkSuite(_ kind: String) -> UserDefaults {
    UserDefaults(suiteName: checkSuiteName(kind))!
}

/// Emptying a domain still leaves an empty plist, which cfprefsd writes a few seconds later. A file
/// removed before that write comes back, so this waits for it, then removes the files. Returns any
/// suite whose file is still there.
func removeCheckSuites() -> [String] {
    let preferences = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
    func file(_ name: String) -> String { preferences.appendingPathComponent(name + ".plist").path }
    func isEmptied(_ name: String) -> Bool {
        guard let data = FileManager.default.contents(atPath: file(name)) else { return true }
        return ((try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any])?.isEmpty == true
    }
    for name in checkSuites { UserDefaults.standard.removePersistentDomain(forName: name) }
    let deadline = Date.now.addingTimeInterval(20)
    while !checkSuites.allSatisfy(isEmptied), Date.now < deadline { Thread.sleep(forTimeInterval: 0.2) }
    for name in checkSuites { try? FileManager.default.removeItem(atPath: file(name)) }
    return checkSuites.filter { FileManager.default.fileExists(atPath: file($0)) }
}

// MARK: - Path rules

expectEqual(SourcePath.project(of: "work/foo/src/a.ts"), "work/foo", "work project")
expectEqual(SourcePath.project(of: "personal/bar/a.ts"), "personal/bar", "personal project")
expectEqual(SourcePath.project(of: "demo-app/a.md"), "demo-app", "top-level project")
expectEqual(SourcePath.project(of: ""), SourcePath.noProject, "empty path has no project")

expectEqual(SourcePath.noiseKind(of: "work/a/src/generated/prisma/User.ts"), .generated, "prisma output")
expectEqual(SourcePath.noiseKind(of: "work/a/src/routeTree.gen.ts"), .generated, "gen file")
expectEqual(SourcePath.noiseKind(of: "work/a/types/x.d.ts"), .generated, "declaration file")
expectEqual(SourcePath.noiseKind(of: "personal/o/static/lib/docx.js"), .vendored, "static lib")
expectEqual(SourcePath.noiseKind(of: "personal/o/js/a.min.js"), .vendored, "minified js")
expectEqual(SourcePath.noiseKind(of: "work/a/src/components/ui/button.tsx"), nil, "components/ui is kept")
expectEqual(SourcePath.noiseKind(of: "work/a/src/generated.ts"), nil, "file merely named generated")

// MARK: - The graph

try graphImportChecks()

// MARK: - Globs

check(PathGlob("**/generated/**").matches("work/a/src/generated/prisma/User.ts"), "glob: double star on both sides")
check(PathGlob("work/a/src/generated/**").matches("work/a/src/generated/x.ts"), "glob: anchored folder")
check(!PathGlob("work/a/src/generated/**").matches("work/ab/src/generated/x.ts"), "glob: anchored folder doesn't match a sibling")
check(PathGlob("*.min.js").matches("a/b/lib.min.js"), "glob: bare name matches at any depth")
check(!PathGlob("a/*.ts").matches("a/b/c.ts"), "glob: single star stays in one segment")
check(PathGlob("app/[id]/page.tsx").matches("app/[id]/page.tsx"), "glob: brackets are literal")
check(!PathGlob("app/[id]/page.tsx").matches("app/i/page.tsx"), "glob: brackets aren't a character class")
check(PathGlob("app/[id]/page.tsx").isExactPath, "glob: path without stars is exact")
expectEqual(SourcePath.ignoreLine(for: "work/a/src/generated/"), "/work/a/src/generated/", "ignore line is anchored")
expectEqual(SourcePath.ignoreLine(for: "app/[id]/x.gen.ts"), "/app/[[]id]/x.gen.ts", "ignore line escapes brackets")
expectEqual(SourcePath.noiseGroup(of: "work/a/src/generated/prisma/User.ts"), "work/a/src/generated/", "noise group is the folder")
expectEqual(SourcePath.noiseGroup(of: "work/a/src/routeTree.gen.ts"), "work/a/src/routeTree.gen.ts", "one-off noise groups by file")
check(SourcePath.isConfigKey(labelKey: "scripts", path: "a/package.json"), "config key inside package.json")
check(!SourcePath.isConfigKey(labelKey: "package.json", path: "a/package.json"), "the file's own node isn't a config key")
check(!SourcePath.isConfigKey(labelKey: "main()", path: "a/main.ts"), "code isn't a config key")

try curationChecks()
try refreshRoundChecks()
try outsideChangeChecks()
try openedFolderChecks()
try leavingOutChecks()
try afterMoveChecks()
try wholeMoveChecks()
try madeUpFolderChecks()
buildWordsChecks()
try movedProjectChecks()
try leavingProjectsOutChecks()
savingGraphsChecks()

try graphSceneChecks()
let sceneWorkspace = try openCuration()
let guideSnapshot = try sceneWorkspace.snapshot()
let guide = try sceneWorkspace.agentGuideText(findings: guideSnapshot.findings, overview: guideSnapshot.overview)

// MARK: - AI tools

try agentChecks()

// The setup wizard's files and choices.
let existingIgnore = "# mine\nnode_modules/\nvendor/\n"
let packages = SetupPresets.ignore.first { $0.id == "packages" }!
check(!IgnoreFile.isApplied(packages, in: existingIgnore), "a preset with lines missing isn't applied")
expectEqual(IgnoreFile.additions(packages.lines + ["vendor/", "  ", "# note"], to: existingIgnore), ["Pods/", ".venv/"], "only missing lines are added, once, without blanks or comments")
let withPackages = IgnoreFile.adding(packages.lines, to: existingIgnore, note: "Added by Graphitree")
check(withPackages.hasPrefix(existingIgnore) && withPackages.contains("# Added by Graphitree\nPods/\n.venv/\n"), "new lines go under one comment after the existing ones")
check(IgnoreFile.isApplied(packages, in: withPackages), "after adding, the preset is applied")
expectEqual(IgnoreFile.adding(packages.lines, to: withPackages, note: "x"), withPackages, "adding again changes nothing")
expectEqual(IgnoreFile.adding(["dist/"], to: "", note: "n"), "# n\ndist/\n", "an empty file gets just the new lines")
expectEqual(SourcePath.ignoreLine(for: "work/client-a/"), "/work/client-a/", "a left-out project is anchored to the root")
check(SetupPresets.ignore.filter(\.isOnByDefault).map(\.id).contains("generated") && !SetupPresets.ignore.first { $0.id == "tests" }!.isOnByDefault, "tests stay in unless chosen")

let rc = "# mine\nlanguage.inc=php\nquery_budget = 1500\n"
expectEqual(RCFile.value("query_budget", in: rc), "1500", "rc values are read with spaces around =")
expectEqual(RCFile.value("query_depth", in: rc), nil, "a missing rc key reads as nil")
let rcUpdated = RCFile.setting([("query_budget", "1000"), ("query_depth", "1")], in: rc)
expectEqual(rcUpdated, "# mine\nlanguage.inc=php\nquery_budget=1000\nquery_depth=1\n", "rc keys are replaced in place or added, and other lines stay")
expectEqual(RCFile.setting([("query_budget", "2000")], in: ""), "query_budget=2000\n", "an empty rc gets the key")
expectEqual(AnswerSize.from(budget: 1500), .small, "a saved budget maps to the nearest size")
expectEqual(AnswerSize.from(budget: nil), .medium, "no saved budget is graphify's default")

expectEqual(BuildChoice.resolve(BuildChoice.automatic, options: ["claude-code", "anthropic"]), "claude-code", "until someone chooses, the first set-up model builds")
expectEqual(BuildChoice.resolve("", options: ["claude-code"]), "claude-code", "an old empty choice also means automatic")
expectEqual(BuildChoice.resolve(BuildChoice.automatic, options: []), nil, "with nothing set up, rebuilds read code only")
expectEqual(BuildChoice.resolve(BuildChoice.codeOnly, options: ["claude-code"]), nil, "choosing code only sticks")
expectEqual(BuildChoice.resolve("anthropic", options: ["claude-code", "anthropic"]), "anthropic", "a chosen model is used")
expectEqual(BuildChoice.resolve("anthropic", options: ["claude-code"]), nil, "a chosen model that's gone means code only")


// The playbook: pasted libraries, its markdown, the guide link, the stack scan, Claude drafts and backups.
let pasted = PlaybookImport.libraries(from: """
shadcn/ui – https://ui.shadcn.com
Sonner - https://sonner.emilkowal.ski
pick-ui-library skill – https://github.com/emilkowalski/skills
https://21st.dev
  • Motion
""")
expectEqual(pasted.map(\.name), ["shadcn/ui", "Sonner", "pick-ui-library skill", "21st.dev", "Motion"], "pasted lines give names, with a bare link named after its host")
expectEqual(pasted.map(\.url), ["https://ui.shadcn.com", "https://sonner.emilkowal.ski", "https://github.com/emilkowalski/skills", "https://21st.dev", ""], "pasted lines keep their links")
let radixKnown = StackScan.knownLibraries.first { $0.package == "radix-ui" }!
check(PlaybookImport.contains(radixKnown, in: [PlaybookLibrary(name: "Radix", url: "https://www.radix-ui.com")]), "a known library matches a shorter name or the same site")
check(!PlaybookImport.contains(radixKnown, in: [PlaybookLibrary(name: "Sonner")]), "an unrelated library doesn't match")
let shelf = PlaybookImport.merging(PlaybookImport.libraries(from: "sonner\nVaul"), into: pasted)
expectEqual(shelf.count, 6, "adding a library that's already there, in any case, is skipped")

var book = Playbook()
book.libraries = [
    PlaybookLibrary(name: "Sonner", url: "https://sonner.emilkowal.ski", task: "Toasts", purpose: "Toasts for React.", useWhen: "Non-blocking feedback.", avoidWhen: "Blocking messages.", install: "npm install sonner", platforms: "React", health: "Maintained, 2026.", verified: true),
    PlaybookLibrary(name: "Vaul", task: "Drawers", purpose: "Drawers for React.", health: "Unmaintained since 2024.", drafted: true),
    PlaybookLibrary(name: "21st.dev"),
]
book.stack["web"] = StackAnswer(choices: ["Next.js"], notes: "Vite for internal dashboards.")
book.stack["ui"] = StackAnswer()
book.habits["always"] = "Explain changes in plain language."
check(!PlaybookLibrary(name: "a", health: "Active. The repo isn't archived and has no deprecation notice.").looksAbandoned, "\"isn't archived\" isn't a warning")
check(!PlaybookLibrary(name: "a", health: "Maintained, not deprecated.").looksAbandoned, "\"not deprecated\" isn't a warning")
check(PlaybookLibrary(name: "a", health: "Unmaintained: the README says so.").looksAbandoned, "unmaintained is a warning")
check(PlaybookLibrary(name: "a", health: "The repo has been archived.").looksAbandoned, "archived is a warning")
check(PlaybookLibrary(name: "a", health: "No longer maintained since 2024.").looksAbandoned, "no longer maintained is a warning")
let bookText = PlaybookFile.markdown(book)
check(bookText.contains("## Rules for AI tools") && bookText.contains("look under Libraries"), "the playbook starts with rules for AI tools")
check(bookText.contains("### Toasts") && bookText.contains("### Other") && !bookText.contains("### Drawers"), "libraries are grouped by task, untitled ones last")
check(bookText.range(of: "### Toasts")!.lowerBound < bookText.range(of: "### Other")!.lowerBound, "task groups are in order")
check(bookText.contains("- **Sonner** (https://sonner.emilkowal.ski)\n"), "a verified library has no draft mark")
check(bookText.contains("## Don't use\n\nNot for new work.") && bookText.contains("- **Vaul** (Drawers) *draft*\n  Why: Unmaintained since 2024."), "an unmaintained library moves to Don't use, with why")
check(!bookText.contains("Each job lists its *default* first"), "a playbook without statuses doesn't explain them")
check(bookText.contains("- **21st.dev** *not described yet*"), "an empty entry says it isn't described")
check(bookText.contains("Install: `npm install sonner`. Works with: React."), "install and platforms share a line")
expectEqual(PlaybookFile.installText("No package. Copy each component from the site."), "No package. Copy each component from the site.", "prose install notes aren't code")
expectEqual(PlaybookFile.installText("npm i @number-flow/react (also vue)"), "`npm i @number-flow/react` (also vue).", "a command keeps its explanation outside the code")
check(bookText.contains("- **Web framework:** Next.js. Vite for internal dashboards."), "stack answers list choices and notes")
check(!bookText.contains("UI components"), "unanswered questions are left out")
check(bookText.contains("### Always do\n\nExplain changes in plain language."), "habits are written under their prompt")
check(!PlaybookFile.markdown(Playbook()).contains("## Libraries"), "an empty playbook has only the rules")

// Statuses, categories and rules.
let checkedDay = Date(timeIntervalSince1970: 1_800_000_000)
var filed = Playbook()
filed.libraries = [
    PlaybookLibrary(name: "Motion", task: "UI animation", purpose: "Animation for React.", verified: true, status: .default, category: "animation"),
    PlaybookLibrary(name: "Anime.js", task: "Scene animation", purpose: "Timelines.", verified: true, status: .narrow, category: "Animation"),
    PlaybookLibrary(name: "framer-motion", task: "UI animation", purpose: "The old name.", verified: true, status: .avoid, category: "Animation", useInstead: "Motion"),
    PlaybookLibrary(name: "Radix", task: "Headless primitives", purpose: "Primitives.", health: "Maintained.", verified: true, status: .legacy, category: "Components", useInstead: "Base UI", checkedOn: checkedDay),
    PlaybookLibrary(name: "Base UI", task: "Headless primitives", purpose: "Primitives.", verified: true, status: .default, category: "Components"),
    PlaybookLibrary(name: "TanStack Charts", task: "Standard charts", purpose: "Charts.", status: .candidate, category: "Charts and maps"),
    PlaybookLibrary(name: "Vaul", task: "Drawers", purpose: "Drawers.", health: "Unmaintained since 2024.", verified: true, status: .narrow, category: "Interaction"),
    PlaybookLibrary(name: "Studio kit", task: "Widgets", purpose: "Our own widgets.", verified: true, category: "Studio bits"),
]
filed.rules = [
    PlaybookRule(text: "One primitive system per app."),
    PlaybookRule(text: "CSS always; one JS engine per app.", category: "animation"),
    PlaybookRule(text: "Run PDF generation on the server.", category: "Server and storage"),
    PlaybookRule(text: "  "),
]
expectEqual(filed.librariesByCategory.map(\.category), ["Components", "Interaction", "Animation", "Charts and maps", "Studio bits"], "known categories keep their order, in any case, then the owner's own")
expectEqual(filed.librariesByCategory.first?.tasks.first?.libraries.map(\.name), ["Base UI", "Radix"], "within a job, the default comes before a legacy library")
check(filed.libraries[2].isAvoided && !filed.libraries[6].isAvoided, "avoid is avoided, and the owner's status beats words in the health note")
let filedText = PlaybookFile.markdown(filed)
check(filedText.contains("Each job lists its *default* first"), "with statuses, the rules for AI tools explain them")
check(filedText.contains("## The owner's rules\n\n- One primitive system per app.\n- Server and storage: Run PDF generation on the server.\n"), "rules for everywhere come first, then a category's rules when it has no section")
check(filedText.contains("### Animation\n\n- CSS always; one JS engine per app.\n\n#### Scene animation\n\n- **Anime.js** *narrow*\n"), "a category's rules sit under its heading, above its jobs")
check(filedText.contains("- **Motion** *default*\n"), "the default is marked")
check(filedText.contains("- **Radix** *legacy, not for new work*\n  Primitives.\n  For new work, use instead: Base UI\n  Health (checked \(PlaybookFile.day(checkedDay))): Maintained."), "a legacy library says what new work uses, and when its health was checked")
check(filedText.contains("- **TanStack Charts** *candidate, ask first, draft*"), "a candidate says to ask first")
let librariesPart = filedText.components(separatedBy: "## Don't use").first ?? ""
check(!librariesPart.contains("**framer-motion**") && filedText.contains("- **framer-motion** (UI animation): use Motion instead."), "a library to avoid is only under Don't use, with its replacement")
check(filedText.contains("### Studio bits") && !filedText.contains("- \n"), "the owner's own category gets a section, and a blank rule is left out")
let filedGuide = PlaybookFile.guideSummary(filed).joined(separator: "\n")
check(filedGuide.contains("- Headless primitives: Base UI; keep Radix only where it's already used"), "the guide names the pick and what to keep only where it's used")
check(filedGuide.contains("- UI animation: Motion; avoid framer-motion (use Motion) for new work") && filedGuide.contains("- Scene animation: Anime.js (narrow)"), "the guide marks narrow picks and what to use instead")
check(!filedGuide.contains("TanStack Charts"), "candidates aren't picks in the guide")
check(filedGuide.contains("The owner's rules:\n\n- One primitive system per app.\n- Animation: CSS always; one JS engine per app."), "the guide carries the rules")

let filedFolder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-filed-\(UUID().uuidString)")
try PlaybookFile.save(filed, to: filedFolder)
let filedBack = PlaybookFile.load(from: filedFolder)
check(filedBack.libraries == filed.libraries && filedBack.rules.map(\.text) == filed.rules.prefix(3).map(\.text), "status, category, use instead, the checked date and rules survive a reload; a blank rule doesn't")
try? FileManager.default.removeItem(at: filedFolder)
let oddJSON = #"{"libraries":[{"name":"X","status":"sunset","category":5,"checkedOn":"yesterday"}],"rules":[{"text":"A rule","category":"Animation"},{"oops":true},"junk"]}"#
let oddDecoder = JSONDecoder()
oddDecoder.dateDecodingStrategy = .iso8601
let odd = try oddDecoder.decode(Playbook.self, from: Data(oddJSON.utf8))
check(odd.libraries.count == 1 && odd.libraries[0].status == nil && odd.libraries[0].category.isEmpty && odd.libraries[0].checkedOn == nil, "an unknown status or a bad field reads as unset, keeping the library")
expectEqual(odd.rules.map(\.text), ["A rule"], "rules that can't be read are skipped")
expectEqual(PlaybookCategories.guess(task: "Toasts"), "Interaction", "a known job suggests its category")
let researched = PlaybookResearch.applying(LibraryDraft(name: "a", url: "", task: "", purpose: "", useWhen: "", avoidWhen: "", install: "", platforms: "", health: "Active, 2026."), to: PlaybookLibrary(name: "a", status: .legacy, category: "Components"), now: checkedDay)
check(researched.checkedOn == checkedDay && researched.status == .legacy && researched.category == "Components", "research dates the health note it writes and leaves status and category alone")

let animationPicks = PlaybookPicks.find("animation", in: filed)
expectEqual(animationPicks.first?.library.name, "Motion", "the default comes first for its job")
check(PlaybookPicks.answer("animation", in: filed).contains("The owner's rules for Animation:\n- CSS always; one JS engine per app."), "a pick carries its category's rules")
check(PlaybookPicks.answer("framer", in: filed).contains("Use what it names instead: Motion."), "a pick to avoid points to its replacement")
let radixPick = PlaybookPicks.describe(filed.libraries[3])
check(radixPick.contains("keep where it's already used, not for new work") && radixPick.contains("Use instead: Base UI"), "a legacy pick says so and names the replacement")

// Libraries that pair with another: listed under it, not as a job of their own.
var paired = Playbook()
paired.libraries = [
    PlaybookLibrary(name: "Inkdown", task: "Markdown", purpose: "Renders markdown.", verified: true, status: .default, category: "Content and documents"),
    PlaybookLibrary(name: "ink-tables", task: "Markdown", purpose: "Tables for Inkdown.", verified: true, status: .narrow, category: "Content and documents", pairsWith: "inkdown"),
    PlaybookLibrary(name: "OldMark", task: "Markdown", purpose: "Old.", verified: true, status: .avoid, category: "Content and documents", useInstead: "Inkdown"),
    PlaybookLibrary(name: "Mapleaf", task: "Maps", purpose: "Maps.", verified: true, status: .default, category: "Charts and maps"),
    PlaybookLibrary(name: "react-mapleaf", task: "Maps in React", purpose: "Mapleaf in React.", status: .default, category: "Charts and maps", pairsWith: "Mapleaf"),
    PlaybookLibrary(name: "mapleaf-pins", task: "Map pins", purpose: "Pins.", verified: true, category: "Charts and maps", pairsWith: "react-mapleaf"),
    PlaybookLibrary(name: "Loop A", task: "Loops", purpose: "A.", verified: true, category: "Charts and maps", pairsWith: "Loop B"),
    PlaybookLibrary(name: "Loop B", task: "Loops", purpose: "B.", verified: true, category: "Charts and maps", pairsWith: "Loop A"),
    PlaybookLibrary(name: "Stray", task: "Odds", purpose: "Odd.", verified: true, category: "Charts and maps", pairsWith: "Not here"),
    PlaybookLibrary(name: "OldMark plugin", task: "Markdown", purpose: "For OldMark.", verified: true, category: "Content and documents", pairsWith: "OldMark"),
]
expectEqual(paired.partner(of: paired.libraries[1])?.name, "Inkdown", "a pairing matches its library's name in any case")
expectEqual(paired.partner(of: paired.libraries[5])?.name, "react-mapleaf", "a pairing can sit under another pairing")
check(paired.partner(of: paired.libraries[6]) == nil && paired.partner(of: paired.libraries[7]) == nil, "two libraries pairing with each other both stand on their own")
check(paired.partner(of: paired.libraries[8]) == nil, "a pairing with a library that isn't in the playbook stands on its own")
check(paired.partner(of: paired.libraries[9]) == nil, "nothing pairs with a library to avoid")
expectEqual(paired.companionTree(of: paired.libraries[3]).map { "\($0.library.name) \($0.depth)" }, ["react-mapleaf 1", "mapleaf-pins 2"], "a library's pairs come in order, deeper ones after their own")
expectEqual(paired.leadsByCategory.flatMap(\.tasks).map(\.task), ["Loops", "Maps", "Odds", "Markdown"], "a job holding only pairs disappears")
expectEqual(paired.outline.last?.tasks.first?.entries.map(\.library.name), ["Inkdown", "ink-tables", "OldMark plugin", "OldMark"], "the outline puts each pair after its library, and what to avoid last")
let pairedText = PlaybookFile.markdown(paired)
check(pairedText.contains("A library listed under another one *pairs with* it"), "with pairings, the rules for AI tools explain them")
check(pairedText.contains("- **Inkdown** *default*\n  Renders markdown.\n  - **ink-tables** *narrow*\n    Pairs with: Inkdown.\n    Tables for Inkdown.\n"), "a pair is nested under its library and says so")
check(pairedText.contains("  - **react-mapleaf** *default, draft*\n    Pairs with: Mapleaf. Job: Maps in React.\n") && pairedText.contains("    - **mapleaf-pins**\n      Pairs with: react-mapleaf. Job: Map pins.\n"), "a pair in another job names it, and nests as deep as it pairs")
check(!pairedText.contains("#### Maps in React") && !pairedText.contains("#### Map pins"), "jobs holding only pairs get no heading")
check(pairedText.contains("#### Odds\n\n- **Stray**"), "a library whose pairing isn't in the playbook keeps its job")
let pairedGuide = PlaybookFile.guideSummary(paired).joined(separator: "\n")
check(pairedGuide.contains("- Markdown: Inkdown + ink-tables, OldMark plugin; avoid OldMark (use Inkdown) for new work"), "the guide lists pairs after their library")
check(pairedGuide.contains("- Maps: Mapleaf + react-mapleaf + mapleaf-pins") && !pairedGuide.contains("- Maps in React"), "the guide has no job line for pairs")
let inkPick = PlaybookPicks.describe(paired.libraries[1], in: paired)
check(inkPick.contains("Pairs with: Inkdown. Use them together."), "a pick says what it pairs with")
check(PlaybookPicks.describe(paired.libraries[0], in: paired).contains("Pairs with it: ink-tables"), "a pick names what pairs with it")
check(PlaybookPicks.answer("markdown", in: paired).contains("Pairs with it: ink-tables"), "a pick answer carries its pairs")
let pairedFolder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-paired-\(UUID().uuidString)")
try PlaybookFile.save(paired, to: pairedFolder)
expectEqual(PlaybookFile.load(from: pairedFolder).libraries.map(\.pairsWith), paired.libraries.map(\.pairsWith), "pairings survive a reload")
try? FileManager.default.removeItem(at: pairedFolder)
let noPairing = try oddDecoder.decode(Playbook.self, from: Data(#"{"libraries":[{"name":"X","pairsWith":7}]}"#.utf8))
expectEqual(noPairing.libraries.first?.pairsWith, "", "a pairing that can't be read is empty")
let draftPair = { (pair: String) in LibraryDraft(name: "ink-tables", url: "", task: "", purpose: "", useWhen: "", avoidWhen: "", install: "", platforms: "", health: "", pairsWith: pair) }
expectEqual(PlaybookResearch.applying(draftPair("Inkdown"), to: PlaybookLibrary(name: "ink-tables")).pairsWith, "Inkdown", "the chat can pair a library")
expectEqual(PlaybookResearch.applying(draftPair(""), to: paired.libraries[1]).pairsWith, "inkdown", "an empty pairing keeps what's there")
expectEqual(PlaybookResearch.applying(draftPair("None"), to: paired.libraries[1]).pairsWith, "", "none unpairs it")

let bookFolder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-playbook-\(UUID().uuidString)")
try PlaybookFile.save(book, to: bookFolder, now: Date(timeIntervalSince1970: 1_800_000_000))
let reloaded = PlaybookFile.load(from: bookFolder)
expectEqual(reloaded.libraries, book.libraries, "the playbook reloads its libraries")
expectEqual(reloaded.stack, book.stack, "the playbook reloads its stack")
expectEqual(reloaded.updatedAt, Date(timeIntervalSince1970: 1_800_000_000), "saving stamps the time")
check(PlaybookFile.load(from: bookFolder.appendingPathComponent("none")).isEmpty, "no file means an empty playbook")
check(!PlaybookFile.isUnreadable(in: bookFolder.appendingPathComponent("none")), "no file isn't an unreadable file")

let looseFolder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-playbook-loose-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: looseFolder, withIntermediateDirectories: true)
try #"{"libraries":[{"name":"Sonner","task":"Toasts"},"not a library",{"name":"Vaul","verified":"yes","futureField":[1,2]}],"stack":{"web":{"choices":["Next.js"]}},"somethingNew":true}"#
    .write(to: looseFolder.appendingPathComponent(PlaybookFile.jsonName), atomically: true, encoding: .utf8)
let loose = PlaybookFile.load(from: looseFolder)
expectEqual(loose.libraries.map(\.name), ["Sonner", "Vaul"], "missing and unknown fields, and an unreadable library, don't lose the rest")
expectEqual(loose.libraries.first?.task, "Toasts", "fields that are there are read")
check(loose.libraries.last?.verified == false, "a field of the wrong type takes its default")
expectEqual(loose.stack["web"]?.choices, ["Next.js"], "a stack answer without notes is read")
check(!PlaybookFile.isUnreadable(in: looseFolder), "a file with odd fields still counts as readable")
let broken = "{\"libraries\": [ {\"name\": \"Sonner\" "
try broken.write(to: looseFolder.appendingPathComponent(PlaybookFile.jsonName), atomically: true, encoding: .utf8)
check(PlaybookFile.isUnreadable(in: looseFolder) && PlaybookFile.load(from: looseFolder).isEmpty, "broken JSON is unreadable and shows as empty")
try PlaybookFile.save(Playbook(libraries: [PlaybookLibrary(name: "Vaul")]), to: looseFolder)
let kept = (try FileManager.default.contentsOfDirectory(atPath: looseFolder.path)).filter { $0.hasPrefix("playbook.unreadable-") }
expectEqual(kept.count, 1, "saving over an unreadable playbook keeps a copy of it first")
expectEqual(kept.first.flatMap { try? String(contentsOf: looseFolder.appendingPathComponent($0), encoding: .utf8) }, broken, "the copy is the file as it was")
expectEqual(PlaybookFile.load(from: looseFolder).libraries.map(\.name), ["Vaul"], "the new playbook is saved")
try? FileManager.default.removeItem(at: looseFolder)

let playbookInGraph = (sceneWorkspace.source.outDirectory.path as NSString).appendingPathComponent(PlaybookFile.markdownName)
check(!guide.contains("Before you build something new"), "without a playbook, the guide doesn't mention one")
try "x".write(toFile: playbookInGraph, atomically: true, encoding: .utf8)
let guideWithPlaybook = try sceneWorkspace.agentGuideText(findings: guideSnapshot.findings, overview: guideSnapshot.overview)
check(guideWithPlaybook.contains("## Before you build something new") && guideWithPlaybook.contains(PlaybookFile.markdownName), "with a playbook, the guide sends tools to it")
try? FileManager.default.removeItem(atPath: playbookInGraph)

let scanRoot = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-scan-\(UUID().uuidString)").path
func put(_ path: String, _ text: String) throws {
    let full = (scanRoot as NSString).appendingPathComponent(path)
    try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try text.write(toFile: full, atomically: true, encoding: .utf8)
}
try put("personal/web/package.json", #"{"dependencies":{"next":"15","react":"19","sonner":"2","@radix-ui/react-dialog":"1","some-widget":"1","@me/admin":"*"},"devDependencies":{"typescript":"5","tailwindcss":"4","vitest":"3","@types/node":"22"}}"#)
try put("personal/web/components.json", "{}")
try put("personal/web/vercel.json", "{}")
try put("personal/web/node_modules/nuxt/package.json", #"{"dependencies":{"nuxt":"3"}}"#)
try put("personal/web/apps/admin/package.json", #"{"name":"@me/admin","dependencies":{"vite":"6","react":"19","sonner":"2"}}"#)
try put("graphify-out.before-fresh/2026-11-11/package.json", #"{"dependencies":{"astro":"5"}}"#)
try put("personal/mac/project.yml", "targets:\n  App:\n    platform: macOS\n")
try put("personal/mac/Package.swift", ".package(url: \"https://github.com/groue/GRDB.swift\", from: \"7.0.0\")")
try put("work/api/requirements.txt", "fastapi>=0.110\npsycopg2-binary==2.9\n# comment\n")
try put("work/py/pyproject.toml", "[project]\nname = \"tool\"\ndependencies = [\n  \"anthropic>=0.40\",\n  \"pytest\",\n]\n")
let scanned = StackScan.scan(root: scanRoot, projects: ["personal/web", "personal/mac", "work/api", "work/py"])
expectEqual(scanned.projectsScanned, 4, "a monorepo's inner app counts toward its project")
expectEqual(scanned.projects(using: "Next.js", for: "web"), 1, "Next.js is found")
expectEqual(scanned.projects(using: "Vite + React", for: "web"), 1, "Vite and React together mean Vite + React")
expectEqual(scanned.projects(using: "Nuxt", for: "web"), 0, "node_modules is never read")
expectEqual(scanned.projects(using: "shadcn/ui", for: "ui"), 1, "components.json means shadcn/ui")
expectEqual(scanned.projects(using: "Radix UI", for: "ui"), 1, "@radix-ui packages mean Radix")
expectEqual(scanned.projects(using: "Vercel", for: "hosting"), 1, "vercel.json means Vercel")
expectEqual(scanned.projects(using: "Mac apps", for: "platforms"), 1, "a macOS target means Mac apps")
expectEqual(scanned.projects(using: "SQLite", for: "data"), 1, "GRDB means SQLite")
expectEqual(scanned.projects(using: "FastAPI", for: "backend"), 1, "requirements.txt is read")
expectEqual(scanned.projects(using: "PostgreSQL", for: "data"), 1, "psycopg2 means Postgres")
expectEqual(scanned.projects(using: "Claude API", for: "ai"), 1, "pyproject dependencies are read")
expectEqual(scanned.projects(using: "pytest", for: "testing"), 1, "dev tools in pyproject are found")
expectEqual(scanned.projects(using: "TypeScript", for: "languages"), 1, "TypeScript is found")
expectEqual(scanned.libraries["Sonner"], ["personal/web"], "known libraries are found and credited once per project")
check(!StackScan.packageNames(in: (scanRoot as NSString).appendingPathComponent("work/py")).contains("name"), "pyproject keys aren't read as packages")
expectEqual(scanned.projects(using: "Astro", for: "web"), 0, "a copy of graphify-out isn't read")
expectEqual(scanned.otherPackages["some-widget"], ["personal/web"], "a dependency no list knows is still reported")
check(scanned.otherPackages["sonner"] == nil && scanned.otherPackages["react"] == nil && scanned.otherPackages["next"] == nil, "recognised dependencies aren't reported again")
check(scanned.otherPackages["@types/node"] == nil, "type packages aren't reported")
check(scanned.otherPackages["@me/admin"] == nil, "a monorepo's own packages aren't reported")
check(PlaybookChat.scanText(scanned)?.contains("some-widget (1)") == true, "the chat is told about dependencies the scan doesn't recognise")
try? FileManager.default.removeItem(atPath: scanRoot)

// A hidden file such as .DS_Store sitting beside project folders mustn't hide any of them.
let dotRoot = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-scan-dots-\(UUID().uuidString)").path
for index in 0..<16 {
    let folder = (dotRoot as NSString).appendingPathComponent("app\(index)")
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    try #"{"dependencies":{"animejs":"4"}}"#.write(toFile: (folder as NSString).appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
    try "x".write(toFile: (dotRoot as NSString).appendingPathComponent(".hidden\(index)"), atomically: true, encoding: .utf8)
}
let dotScan = StackScan.scan(root: dotRoot, projects: [])
expectEqual(dotScan.projectsScanned, 16, "hidden files beside projects don't make the scan skip a project")
expectEqual(dotScan.libraries["Anime.js"]?.count, 16, "anime.js is a known library")
try? FileManager.default.removeItem(atPath: dotRoot)

let envelope = #"{"type":"result","is_error":false,"result":"done","structured_output":{"libraries":[{"name":"Sonner","url":"https://sonner.emilkowal.ski","task":"Toasts","purpose":"Toasts.","useWhen":"Feedback.","avoidWhen":"unknown","install":"npm install sonner","platforms":"React","health":"Maintained."}]}}"#
let drafts = try PlaybookResearch.parse(envelope)
expectEqual(drafts.map(\.name), ["Sonner"], "Claude Code's structured output is read")
let fallback = #"{"is_error":false,"result":"{\"libraries\":[{\"name\":\"Vaul\",\"url\":\"\",\"task\":\"Drawers\",\"purpose\":\"p\",\"useWhen\":\"u\",\"avoidWhen\":\"a\",\"install\":\"i\",\"platforms\":\"React\",\"health\":\"h\"}]}"}"#
expectEqual(try PlaybookResearch.parse(fallback).first?.task, "Drawers", "JSON in the result text is read when there's no structured output")
check((try? PlaybookResearch.parse(#"{"is_error":true,"result":"API Error"}"#)) == nil, "an error reply throws")
var myLibrary = PlaybookLibrary(name: "sonner", avoidWhen: "My own words.", verified: true, notes: "Use the rich colours.")
myLibrary = PlaybookResearch.applying(drafts[0], to: myLibrary)
check(myLibrary.drafted && !myLibrary.verified && myLibrary.task == "Toasts" && myLibrary.url == "https://sonner.emilkowal.ski", "a draft fills the library and marks it unverified")
expectEqual(myLibrary.avoidWhen, "My own words.", "\"unknown\" never replaces what's there")
expectEqual(myLibrary.notes, "Use the rich colours.", "the person's notes stay")
expectEqual(PlaybookResearch.match(drafts, to: [myLibrary]).count, 1, "drafts match libraries by name, ignoring case")
check(PlaybookResearch.arguments(for: [myLibrary]).contains("WebSearch,WebFetch") && PlaybookResearch.arguments(for: [myLibrary]).contains("--json-schema"), "Claude Code gets only the web tools and the schema")

try playbookBackupChecks(book)

expectEqual(SessionDigest.redacted("use sk-ant-api03-AbCdEf0123456789xyz for it"), "use [redacted] for it", "API keys are taken out")
expectEqual(SessionDigest.redacted("push with ghp_0123456789abcdefABCDEF0123 now"), "push with [redacted] now", "GitHub tokens are taken out")
expectEqual(SessionDigest.redacted("password: hunter2 and API_KEY=abc"), "password: [redacted] and API_KEY=[redacted]", "passwords keep their label")
expectEqual(SessionDigest.redacted("AKIAABCDEFGHIJKLMNOP"), "[redacted]", "AWS keys are taken out")
expectEqual(SessionDigest.redacted("token eyJhbGciOiJIUzI1.eyJzdWIiOiIxMjM0.SflKxwRJSMeKKF2QT4"), "token [redacted]", "JWTs are taken out")
let ordinary = "Use the weather-widget-lockscreen-fix branch in /Users/me/Documents/GitHub/personal/studio and keep shop-oms-2026-q4"
expectEqual(SessionDigest.redacted(ordinary), ordinary, "ordinary words, paths and project names stay")

// MARK: - Playbook in the guide and the graph

let summary = PlaybookFile.guideSummary(book)
check(summary.contains("- Toasts: Sonner"), "the guide summary lists a pick under its job")
check(summary.contains("- Drawers: avoid Vaul for new work"), "an abandoned library is listed as one to avoid")
check(summary.contains("- Other: 21st.dev"), "a library with no job goes under Other")
check(summary.contains("- Web framework: Next.js") && summary.contains("Stack for new work:"), "stack answers are in the summary")
check(summary.last?.hasPrefix("2 of the 3 libraries above were described by AI") == true, "the summary says how many picks are unchecked drafts")
expectEqual(PlaybookFile.guideSummary(Playbook()), [], "an empty playbook adds nothing to the guide")

let sceneOut = sceneWorkspace.source.outDirectory
try PlaybookFile.save(book, to: sceneOut)
let guideWithPicks = try sceneWorkspace.agentGuideText(findings: guideSnapshot.findings, overview: guideSnapshot.overview)
check(guideWithPicks.contains("Use the owner's picks") && guideWithPicks.contains("- Toasts: Sonner"), "the guide carries the playbook's picks")
for name in [PlaybookFile.markdownName, PlaybookFile.jsonName] { try? FileManager.default.removeItem(at: sceneOut.appendingPathComponent(name)) }

let copyRoot = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-copy-\(UUID().uuidString)").path
try FileManager.default.createDirectory(atPath: copyRoot, withIntermediateDirectories: true)
check(PlaybookFile.addsToGraphByDefault(root: copyRoot), "a folder of repos gets the graph copy by default")
let copyWritten = try PlaybookFile.writeGraphCopy(book, root: copyRoot)
check(copyWritten, "the graph copy is written")
let copyAgain = try PlaybookFile.writeGraphCopy(book, root: copyRoot)
check(!copyAgain, "an unchanged playbook leaves the copy and its date alone")
let copyText = try String(contentsOf: PlaybookFile.graphCopyURL(root: copyRoot), encoding: .utf8)
check(copyText.hasPrefix("<!-- A copy of graphify-out/PLAYBOOK.md") && copyText.contains("# Playbook") && copyText.contains("**Sonner**"), "the copy says what it is and holds the playbook")
check(PlaybookFile.graphCopyIsNewer(than: .distantPast, root: copyRoot) && !PlaybookFile.graphCopyIsNewer(than: .distantFuture, root: copyRoot), "the copy's date is compared with the build")
PlaybookFile.removeGraphCopy(root: copyRoot)
check(!FileManager.default.fileExists(atPath: (copyRoot as NSString).appendingPathComponent(PlaybookFile.graphFolder)), "removing the copy removes its empty folder")
try FileManager.default.createDirectory(at: PlaybookFile.graphCopyURL(root: copyRoot).deletingLastPathComponent(), withIntermediateDirectories: true)
try "# My own plays\n".write(to: PlaybookFile.graphCopyURL(root: copyRoot), atomically: true, encoding: .utf8)
PlaybookFile.removeGraphCopy(root: copyRoot)
check(FileManager.default.fileExists(atPath: PlaybookFile.graphCopyURL(root: copyRoot).path), "a file of the same name that isn't Graphitree's copy stays")
try FileManager.default.createDirectory(atPath: (copyRoot as NSString).appendingPathComponent(".git"), withIntermediateDirectories: true)
check(!PlaybookFile.addsToGraphByDefault(root: copyRoot), "a single repo doesn't get a playbook folder unless asked")
let checkDefaults = checkSuite("checks")
checkDefaults.set(true, forKey: PlaybookFile.graphCopyDefaultsKey)
check(PlaybookFile.addsToGraph(root: copyRoot, defaults: checkDefaults), "the person's choice beats the default")

// MARK: - Saved setup and what shapes the graph

let record = SetupRecord(defaults: checkDefaults)
check(!record.isSetUp(root: copyRoot), "a graph starts without a saved setup")
record.markApplied(root: copyRoot + "/", at: Date(timeIntervalSince1970: 1_800_000_000))
expectEqual(record.appliedAt(root: copyRoot), Date(timeIntervalSince1970: 1_800_000_000), "a saved setup is found by its folder, with or without a trailing slash")
check(record.isSetUp(root: copyRoot), "after saving, the graph is set up")
let rcOnly = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-rc-\(UUID().uuidString)").path
try FileManager.default.createDirectory(atPath: rcOnly, withIntermediateDirectories: true)
check(GraphSettings.read(root: rcOnly).answersSummary == "graphify's defaults", "no .graphifyrc means graphify's defaults")
try "query_budget=3900\nquery_depth=1\n".write(toFile: (rcOnly as NSString).appendingPathComponent(".graphifyrc"), atomically: true, encoding: .utf8)
try "# comment\nnode_modules/\n\ndist/\n*.min.js\n".write(toFile: (rcOnly as NSString).appendingPathComponent(".graphifyignore"), atomically: true, encoding: .utf8)
check(record.isSetUp(root: rcOnly), "a .graphifyrc from an earlier setup counts as set up")
let readSettings = GraphSettings.read(root: rcOnly)
expectEqual(readSettings.ignorePatterns, 3, "comments and blank lines aren't patterns")
check(readSettings.ignoreChangedAt != nil, "the ignore file's date is read")
expectEqual(readSettings.answersSummary, "Long answers, close reach", "answer settings are read from .graphifyrc")
for folder in [copyRoot, rcOnly] { try? FileManager.default.removeItem(atPath: folder) }

// MARK: - Playbook chat

check((try? JSONSerialization.jsonObject(with: Data(PlaybookChat.schema.utf8))) != nil && PlaybookChat.schema.contains("\"additionalProperties\":false"), "the chat schema is valid JSON with closed objects")
let replyObject: [String: Any] = [
    "reply": "Use **Sonner**.",
    "libraries": [["name": "React Hook Form", "url": "https://react-hook-form.com", "task": "Forms", "purpose": "Forms.", "useWhen": "u", "avoidWhen": "unknown", "install": "npm i react-hook-form", "platforms": "React", "health": "Maintained.", "reason": "You use it."]],
    "stack": [["question": "ui", "choices": ["shadcn/ui", "radix ui", "Base UI", "SwiftUI"], "notes": "", "reason": "For web."], ["question": "nope", "choices": ["x"], "notes": "", "reason": ""]],
    "habits": [["prompt": "never", "text": "Don't add dependencies silently.", "reason": "You said so."]],
]
let parsedReply = PlaybookChat.reply(from: replyObject)
expectEqual(parsedReply.text, "Use **Sonner**.", "the reply text is read")
expectEqual(parsedReply.changes.map(\.kind), [.library, .stack, .habit], "each kind of change is read, unknown questions dropped")
let fenced = PlaybookChat.parseLoose("Sure.\n```json\n{\"reply\":\"Hi\",\"libraries\":[],\"stack\":[],\"habits\":[]}\n```")
expectEqual(fenced.text, "Hi", "JSON inside a code fence is found")
expectEqual(PlaybookChat.parseLoose("Just text, no JSON.").text, "Just text, no JSON.", "a plain reply still shows")
let cliEnvelope = #"{"is_error":false,"result":"","structured_output":{"reply":"Done","libraries":[],"stack":[],"habits":[{"prompt":"design","text":"Dark and quiet.","reason":"r"}]}}"#
expectEqual(try PlaybookChat.parseCLI(cliEnvelope).changes.first?.habit, "design", "Claude Code's structured reply is read")
check((try? PlaybookChat.parseCLI(#"{"is_error":true,"result":"Out of usage"}"#)) == nil, "an error from Claude Code throws")

var chatBook = book
for change in parsedReply.changes { chatBook = PlaybookChat.applying(change, to: chatBook) }
let addedForm = chatBook.libraries.first { $0.name == "React Hook Form" }
check(addedForm?.drafted == true && addedForm?.verified == false && addedForm?.task == "Forms", "a library from the chat is added as an unchecked draft")
expectEqual(chatBook.stack["ui"]?.choices, ["shadcn/ui", "Radix UI", "Base UI", "SwiftUI"], "stack choices keep the options' own spelling")
expectEqual(chatBook.habits["never"], "Don't add dependencies silently.", "a habit change replaces the text")
let sonnerUpdate = PlaybookChange(kind: .library, library: LibraryDraft(name: "sonner", url: "", task: "Notifications", purpose: "Better toasts.", useWhen: "", avoidWhen: "", install: "", platforms: "", health: "unknown"))
let updatedBook = PlaybookChat.applying(sonnerUpdate, to: chatBook)
expectEqual(updatedBook.libraries.count, chatBook.libraries.count, "a change to an existing library doesn't add another")
let updatedSonner = updatedBook.libraries.first { $0.name == "Sonner" }
check(updatedSonner?.purpose == "Better toasts." && updatedSonner?.task == "Toasts" && updatedSonner?.health == "Maintained, 2026.", "an update keeps the task and never writes \"unknown\" over facts")
expectEqual(PlaybookChat.label(sonnerUpdate, in: chatBook), "Update sonner", "a change to a library already there is an update")
expectEqual(PlaybookChat.label(parsedReply.changes[1]), "UI components: shadcn/ui, radix ui, Base UI, SwiftUI", "a stack change is labelled by its question")

let chatTurns = [
    ChatTurn(role: .assistant, text: "Leftover"),
    ChatTurn(role: .user, text: "Which toast library?"),
    ChatTurn(role: .assistant, text: "Sonner.", changes: [PlaybookChange(kind: .habit, habit: "never", text: "x", state: .applied)]),
    ChatTurn(role: .assistant, text: "Timed out", isError: true),
    ChatTurn(role: .user, text: "And drawers?"),
    ChatTurn(role: .user, text: "For React."),
]
let sent = PlaybookChat.history(chatTurns)
expectEqual(sent.map(\.role), [.user, .assistant, .user], "errors are dropped, turns alternate and start with the person")
check(sent[1].text.contains("[Suggested changes: Never do (applied)]"), "the model is told which of its changes were applied")
expectEqual(sent[2].text, "And drawers?\n\nFor React.", "two messages in a row are joined")
check(PlaybookChat.cliPrompt(chatTurns).hasSuffix("The owner's new message:\nAnd drawers?\n\nFor React."), "Claude Code gets the earlier turns, then the new one")
expectEqual(PlaybookChat.cliPrompt([ChatTurn(role: .user, text: "Hi")]), "Hi", "a first message goes as it is")
let chatArguments = PlaybookChat.cliArguments(prompt: "p", instructions: "i")
check(chatArguments.contains("--system-prompt") && chatArguments.contains("--json-schema") && chatArguments.contains("WebSearch,WebFetch"), "the chat runs with its own instructions, the schema and only web tools")
let chatInstructions = PlaybookChat.instructions(playbook: book, scan: scanned, searchesWeb: true, asksForJSON: false)
check(chatInstructions.contains("- ui: UI components.") && chatInstructions.contains("- never: Never do"), "the model sees the question and prompt ids")
check(chatInstructions.contains("- Sonner (Toasts) [verified]") && chatInstructions.contains("- Vaul (Drawers) [draft, avoid for new work]"), "the model sees the playbook as it is")
check(chatInstructions.contains("- Libraries found: Radix UI (1), Sonner (1)") && chatInstructions.contains("- UI components: Radix UI (1), SwiftUI (1), shadcn/ui (1)"), "the model sees what the projects use")
check(!chatInstructions.contains("one JSON object"), "structured output needs no JSON instructions")
check(chatInstructions.contains("Categories (name: what goes in it):\n- Components: ") && chatInstructions.contains("status is default (the pick for its job)"), "the model sees the categories and what each status means")
check(PlaybookChat.schema.contains(#""enum":["","default","narrow","legacy","candidate","avoid"]"#) && PlaybookChat.schema.contains(#""rules":{"#), "the schema has statuses and rules")
let filedChatText = PlaybookChat.playbookText(filed)
check(filedChatText.contains("- Radix (Components › Headless primitives) [verified, legacy]: Primitives. Use instead: Base UI.") && filedChatText.contains("Rules (exact text, for replaces):\n- One primitive system per app.\n- [Animation] CSS always; one JS engine per app."), "the model sees categories, statuses and rules")

let filedReply = PlaybookChat.reply(from: [
    "reply": "Filed.",
    "libraries": [["name": "Sonner", "url": "", "task": "Toasts", "purpose": "", "useWhen": "", "avoidWhen": "", "install": "", "platforms": "", "health": "unknown", "status": "default", "category": "interaction", "useInstead": "", "reason": "r"]],
    "stack": [], "habits": [],
    "rules": [["text": "One toast library per app.", "category": "interaction", "replaces": "", "reason": "r"], ["text": "", "category": "", "replaces": "", "reason": "nothing"]],
])
expectEqual(filedReply.changes.map(\.kind), [.library, .rule], "statuses, categories and rules are read; an empty rule is dropped")
var filedChat = book
for change in filedReply.changes { filedChat = PlaybookChat.applying(change, to: filedChat) }
let filedSonner = filedChat.libraries.first { $0.name == "Sonner" }
check(filedSonner?.status == .default && filedSonner?.category == "Interaction" && filedSonner?.health == "Maintained, 2026.", "the chat sets status and category, and an unknown health keeps the old note")
check(filedChat.rules.map(\.text) == ["One toast library per app."] && filedChat.rules.first?.category == "Interaction", "a rule from the chat is added with the category's own spelling")
let changeRule = PlaybookChange(kind: .rule, rule: RuleDraft(text: "Sonner is the only toast library.", category: "Interaction", replaces: "one toast library per app"))
filedChat = PlaybookChat.applying(changeRule, to: filedChat)
expectEqual(filedChat.rules.map(\.text), ["Sonner is the only toast library."], "a rule is changed by its old text")
let removeRule = PlaybookChange(kind: .rule, rule: RuleDraft(text: "", replaces: "Sonner is the only toast library."))
expectEqual(PlaybookChat.applying(removeRule, to: filedChat).rules.count, 0, "an empty text removes the rule it replaces")
expectEqual(PlaybookChat.label(changeRule), "Change rule (Interaction): Sonner is the only toast library.", "a rule change is labelled")
expectEqual(PlaybookChat.label(removeRule), "Remove rule: Sonner is the only toast library.", "a rule removal is labelled")
let keepFiling = PlaybookChange(kind: .library, library: LibraryDraft(name: "sonner", url: "", task: "", purpose: "", useWhen: "", avoidWhen: "", install: "", platforms: "", health: "Maintained, 2027.", status: "", category: "", useInstead: ""))
let refiled = PlaybookChat.applying(keepFiling, to: filedChat).libraries.first { $0.name == "Sonner" }
check(refiled?.status == .default && refiled?.category == "Interaction" && refiled?.checkedOn != nil, "an empty status or category keeps what's there, and a new health note is dated")
check(PlaybookChat.schema.contains(#""pairsWith""#) && chatInstructions.contains("pairsWith is the exact name of another library"), "the model can pair libraries and is told how")
check(PlaybookChat.playbookText(paired).contains("- ink-tables (Content and documents › Markdown) [verified, narrow]: Tables for Inkdown. Pairs with: inkdown."), "the model sees what each library pairs with")
let pairReply = PlaybookChat.reply(from: [
    "reply": "Paired.",
    "libraries": [["name": "OldMark plugin", "url": "", "task": "", "purpose": "", "useWhen": "", "avoidWhen": "", "install": "", "platforms": "", "health": "", "status": "", "category": "", "useInstead": "", "pairsWith": "Inkdown", "reason": "r"]],
    "stack": [], "habits": [], "rules": [],
])
let repaired = pairReply.changes.reduce(paired) { PlaybookChat.applying($1, to: $0) }
expectEqual(repaired.partner(of: repaired.libraries[9])?.name, "Inkdown", "a pairing from the chat moves the library under its new partner")
let olderChat = #"[{"id":"9C1A3E39-0F59-4C8B-9D5B-7E8E2B9D0A11","role":"assistant","text":"Old","changes":[{"id":"0B7A1C2D-3E4F-4A5B-8C6D-7E8F9A0B1C2D","kind":"library","reason":"","library":{"name":"A","url":"","task":"","purpose":"","useWhen":"","avoidWhen":"","install":"","platforms":"","health":""},"choices":[],"notes":"","text":"","state":"applied"}],"at":"2026-01-01T00:00:00Z","isError":false}]"#
let chatDecoder = JSONDecoder()
chatDecoder.dateDecodingStrategy = .iso8601
check((try? chatDecoder.decode([ChatTurn].self, from: Data(olderChat.utf8)))?.first?.changes.first?.library?.name == "A", "a chat saved before statuses and rules still loads")

let structuredBody = PlaybookChat.anthropicBody(chatTurns, playbook: book, scan: nil, model: "claude-opus-5-5", structured: true)
check(structuredBody["output_config"] != nil && structuredBody["fallbacks"] as? String == "default", "the API request asks for the schema and refusal fallbacks")
let plainBody = PlaybookChat.anthropicBody(chatTurns, playbook: book, scan: nil, model: "claude-sonnet-4-6", structured: false)
check(plainBody["output_config"] == nil && plainBody["fallbacks"] == nil && (plainBody["system"] as? String)?.contains("one JSON object") == true, "the plain request asks for JSON in words")

let chatStore = AIProviderStore(defaults: checkDefaults, keychain: AIKeychain(service: "Graphitree checks \(UUID().uuidString)"))
let chatHome = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-chat-home-\(UUID().uuidString)").path
try FileManager.default.createDirectory(atPath: chatHome + "/.local/bin", withIntermediateDirectories: true)
FileManager.default.createFile(atPath: chatHome + "/.local/bin/claude", contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755])
let ollamaProvider = AICatalog.providers.first { $0.id == "ollama" }!
try chatStore.save(["model": "llama3.3"], for: ollamaProvider)
if case .success(let engine) = ChatEngine.engine(for: "ollama", home: chatHome, store: chatStore) {
    expectEqual(engine.backend, .openAI(url: "http://localhost:11434/v1/chat/completions", headers: [:], model: "llama3.3"), "Ollama chats through its OpenAI-style server")
} else {
    check(false, "Ollama has a chat engine")
}
let compatible = AICatalog.providers.first { $0.id == "openai-compatible" }!
try chatStore.save(["OPENAI_BASE_URL": "http://localhost:1234/v1/", "model": "qwen"], for: compatible)
if case .success(let engine) = ChatEngine.engine(for: "openai-compatible", home: chatHome, store: chatStore) {
    expectEqual(engine.backend, .openAI(url: "http://localhost:1234/v1/chat/completions", headers: [:], model: "qwen"), "a trailing slash on the server is handled")
} else {
    check(false, "an OpenAI-compatible server has a chat engine")
}
let bedrock = AICatalog.providers.first { $0.id == "bedrock" }!
try chatStore.save(["AWS_PROFILE": "default", "AWS_REGION": "us-east-1"], for: bedrock)
check((try? ChatEngine.engine(for: "bedrock", home: chatHome, store: chatStore).get()) == nil, "Bedrock says chat isn't available rather than failing later")
if case .success(let engine) = ChatEngine.resolve(stored: "ollama", home: chatHome, store: chatStore) {
    expectEqual(engine.id, "ollama", "the chat uses the model Build uses")
} else {
    check(false, "the build model resolves for chat")
}
check((try? ChatEngine.resolve(stored: BuildChoice.codeOnly, home: chatHome, store: chatStore).get()) != nil, "code only still chats with the first model that's set up")
check((try? ChatEngine.resolve(stored: BuildChoice.automatic, home: chatHome, store: AIProviderStore(defaults: checkSuite("empty"), keychain: chatStore.keychain)).get()) == nil || ToolLocator.command(["claude"], home: chatHome) != nil, "with no model set up, chat asks for one")
try? FileManager.default.removeItem(atPath: chatHome)

// MARK: - Folders

expectEqual(SourcePath.project(of: "clients/acme/src/a.ts", groups: ["clients"]), "clients/acme", "any labelled group holds projects")
expectEqual(SourcePath.project(of: "work/notes.md"), "work", "a file loose in a group belongs to the group")
expectEqual(ProjectScheme(singleRepoName: nil).area(ofProject: "work/one"), FolderArea(name: "Work", purpose: .work), "without labels, group folders are areas")
check(ProjectScheme(singleRepoName: nil).area(ofProject: "AI-Interview") == nil, "without labels, a top-level project is Other")
let labelledScheme = ProjectScheme(singleRepoName: nil, groups: ["work"], areas: FolderMap(folders: [
    FolderLabel(path: "work", purpose: .work, holdsProjects: true),
    FolderLabel(path: "AI-Interview", purpose: .work),
    FolderLabel(path: "acme", purpose: .client, name: "Acme Ltd"),
]).areasByFolder)
expectEqual(labelledScheme.area(ofProject: "AI-Interview")?.name, "Work", "a work repo outside the group joins the Work area")
expectEqual(labelledScheme.area(ofProject: "acme")?.name, "Acme Ltd", "a client keeps its own name")
check(labelledScheme.area(ofProject: "personal/x") == nil, "with labels, unlabelled folders are Other")
expectEqual(FolderPurpose.personal.colorSlot, 0, "personal keeps its colour")
expectEqual(FolderPurpose.work.colorSlot, 1, "work keeps its colour")
expectEqual(RepoInfo(path: "a", remote: "https://github.com/acme/demo-app.git", lastActive: nil, hasOwnCommits: nil).remoteOwner, "acme", "the owner is read from an https remote")
expectEqual(RepoInfo(path: "a", remote: "git@github.com:someone/thing.git", lastActive: nil, hasOwnCommits: nil).remoteOwner, "someone", "the owner is read from an ssh remote")
expectEqual(TidyTips.normalisedRemote("git@github.com:A/B.git"), TidyTips.normalisedRemote("https://github.com/a/b"), "ssh and https clones of one repo match")
expectEqual(TidyTips.likelyHome(of: "oms-sketch.pdf", projects: ["personal/shop-oms", "work/omni"]), "personal/shop-oms", "a loose file's name points at its project")
check(TidyTips.likelyHome(of: "notes.txt", projects: ["personal/shop-oms"]) == nil, "a file with no matching project has no home")

let folderRoot = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-folders-\(UUID().uuidString)").path
func folderGit(_ path: String, _ arguments: [String], author: String = "Tester") throws {
    let full = (folderRoot as NSString).appendingPathComponent(path)
    try FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
    _ = try ProcessRunner.run("/usr/bin/git", ["-C", full, "-c", "user.name=\(author)", "-c", "user.email=\(author.lowercased())@example.com", "-c", "commit.gpgsign=false"] + arguments)
}
func makeRepo(_ path: String, author: String = "Tester", remote: String? = nil) throws {
    try folderGit(path, ["init", "-q"], author: author)
    try "x".write(toFile: (folderRoot as NSString).appendingPathComponent(path + "/a.txt"), atomically: true, encoding: .utf8)
    try folderGit(path, ["add", "."], author: author)
    try folderGit(path, ["commit", "-q", "-m", "first"], author: author)
    if let remote { try folderGit(path, ["remote", "add", "origin", remote], author: author) }
}
try makeRepo("work/shop", remote: "https://github.com/me/shop.git")
try makeRepo("work/shop-copy", remote: "git@github.com:me/shop.git")
try makeRepo("personal/shop-oms")
try makeRepo("personal/old-game")
try makeRepo("demo", author: "Somebody", remote: "https://github.com/someone/demo.git")
try makeRepo("AI-Interview")
try FileManager.default.createDirectory(atPath: (folderRoot as NSString).appendingPathComponent("graphify-out"), withIntermediateDirectories: true)
try "pdf".write(toFile: (folderRoot as NSString).appendingPathComponent("oms-sketch.pdf"), atomically: true, encoding: .utf8)
try "txt".write(toFile: (folderRoot as NSString).appendingPathComponent("random.txt"), atomically: true, encoding: .utf8)
let longAgo = Date().addingTimeInterval(-400 * 24 * 3600)
for file in [".git/logs/HEAD", ".git/index", ".git/HEAD"] {
    try? FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: (folderRoot as NSString).appendingPathComponent("personal/old-game/" + file))
}
let folderScan = FolderScan.scan(root: folderRoot, identity: ["Tester", "tester@example.com"])
expectEqual(folderScan.folders.map(\.path), ["AI-Interview", "demo", "personal", "work"], "main folders are found, graphify-out isn't one")
expectEqual(folderScan.looseFiles.sorted(), ["oms-sketch.pdf", "random.txt"], "loose files at the top are found")
expectEqual(folderScan.folders.first { $0.path == "work" }?.children.map(\.path), ["work/shop", "work/shop-copy"], "a group's repos are found")
expectEqual(folderScan.folders.first { $0.path == "demo" }?.repo?.hasOwnCommits, false, "a repo with no commits from the person is noticed")
expectEqual(folderScan.folders.first { $0.path == "AI-Interview" }?.repo?.hasOwnCommits, true, "the person's own repo is theirs")
expectEqual(FolderScan.detectedGroups(root: folderRoot), ["personal", "work"], "folders holding repos are groups")

let suggested = FolderScan.labels(saved: nil, scan: folderScan)
expectEqual(suggested.map(\.path), ["personal", "work", "AI-Interview", "demo"], "groups come first, then the rest by name")
let workLabel = suggested.first { $0.path == "work" }
check(workLabel?.purpose == .work && workLabel?.holdsProjects == true && workLabel?.isIncluded == true, "work/ is suggested as a Work group")
let demoLabel = suggested.first { $0.path == "demo" }
check(demoLabel?.purpose == .reference && demoLabel?.isIncluded == false, "someone else's repo is suggested as Reference, left out")
var savedFolders = FolderMap(folders: suggested)
savedFolders.folders[savedFolders.folders.firstIndex { $0.path == "AI-Interview" }!].note = "HR interviews for work"
expectEqual(FolderScan.labels(saved: savedFolders, scan: folderScan).first { $0.path == "AI-Interview" }?.note, "HR interviews for work", "saved labels win over suggestions")

let folderTips = TidyTips.tips(scan: folderScan, labels: suggested.map { label in var l = label; if l.path == "demo" { l.purpose = .other; l.isIncluded = true }; return l })
let tipIDs = Set(folderTips.map(\.id))
check(tipIDs.contains("loose:personal/shop-oms") && tipIDs.contains("loose"), "loose files are grouped by where they belong")
check(folderTips.contains { $0.id == "loose:personal/shop-oms" && $0.action == .move(paths: ["oms-sketch.pdf"], destinations: ["personal/shop-oms", "personal", "work"]) }, "a loose file's tip offers its project first, and never someone's repo")
try "copy".write(toFile: (folderRoot as NSString).appendingPathComponent("personal/shop-oms/oms-sketch.pdf"), atomically: true, encoding: .utf8)
check(TidyTips.tips(scan: folderScan, labels: suggested, root: folderRoot).first { $0.id == "copies:personal/shop-oms" }?.action == .reveal(paths: ["oms-sketch.pdf"]), "a loose file that's already in its project is shown as a copy, never moved or deleted")
try FileManager.default.removeItem(atPath: (folderRoot as NSString).appendingPathComponent("personal/shop-oms/oms-sketch.pdf"))
expectEqual(FolderScan.suggestedLabel(for: FolderInfo(path: "playbook", repo: nil, children: [], lastActive: nil)).name, "Playbook", "Graphitree's playbook copy is recognised")
check(folderTips.contains { $0.id == "others:demo" && $0.action == .label(path: "demo", purpose: .reference) }, "someone else's repo gets a Reference tip")
check(folderTips.contains { $0.id == "stale-in:personal" && $0.action == .leaveOut(paths: ["personal/old-game"]) }, "a project untouched for a year can be left out")
check(folderTips.contains { $0.id.hasPrefix("twice:") && $0.action == .leaveOut(paths: ["work/shop-copy"]) }, "the same repo cloned twice is noticed")
check(folderTips.contains { $0.id == "outside:AI-Interview" }, "a repo outside the groups gets a move tip")
let quietTips = TidyTips.tips(scan: folderScan, labels: suggested, leftOut: LeftOut(lines: [.init(project: "personal/old-game", pattern: ""), .init(project: "work/shop-copy", pattern: "")]))
check(!quietTips.contains { $0.id == "others:demo" } && !quietTips.contains { $0.id == "stale-in:personal" }, "labelled and left-out folders get no more tips")


let folderOut = URL(fileURLWithPath: (folderRoot as NSString).appendingPathComponent("graphify-out"))
let moved = try FolderMoves.move("oms-sketch.pdf", into: "personal/shop-oms", root: folderRoot, log: folderOut)
expectEqual(moved.to, "personal/shop-oms/oms-sketch.pdf", "a move is recorded with its new place")
check(FileManager.default.fileExists(atPath: (folderRoot as NSString).appendingPathComponent("personal/shop-oms/oms-sketch.pdf")), "the file moved")
try "again".write(toFile: (folderRoot as NSString).appendingPathComponent("oms-sketch.pdf"), atomically: true, encoding: .utf8)
check((try? FolderMoves.move("oms-sketch.pdf", into: "personal/shop-oms", root: folderRoot, log: folderOut)) == nil, "a move never replaces a file")
try FileManager.default.removeItem(atPath: (folderRoot as NSString).appendingPathComponent("oms-sketch.pdf"))
let undone = try FolderMoves.undoLast(root: folderRoot, log: folderOut)
check(undone?.from == moved.from && undone?.to == moved.to && FileManager.default.fileExists(atPath: (folderRoot as NSString).appendingPathComponent("oms-sketch.pdf")), "the last move can be undone")
expectEqual(FolderMoves.load(from: folderOut), [], "an undone move leaves the log")

try FolderFile.save(FolderMap(folders: suggested), to: folderOut)
expectEqual(FolderFile.load(from: folderOut)?.folders, suggested, "labels save and reload")
let labelledSource = GraphSource(outDirectory: folderOut)
expectEqual(labelledSource.scheme.groups, ["personal", "work"], "saved labels decide the groups")
expectEqual(labelledSource.scheme.area(ofProject: "demo")?.purpose, .reference, "saved labels decide the areas")

let sliceGraph = folderOut.appendingPathComponent("graph.json")
try #"{"directed":false,"nodes":[{"id":"a","source_file":"work/shop/a.ts"},{"id":"b","source_file":"work/shop/b.ts"},{"id":"c","source_file":"personal/shop-oms/c.ts"},{"id":"d","source_file":"workshop/d.ts"}],"links":[{"source":"a","target":"b"},{"source":"a","target":"c"}],"hyperedges":[{"nodes":["a","b","c"]},{"nodes":["a","c"]}]}"#.write(to: sliceGraph, atomically: true, encoding: .utf8)
try FileManager.default.createDirectory(at: folderOut.appendingPathComponent(FolderSlices.folderName), withIntermediateDirectories: true)
try "{}".write(to: folderOut.appendingPathComponent("folders/old-folder.json"), atomically: true, encoding: .utf8)
let sliceCounts = try FolderSlices.write(graph: sliceGraph, outDirectory: folderOut, folders: ["work", "personal"])
expectEqual(sliceCounts, ["work": 2, "personal": 1], "each folder's slice holds only its own nodes, not a lookalike folder's")
let workSlice = try JSONSerialization.jsonObject(with: Data(contentsOf: FolderSlices.url(for: "work", outDirectory: folderOut))) as? [String: Any]
expectEqual((workSlice?["links"] as? [[String: Any]])?.count, 1, "links leaving the folder are dropped")
expectEqual((workSlice?["hyperedges"] as? [[String: Any]])?.count, 1, "groups keep only members inside the folder")
check(!FileManager.default.fileExists(atPath: folderOut.appendingPathComponent("folders/old-folder.json").path), "slices for folders no longer kept are removed")
check(GraphCatalog.mapped([folderRoot], excluding: []).first?.name == (folderRoot as NSString).lastPathComponent, "a mapped folder shows in the graph list by its name")
check(GraphCatalog.mapped([folderRoot], excluding: [folderOut.standardizedFileURL.path]).isEmpty, "a graph already listed isn't listed twice")
try? FileManager.default.removeItem(atPath: folderRoot)

let guideOut = sceneWorkspace.source.outDirectory
try FolderFile.save(FolderMap(folders: [
    FolderLabel(path: "work", purpose: .work, note: "Client work for a shop", holdsProjects: true),
    FolderLabel(path: "personal", purpose: .personal, holdsProjects: true),
    FolderLabel(path: "demo", purpose: .reference, isIncluded: false),
]), to: guideOut)
let guideWithFolders = try sceneWorkspace.agentGuideText(findings: guideSnapshot.findings, overview: guideSnapshot.overview)
check(guideWithFolders.contains("## Folders"), "labelled folders get a section in the guide")
check(guideWithFolders.contains("- `work/` (Work): Client work for a shop. Each subfolder is a project."), "a folder's note and what's in it are in the guide")
check(guideWithFolders.contains("- `demo/` (Reference): Someone else's code. Read it for reference only") && guideWithFolders.contains("Left out of the index."), "reference folders are explained and marked left out")
for name in [FolderFile.fileName] { try? FileManager.default.removeItem(at: guideOut.appendingPathComponent(name)) }
// MARK: - Keeping fresh

let pendingDocs = DocsEstimate(files: [
    PendingDoc(path: "/r/personal/a/README.md", kind: "document", tokens: 30_000),
    PendingDoc(path: "/r/personal/a/docs/b.md", kind: "document", tokens: 10_000),
    PendingDoc(path: "/r/work/c/spec.pdf", kind: "paper", tokens: 20_000),
], cached: 2, code: 40, chunks: 2)
expectEqual(pendingDocs.contentTokens, 60_000, "an estimate adds up graphify's own per-file counts")
expectEqual(pendingDocs.byProject(root: "/r", scheme: ProjectScheme(singleRepoName: nil)).map(\.project), ["personal/a", "work/c"], "the most expensive projects come first")
let plainCost = DocsCost.estimate(pendingDocs, backend: "claude-cli")
expectEqual(plainCost.inputTokens, 60_000 + 2 * 45_000, "Claude Code's own context is counted once per call")
check(DocsCost.estimate(pendingDocs, backend: "openai").inputTokens < plainCost.inputTokens, "API backends cost less per call")
expectEqual(DocsCost.estimate(DocsEstimate(), backend: "claude-cli"), DocsCost(inputTokens: 0, outputTokens: 0, minutes: 0), "nothing to read costs nothing")
let pastRun = DocsRun(date: .now, backend: "claude-cli", files: 3, estimatedInput: 100_000, actualInput: 200_000, actualOutput: 50_000, seconds: 600)
expectEqual(DocsCost.estimate(pendingDocs, backend: "claude-cli", history: [pastRun]).inputTokens, 2 * plainCost.inputTokens, "past passes that cost double make the next estimate double")
expectEqual(DocsCost.estimate(pendingDocs, backend: "openai", history: [pastRun]).inputTokens, DocsCost.estimate(pendingDocs, backend: "openai").inputTokens, "another backend's history doesn't count")
expectEqual(plainCost.minutes, 2 * 8 + 3, "Claude Code's calls run one after another")
expectEqual(DocsCost.estimate(pendingDocs, backend: "openai").minutes, 1 * 3 + 3, "API calls run up to four at once")
expectEqual(DocsCost.estimate(pendingDocs, backend: "claude-cli", history: [pastRun]).minutes, 10, "a finished pass's pace per file sets the time: 200 s a file, 3 files")
let cancelledRun = DocsRun(date: .now, backend: "claude-cli", files: 300, estimatedInput: 100_000, actualInput: nil, actualOutput: nil, seconds: 60)
expectEqual(DocsCost.estimate(pendingDocs, backend: "claude-cli", history: [cancelledRun]).minutes, plainCost.minutes, "a pass that never finished doesn't set the pace")
expectEqual(DocsCost(inputTokens: 0, outputTokens: 0, minutes: 75).duration, "75 minutes", "under an hour and a half reads in minutes")
expectEqual(DocsCost(inputTokens: 0, outputTokens: 0, minutes: 436).duration, "7.5 hours", "longer reads in half hours")
expectEqual(DocsCost(inputTokens: 0, outputTokens: 0, minutes: 400).duration, "6.5 hours", "400 minutes rounds to the nearest half hour")
expectEqual(DocsCost(inputTokens: 0, outputTokens: 0, minutes: 120).duration, "2 hours", "whole hours drop the decimal")
let quietStart = Date(timeIntervalSince1970: 0)
let quiet = GraphRebuilder.QuietClock(start: quietStart)
check(quiet.minutesToReport(at: quietStart.addingTimeInterval(150)) == nil, "two quiet minutes say nothing")
expectEqual(quiet.minutesToReport(at: quietStart.addingTimeInterval(190)), 3, "three quiet minutes are reported")
check(quiet.minutesToReport(at: quietStart.addingTimeInterval(250)) == nil, "the same quiet stretch isn't reported every minute")
expectEqual(quiet.minutesToReport(at: quietStart.addingTimeInterval(370)), 6, "it reports again three minutes later")
quiet.heard(at: quietStart.addingTimeInterval(400))
check(quiet.minutesToReport(at: quietStart.addingTimeInterval(500)) == nil, "graphify's output starts the clock again")
expectEqual(BuildChoice.environment(forCodingBackend: "claude-cli")["GRAPHIFY_API_TIMEOUT"], "1800", "Claude Code calls get 30 minutes before graphify gives up on them")
check(BuildChoice.environment(forCodingBackend: "codex").isEmpty, "other coding tools keep graphify's defaults")
check(DocsRunLog.reportedTokens(in: "chunk 4/4 done\n[graphify extract] tokens: 917,683 in / 256,092 out, est. cost") ?? (0, 0) == (917_683, 256_092), "graphify's reported tokens are read from its log")
check(DocsRunLog.reportedTokens(in: "no tokens here") == nil, "a log without a count has none")
let runLogURL = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-runs-\(UUID().uuidString).json")
for _ in 0..<55 { DocsRunLog.append(pastRun, to: runLogURL) }
expectEqual(DocsRunLog.load(from: runLogURL).count, 50, "the run log keeps the last fifty passes")
try? FileManager.default.removeItem(at: runLogURL)

var gmt = Calendar(identifier: .gregorian)
gmt.timeZone = TimeZone(identifier: "UTC")!
func utc(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
var nightly = FreshnessSettings(docs: .nightly, hour: 2)
check(nightly.isDocsPassDue(now: utc("2026-11-13T10:00:00Z"), calendar: gmt), "a nightly pass that never ran is due")
nightly.lastDocsPass = utc("2026-11-13T02:05:00Z")
check(!nightly.isDocsPassDue(now: utc("2026-11-13T10:00:00Z"), calendar: gmt), "after tonight's pass, nothing is due until tomorrow")
check(nightly.isDocsPassDue(now: utc("2026-11-14T02:00:30Z"), calendar: gmt), "the next night's slot makes it due again")
nightly.lastDocsPass = utc("2026-11-10T02:00:00Z")
expectEqual(nightly.lastSlot(before: utc("2026-11-13T01:00:00Z"), calendar: gmt), utc("2026-11-12T02:00:00Z"), "a slot missed while the Mac slept is caught up")
let weekly = FreshnessSettings(docs: .weekly, hour: 9, weekday: 2, lastDocsPass: utc("2026-11-09T09:30:00Z"))
check(!weekly.isDocsPassDue(now: utc("2026-11-13T10:00:00Z"), calendar: gmt), "a weekly pass waits a week")
check(weekly.isDocsPassDue(now: utc("2026-11-16T09:01:00Z"), calendar: gmt), "the next Monday it's due")
check(!FreshnessSettings().isDocsPassDue(now: .now), "with no schedule, nothing is ever due")
let freshDefaults = checkSuite("fresh")
var savedFreshness = FreshnessSettings(updatesCodeOnChange: true, docs: .weekly, askAboveTokens: 500_000)
savedFreshness.save(freshDefaults)
expectEqual(FreshnessSettings.load(freshDefaults), savedFreshness, "freshness settings save and reload")

check(ChangeFilter.matters("/r/personal/a/src/x.ts", root: "/r"), "a code change matters")
check(!ChangeFilter.matters("/r/graphify-out/graph.json", root: "/r"), "graphify's own output doesn't")
check(!ChangeFilter.matters("/r/personal/a/node_modules/y/index.js", root: "/r"), "installed packages don't")
check(!ChangeFilter.matters("/r/personal/a/.git/index", root: "/r") && !ChangeFilter.matters("/r/.DS_Store", root: "/r"), "git and hidden files don't")
check(!ChangeFilter.matters("/elsewhere/a.ts", root: "/r"), "changes outside the root don't")
expectEqual(QuietUpdateInterval.allCases.map(\.seconds), [3600, 6 * 3600, 12 * 3600, 24 * 3600], "quiet updates can be an hour, 6, 12 or 24 hours apart")
expectEqual(FreshnessSettings().quietInterval, .hourly, "an hour apart unless chosen otherwise")
let olderFreshness = try JSONDecoder().decode(FreshnessSettings.self, from: Data(#"{"updatesCodeOnChange":true}"#.utf8))
check(olderFreshness.quietInterval == .hourly && olderFreshness.lastQuietStart == nil, "settings saved before the choice existed take the hour")
let unknownInterval = try JSONDecoder().decode(FreshnessSettings.self, from: Data(#"{"updatesCodeOnChange":true,"quietInterval":5}"#.utf8))
check(unknownInterval.updatesCodeOnChange && unknownInterval.quietInterval == .hourly, "an interval this version doesn't know falls back to the hour and keeps the rest")
var dailyFreshness = FreshnessSettings(updatesCodeOnChange: true)
dailyFreshness.quietInterval = .daily
dailyFreshness.lastQuietStart = utc("2026-11-30T09:00:00Z")
dailyFreshness.save(freshDefaults)
expectEqual(FreshnessSettings.load(freshDefaults), dailyFreshness, "the chosen interval and the last quiet start survive a relaunch")

let paceNow = utc("2026-11-30T12:00:00Z")
func paceDue(changed: TimeInterval?, interval: QuietUpdateInterval = .hourly, lastStart: TimeInterval? = nil, graphWritten: TimeInterval? = nil,
             lowPower: Bool = false, thermal: ProcessInfo.ThermalState = .nominal) -> Bool {
    QuietUpdatePace.isDue(now: paceNow, changedAt: changed.map { paceNow.addingTimeInterval(-$0) }, interval: interval,
                          lastStart: lastStart.map { paceNow.addingTimeInterval(-$0) }, graphWritten: graphWritten.map { paceNow.addingTimeInterval(-$0) },
                          lowPowerMode: lowPower, thermalState: thermal)
}
check(!paceDue(changed: nil, graphWritten: 5 * 3600), "with no change, no quiet update")
check(!paceDue(changed: 30, graphWritten: 5 * 3600), "a change waits a minute and a half for the edits to settle")
check(paceDue(changed: 120, graphWritten: 5 * 3600), "then runs when the interval has passed")
check(!paceDue(changed: 120, graphWritten: 30 * 60), "a graph written half an hour ago holds an hourly update")
check(!paceDue(changed: 120, interval: .sixHours, lastStart: 5 * 3600, graphWritten: 8 * 3600), "a quiet update five hours ago holds a six-hourly one, though the graph is older")
check(paceDue(changed: 120, interval: .sixHours, lastStart: 7 * 3600, graphWritten: 8 * 3600), "seven hours on, it runs")
check(!paceDue(changed: 120, interval: .daily, lastStart: 30 * 3600, graphWritten: 2 * 3600), "a rebuild by hand two hours ago holds a daily update")
check(!paceDue(changed: 120, graphWritten: 5 * 3600, lowPower: true), "Low Power Mode holds them")
check(!paceDue(changed: 120, graphWritten: 5 * 3600, thermal: .serious), "so does a hot Mac")
check(paceDue(changed: 120, thermal: .fair), "a graph never written, with no quiet update yet, doesn't hold one")
expectEqual(QuietUpdatePace.nextAllowed(interval: .twelveHours, lastStart: utc("2026-11-30T01:00:00Z"), graphWritten: utc("2026-11-30T03:00:00Z")),
            utc("2026-11-30T15:00:00Z"), "the next one is a full interval after the later of the two")
expectEqual(QuietUpdatePace.sentence(next: paceNow.addingTimeInterval(-60), now: paceNow, calendar: gmt), "Next one when code changes",
            "an interval that's passed waits only for a change")
let laterToday = QuietUpdatePace.sentence(next: paceNow.addingTimeInterval(3600), now: paceNow, calendar: gmt)
let tomorrow = QuietUpdatePace.sentence(next: paceNow.addingTimeInterval(20 * 3600), now: paceNow, calendar: gmt)
check(laterToday.hasPrefix("Next one after ") && laterToday.hasSuffix(", if code changed") && laterToday.contains("1"), "a later time today names the time: \(laterToday)")
check(tomorrow.contains("Tue") && !laterToday.contains("Mon"), "a time on another day names the day too: \(tomorrow)")

let agentArguments = UpdateAgent.arguments(cli: "/Applications/Graphitree.app/Contents/MacOS/graphitree-cli", graphify: "/Users/a b/.local/bin/graphify", root: "/Users/a b/Documents/GitHub")!
let agentText = UpdateAgent.plist(arguments: agentArguments, home: "/Users/a b")
let agentPlist = try PropertyListSerialization.propertyList(from: Data(agentText.utf8), format: nil) as? [String: Any]
expectEqual(agentPlist?["Label"] as? String, UpdateAgent.label, "the background job is a valid property list")
expectEqual(agentPlist?["ProgramArguments"] as? [String], ["/Applications/Graphitree.app/Contents/MacOS/graphitree-cli", "background", "--update", "/Users/a b/Documents/GitHub"], "the job runs Graphitree's command itself, so macOS asks about Documents for it and not for the shell")
expectEqual(UpdateAgent.arguments(cli: "/x/graphitree-cli", graphify: nil, root: nil), ["/x/graphitree-cli", "background"], "backups alone run without an update")
let shellOnly = UpdateAgent.arguments(cli: nil, graphify: "/Users/a b/.local/bin/graphify", root: "/Users/a b/Documents/GitHub")
check(shellOnly?.last?.hasPrefix("pgrep -f 'graphify (update|extract|label)' >/dev/null ||") == true && shellOnly?.last?.hasSuffix("update '/Users/a b/Documents/GitHub'") == true, "without the command line, the job updates through the shell, waiting for a busy graphify and quoting paths with spaces")
check(UpdateAgent.arguments(cli: nil, graphify: nil, root: nil) == nil, "with nothing to do there's no job")
expectEqual(agentPlist?["StartInterval"] as? Int, UpdateAgent.interval, "the job runs every few hours")
let jobHome = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-agent-\(UUID().uuidString)").path
try FileManager.default.createDirectory(atPath: jobHome + "/Library/LaunchAgents", withIntermediateDirectories: true)
try agentText.write(to: UpdateAgent.plistURL(home: jobHome), atomically: true, encoding: .utf8)
expectEqual(UpdateAgent.installedArguments(home: jobHome), agentArguments, "the installed job's arguments read back")
expectEqual(UpdateAgent.installedRoot(home: jobHome), "/Users/a b/Documents/GitHub", "and so does the root it updates")
try UpdateAgent.plist(arguments: shellOnly!, home: jobHome).write(to: UpdateAgent.plistURL(home: jobHome), atomically: true, encoding: .utf8)
expectEqual(UpdateAgent.installedRoot(home: jobHome), "/Users/a b/Documents/GitHub", "an older shell job's root reads back from its command")
try? FileManager.default.removeItem(atPath: jobHome)

// The watcher reports real file changes.
let watchedRoot = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-watch-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: watchedRoot.appendingPathComponent("personal/app"), withIntermediateDirectories: true)
let sawChange = DispatchSemaphore(value: 0)
let changeLock = NSLock()
var changedPaths: [String] = []
let watcher = FolderWatcher(root: watchedRoot.path, latency: 0.5) { paths in
    changeLock.lock()
    changedPaths += paths
    changeLock.unlock()
    if paths.contains(where: { ChangeFilter.matters($0, root: watchedRoot.path) }) { sawChange.signal() }
}
Thread.sleep(forTimeInterval: 1)
try "export const b = 2\n".write(to: watchedRoot.appendingPathComponent("personal/app/b.ts"), atomically: true, encoding: .utf8)
let watchResult = sawChange.wait(timeout: .now() + 15)
if watchResult != .success { changeLock.lock(); print("watcher saw:", changedPaths.prefix(5), "root:", watchedRoot.path); changeLock.unlock() }
check(watchResult == .success, "the watcher notices a code change")
watcher.stop()
try? FileManager.default.removeItem(at: watchedRoot)

// The probe runs graphify's own code, so it's checked against the installed graphify.
let graphifyLauncher = FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin/graphify"
if let head = try? String(contentsOfFile: graphifyLauncher, encoding: .utf8).split(separator: "\n").first, head.hasPrefix("#!") {
    let python = String(head.dropFirst(2)).trimmingCharacters(in: .whitespaces)
    let probeRoot = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-probe-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: probeRoot.appendingPathComponent("notes"), withIntermediateDirectories: true)
    try String(repeating: "A design note about toasts and drawers. ", count: 200).write(to: probeRoot.appendingPathComponent("notes/design.md"), atomically: true, encoding: .utf8)
    try "export const a = 1\n".write(to: probeRoot.appendingPathComponent("notes/a.ts"), atomically: true, encoding: .utf8)
    do {
        let probed = try DocsEstimator.run(python: python, root: probeRoot.path, outDirectory: probeRoot.appendingPathComponent("graphify-out"))
        expectEqual(probed.files.map { ($0.path as NSString).lastPathComponent }, ["design.md"], "graphify's own rules pick the doc, not the code")
        check(probed.code == 1 && probed.chunks == 1 && probed.contentTokens > 1_000, "the probe counts code, chunks and tokens")
    } catch {
        check(false, "the docs probe runs on the installed graphify: \(error.localizedDescription)")
    }
    try? FileManager.default.removeItem(at: probeRoot)
}

// MARK: - Picks, the command line and MCP

var pickBook = Playbook()
pickBook.libraries = [
    PlaybookLibrary(name: "Sonner", task: "Toasts", purpose: "An opinionated toast component for React.", verified: true),
    PlaybookLibrary(name: "Vaul", task: "Drawers", purpose: "A drawer for React, mainly mobile bottom sheets.", health: "Unmaintained."),
    PlaybookLibrary(name: "cmdk", task: "Command menu", purpose: "A command palette for React."),
    PlaybookLibrary(name: "React Hook Form", task: "Forms", purpose: "Performant forms with easy validation."),
]
pickBook.stack["web"] = StackAnswer(choices: ["Vite + React"])
pickBook.habits["never"] = "Don't add dependencies silently."
check(PlaybookPicks.terms(for: "toast notifications").contains("snackbar"), "a job's synonyms are searched too")
expectEqual(PlaybookPicks.find("notifications", in: pickBook).first?.library.name, "Sonner", "\"notifications\" finds the toast library")
expectEqual(PlaybookPicks.find("command palette", in: pickBook).first?.library.name, "cmdk", "\"command palette\" finds the command menu")
expectEqual(PlaybookPicks.find("form validation", in: pickBook).first?.library.name, "React Hook Form", "\"form validation\" finds the forms library")
expectEqual(PlaybookPicks.find("bottom sheet", in: pickBook).first?.library.name, "Vaul", "a library to avoid is still found")
check(PlaybookPicks.answer("bottom sheet", in: pickBook).contains("avoid for new work") && PlaybookPicks.answer("bottom sheet", in: pickBook).contains("Ask the owner before picking a replacement"), "a pick to avoid says so, and to ask first")
check(PlaybookPicks.find("payments", in: pickBook).isEmpty && PlaybookPicks.answer("payments", in: pickBook).contains("no pick for \"payments\""), "a job with no pick says so and lists what's covered")
check(PlaybookPicks.answer("toasts", in: pickBook).hasPrefix("Sonner (Toasts)\n"), "a verified pick has no draft mark")
check(PlaybookPicks.stackText(pickBook).contains("- Web framework: Vite + React"), "the stack reads as a list")
check(PlaybookPicks.habitsText(pickBook).contains("Never do:\nDon't add dependencies silently."), "how the owner works reads under each prompt")

let toolsOut = sceneWorkspace.source.outDirectory
try PlaybookFile.save(pickBook, to: toolsOut)
let graphitreeTools = GraphitreeTools(source: sceneWorkspace.source, cwd: "/")
let server = MCPServer(tools: graphitreeTools)
let initReply = server.handle(line: #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{}}}"#)
check(initReply?.contains(#""protocolVersion":"2025-03-26""#) == true && initReply?.contains(#""name":"graphitree""#) == true, "the server agrees the client's protocol version")
check(server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil, "notifications get no answer")
check(server.handle(line: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)?.contains(#""name":"find_pick""#) == true, "tools are listed")
let pickReply = server.handle(["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "find_pick", "arguments": ["job": "snackbar"]]])
let pickContent = ((pickReply?["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first?["text"] as? String
check(pickContent?.hasPrefix("Sonner") == true && (pickReply?["result"] as? [String: Any])?["isError"] as? Bool == false, "find_pick answers through MCP")
let missingArgument = server.handle(["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "find_pick", "arguments": [:]]])
expectEqual((missingArgument?["result"] as? [String: Any])?["isError"] as? Bool, true, "a missing argument is a tool error, not a crash")
expectEqual((server.handle(["jsonrpc": "2.0", "id": 5, "method": "nope"])?["error"] as? [String: Any])?["code"] as? Int, -32601, "unknown methods are refused")
check(server.handle(line: "not json")?.contains("-32700") == true, "bad JSON gets a parse error")
for name in [PlaybookFile.markdownName, PlaybookFile.jsonName] { try? FileManager.default.removeItem(at: toolsOut.appendingPathComponent(name)) }

let locatorRoot = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-locate-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: locatorRoot.appendingPathComponent("graphify-out"), withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: locatorRoot.appendingPathComponent("work/app/src"), withIntermediateDirectories: true)
try "{}".write(to: locatorRoot.appendingPathComponent("graphify-out/graph.json"), atomically: true, encoding: .utf8)
try "{}".write(to: locatorRoot.appendingPathComponent("graphify-out/playbook.json"), atomically: true, encoding: .utf8)
expectEqual(GraphLocator.outDirectory(cwd: locatorRoot.appendingPathComponent("work/app/src").path)?.standardizedFileURL, locatorRoot.appendingPathComponent("graphify-out").standardizedFileURL, "the nearest graph above the working folder is used")
expectEqual(GraphLocator.outDirectory(explicit: locatorRoot.path)?.standardizedFileURL, locatorRoot.appendingPathComponent("graphify-out").standardizedFileURL, "--graph accepts the folder that holds graphify-out")
try? FileManager.default.removeItem(at: locatorRoot)

let commandHome = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-cmd-\(UUID().uuidString)").path
try CommandLineTool.link(to: "/Applications/Graphitree.app/Contents/MacOS/graphitree-cli", home: commandHome)
expectEqual(CommandLineTool.linkTarget(home: commandHome), "/Applications/Graphitree.app/Contents/MacOS/graphitree-cli", "the command is linked into ~/.local/bin")
try CommandLineTool.link(to: "/elsewhere/graphitree-cli", home: commandHome)
expectEqual(CommandLineTool.linkTarget(home: commandHome), "/elsewhere/graphitree-cli", "linking again points at the new copy")
CommandLineTool.unlink(home: commandHome)
check(CommandLineTool.linkTarget(home: commandHome) == nil, "the link can be removed")
try "#!/bin/sh\n".write(toFile: CommandLineTool.linkPath(home: commandHome), atomically: true, encoding: .utf8)
check((try? CommandLineTool.link(to: "/x/graphitree-cli", home: commandHome)) == nil, "someone else's graphitree command is never replaced")
try? FileManager.default.removeItem(atPath: commandHome)

var commandGuide = AgentGuide.Inputs(root: "/r", projects: [], otherProjects: 0, visibleItems: 1, traps: [], generatedAt: .now)
commandGuide.playbookPath = "/r/graphify-out/PLAYBOOK.md"
commandGuide.playbookSummary = ["- Toasts: Sonner"]
check(!AgentGuide.text(commandGuide).contains("graphitree pick"), "without the command, the guide doesn't mention it")
commandGuide.command = "graphitree"
check(AgentGuide.text(commandGuide).contains("`graphitree pick <job>`"), "with the command, the guide offers it")
check(AgentGuide.text(commandGuide).contains("Graphitree's MCP tools"), "the guide names Graphitree's MCP tools")

// MARK: - Pointers in repos

let pointerRepo = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-pointer-\(UUID().uuidString)").path
try FileManager.default.createDirectory(atPath: pointerRepo, withIntermediateDirectories: true)
let pointerBlock = RepoPointer.block(playbook: pickBook, folder: FolderLabel(path: "work", purpose: .work, note: "Client work for a shop"), hasCommand: true)
check(pointerBlock.hasPrefix(RepoPointer.startMarker) && pointerBlock.hasSuffix(RepoPointer.endMarker), "the pointer is marked so it can be found again")
check(pointerBlock.contains("This repo is in the owner's Work folder: Client work for a shop.") && pointerBlock.contains("- Toasts: Sonner") && pointerBlock.contains("`graphitree pick <job>`"), "the pointer carries the folder's purpose, the picks and the command")
expectEqual(RepoPointer.targetFile(repo: pointerRepo), pointerRepo + "/AGENTS.md", "a repo without instructions gets AGENTS.md")
try "# Claude\nRules.\n".write(toFile: pointerRepo + "/CLAUDE.md", atomically: true, encoding: .utf8)
expectEqual(RepoPointer.targetFile(repo: pointerRepo), pointerRepo + "/CLAUDE.md", "a repo with only CLAUDE.md gets it there")
try "# Agents\nOur rules.\n".write(toFile: pointerRepo + "/AGENTS.md", atomically: true, encoding: .utf8)
expectEqual(RepoPointer.targetFile(repo: pointerRepo), pointerRepo + "/AGENTS.md", "AGENTS.md wins when both exist")
expectEqual(RepoPointer.status(repo: pointerRepo, block: pointerBlock), .none, "no pointer at first")
try RepoPointer.write(pointerBlock, repo: pointerRepo)
let withPointer = try String(contentsOfFile: pointerRepo + "/AGENTS.md", encoding: .utf8)
check(withPointer.hasPrefix("# Agents\nOur rules.\n\n" + RepoPointer.startMarker), "the pointer goes after what's there")
expectEqual(RepoPointer.status(repo: pointerRepo, block: pointerBlock), .current, "a fresh pointer is current")
let laterBlock = RepoPointer.block(playbook: Playbook(), folder: nil, hasCommand: false)
expectEqual(RepoPointer.status(repo: pointerRepo, block: laterBlock), .outdated, "a changed playbook makes the pointer out of date")
try RepoPointer.write(laterBlock, repo: pointerRepo)
let updatedPointer = try String(contentsOfFile: pointerRepo + "/AGENTS.md", encoding: .utf8)
check(updatedPointer.components(separatedBy: RepoPointer.startMarker).count == 2 && !updatedPointer.contains("Sonner"), "updating replaces the block instead of adding another")
try RepoPointer.remove(repo: pointerRepo)
expectEqual(try String(contentsOfFile: pointerRepo + "/AGENTS.md", encoding: .utf8), "# Agents\nOur rules.\n", "removing leaves the file as it was")
expectEqual(try String(contentsOfFile: pointerRepo + "/CLAUDE.md", encoding: .utf8), "# Claude\nRules.\n", "the other file is never touched")
try FileManager.default.removeItem(atPath: pointerRepo + "/AGENTS.md")
try FileManager.default.removeItem(atPath: pointerRepo + "/CLAUDE.md")
try RepoPointer.write(pointerBlock, repo: pointerRepo)
try RepoPointer.remove(repo: pointerRepo)
check(!FileManager.default.fileExists(atPath: pointerRepo + "/AGENTS.md"), "an AGENTS.md Graphitree created is removed with its pointer")
try? FileManager.default.removeItem(atPath: pointerRepo)

// MARK: - Sessions, insights and learning

let sessionFolder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-sessions-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: sessionFolder.appendingPathComponent("-Users-a-GitHub"), withIntermediateDirectories: true)
let sessionLines: [[String: Any]] = [
    ["type": "user", "timestamp": "2026-11-10T10:00:00.000Z", "cwd": "/r/personal/shop", "message": ["role": "user", "content": "Please explain changes in plain language, not jargon."]],
    ["type": "user", "timestamp": "2026-11-10T10:01:00.000Z", "cwd": "/r/personal/shop", "message": ["role": "user", "content": "<task-notification>done</task-notification>"]],
    ["type": "user", "timestamp": "2026-11-10T10:02:00.000Z", "cwd": "/r/work/portal", "message": ["role": "user", "content": [["type": "text", "text": "Use Supabase for this one."]]]],
    ["type": "assistant", "timestamp": "2026-11-10T10:03:00.000Z", "cwd": "/r/work/portal", "message": ["role": "assistant", "content": [
        ["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "cd /r && graphify query \"where are payments handled\" --graph graphify-out/graph.json"]],
    ]]],
    ["type": "user", "timestamp": "2026-11-10T10:03:05.000Z", "cwd": "/r/work/portal", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t1", "content": "Graph: x (10 nodes) | 0 nodes found"]]]],
    ["type": "assistant", "timestamp": "2026-11-10T10:04:00.000Z", "cwd": "/r/personal/shop", "message": ["role": "assistant", "content": [
        ["type": "tool_use", "id": "t2", "name": "Bash", "input": ["command": "graphitree pick date picker"]],
        ["type": "tool_use", "id": "t3", "name": "Bash", "input": ["command": "npm i sonner zod@3 -D @types/node\nnpm run dev"]],
        ["type": "tool_use", "id": "t4", "name": "Bash", "input": ["command": "npm i -g @openai/codex && pip install -r requirements.txt"]],
    ]]],
    ["type": "user", "timestamp": "2026-11-10T10:04:05.000Z", "cwd": "/r/personal/shop", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t2", "content": [["type": "text", "text": "The owner's playbook has no pick for \"date picker\"."]]]]]],
    ["type": "user", "timestamp": "2025-01-01T10:00:00.000Z", "cwd": "/r", "message": ["role": "user", "content": "An old message that's out of range."]],
]
let sessionText = try sessionLines.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n") + "\n"
try sessionText.write(to: sessionFolder.appendingPathComponent("-Users-a-GitHub/s1.jsonl"), atomically: true, encoding: .utf8)
let sessions = SessionReader.scan(folder: sessionFolder, since: utc("2026-11-01T00:00:00Z"))
expectEqual(sessions.messages.map(\.text).sorted(), ["Please explain changes in plain language, not jargon.", "Use Supabase for this one."], "only the person's own typed messages are kept, in range")
expectEqual(sessions.questions.map(\.kind), ["pick", "query"], "graph questions from graphify and graphitree are found, newest first")
expectEqual(sessions.questions.first { $0.kind == "query" }?.found, 0, "an empty graph answer is noticed")
expectEqual(sessions.questions.first { $0.kind == "pick" }?.found, 0, "a missing pick is noticed")
expectEqual(Set(sessions.installs.map(\.name)), ["sonner", "zod", "@types/node"], "packages are read without versions, flags, the next line or global installs")
expectEqual(SessionReader.question(in: "graphitree ask \"render a map\" --all")?.question, "render a map", "a graphitree question drops its options")
expectEqual(SessionReader.packages(in: "uv add httpx[http2] 'pydantic>=2'"), ["httpx", "pydantic"], "Python extras and versions are dropped")
expectEqual(SessionReader.foundCount(in: "Graph: x | 191 nodes found"), 191, "graphify's node count is read")

let usageURL = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-usage-\(UUID().uuidString).jsonl")
var loggingTools = GraphitreeTools(source: sceneWorkspace.source, cwd: "/r/personal/shop")
loggingTools.usageLog = usageURL
loggingTools.via = "mcp"
_ = loggingTools.pick("payments")
let logged = UsageLog.load(since: .distantPast, from: usageURL)
check(logged.count == 1 && logged[0].tool == "pick" && logged[0].found == 0 && logged[0].via == "mcp", "a pick is logged with what it found")
UsageLog.clear(usageURL)
expectEqual(UsageLog.load(since: .distantPast, from: usageURL), [], "the log can be cleared")

var insightBook = Playbook()
insightBook.libraries = [PlaybookLibrary(name: "Sonner", install: "npm i sonner")]
let events = [
    UsageEvent(date: utc("2026-11-11T00:00:00Z"), via: "cli", tool: "pick", query: "Date Picker", found: 0, cwd: "/r/work/portal"),
    UsageEvent(date: utc("2026-11-12T00:00:00Z"), via: "mcp", tool: "ask", query: "where are payments handled", found: 0, cwd: "/r/work/portal"),
]
let insights = UsageInsights.build(events: events, sessions: sessions, playbook: insightBook, root: "/r", scheme: ProjectScheme(singleRepoName: nil))
expectEqual(insights.questions, 2, "graph questions count both sessions and Graphitree's log")
expectEqual(insights.emptyQuestions, ["where are payments handled"], "an empty question is listed once")
expectEqual(insights.missingPicks.first, UsageInsights.Count(name: "date picker", count: 2), "missing picks are counted across both sources")
expectEqual(insights.projects.first?.name, "work/portal", "questions are counted per project")
expectEqual(insights.unlistedPackages.map(\.name), ["zod"], "packages already in the playbook, and types, aren't suggested")

let digest = SessionDigest.make(sessions, root: "/r", scheme: ProjectScheme(singleRepoName: nil))
check(digest.contains("- [personal/shop] Please explain changes in plain language") && digest.contains("Packages installed in those sessions"), "the digest groups the person's words by project, with installs")
check(SessionDigest.make(sessions, root: "/r", scheme: ProjectScheme(singleRepoName: nil), maxCharacters: 60).components(separatedBy: "\n- [").count <= 2, "the digest stays within its size")
check(PlaybookChat.instructions(playbook: insightBook, scan: nil, searchesWeb: false, asksForJSON: false, extraContext: "EXTRA").hasSuffix("EXTRA"), "the chat can be given the digest for one message")
try? FileManager.default.removeItem(at: sessionFolder)

let checkedLibrary = PlaybookLibrary(name: "Vaul", install: "npm i vaul", health: "Maintained.")
let quietLibrary = PlaybookLibrary(name: "Sonner", install: "npm i sonner", health: "Maintained, 2026.")
let checkDrafts: [UUID: LibraryDraft] = [
    checkedLibrary.id: LibraryDraft(name: "Vaul", url: "", task: "", purpose: "", useWhen: "", avoidWhen: "", install: "npm i vaul", platforms: "", health: "Unmaintained since 2025."),
    quietLibrary.id: LibraryDraft(name: "Sonner", url: "", task: "", purpose: "", useWhen: "", avoidWhen: "", install: "npm i sonner", platforms: "", health: "Maintained, v2.1, 2026."),
]
let checkChanges = PlaybookCheck.changes(for: [checkedLibrary, quietLibrary], drafts: checkDrafts)
expectEqual(checkChanges.map { $0.library?.name }, ["Vaul"], "only libraries whose status changed are flagged")
check(checkChanges.first?.reason.contains("now looks unmaintained") == true, "the check says why")

var layered = Playbook()
layered.stack["backend"] = StackAnswer(choices: ["NestJS"])
layered.stack["web"] = StackAnswer(choices: ["Vite + React"])
layered.folderStacks = ["work": ["backend": StackAnswer(choices: ["Supabase"])]]
expectEqual(layered.stack(for: "work")["backend"]?.choices, ["Supabase"], "a folder's own answer replaces the default inside it")
expectEqual(layered.stack(for: "work")["web"]?.choices, ["Vite + React"], "a folder follows the defaults it doesn't change")
expectEqual(layered.stack(for: "personal")["backend"]?.choices, ["NestJS"], "other folders keep the defaults")
check(PlaybookFile.markdown(layered).contains("### In `work/`\n\nThese replace the defaults above for work in this folder.\n\n- **Back end:** Supabase"), "the playbook lists a folder's own answers")
check(PlaybookFile.guideSummary(layered).contains("- In `work/`, instead: Back end: Supabase"), "the guide mentions a folder's own answers")
check(PlaybookPicks.stackText(layered, folder: "work").contains("- Back end: Supabase (for work/)"), "the stack for a folder marks its own answers")
check(RepoPointer.block(playbook: layered, folder: FolderLabel(path: "work", purpose: .work), hasCommand: false).contains("- Back end: Supabase") && !RepoPointer.block(playbook: layered, folder: FolderLabel(path: "work", purpose: .work), hasCommand: false).contains("NestJS"), "a repo's pointer uses its folder's stack")
let oldPlaybookFolder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-oldbook-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: oldPlaybookFolder, withIntermediateDirectories: true)
try #"{"version":1,"libraries":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","name":"Sonner","url":"","task":"","purpose":"","useWhen":"","avoidWhen":"","install":"","platforms":"","health":"","verified":false,"drafted":false,"notes":""}],"stack":{},"habits":{}}"#.write(to: oldPlaybookFolder.appendingPathComponent(PlaybookFile.jsonName), atomically: true, encoding: .utf8)
expectEqual(PlaybookFile.load(from: oldPlaybookFolder).libraries.map(\.name), ["Sonner"], "a playbook saved before folder stacks still loads")
try? FileManager.default.removeItem(at: oldPlaybookFolder)
let oldFreshness = checkSuite("oldfresh")
oldFreshness.set(Data(#"{"docs":"nightly","hour":3}"#.utf8), forKey: FreshnessSettings.defaultsKey)
let loadedFreshness = FreshnessSettings.load(oldFreshness)
check(loadedFreshness.docs == .nightly && loadedFreshness.hour == 3 && !loadedFreshness.checksLibrariesMonthly && loadedFreshness.askAboveTokens == 150_000, "settings saved by an older version keep their values and gain defaults")
check(FreshnessSettings(checksLibrariesMonthly: true).isLibraryCheckDue(now: .now) && !FreshnessSettings(checksLibrariesMonthly: true, lastLibraryCheck: .now).isLibraryCheckDue(now: .now), "the library check is due a month after the last one")

// MARK: - Orphaned rules and single repos

try orphanedRuleChecks()
try singleRepoGraphChecks()

// MARK: - Application Support

let supportFolder = AppSupport.root.appendingPathComponent(AppSupport.folderName).path + "/"
let keptInSupport = [UsageLog.url, DocsRunLog.url, PlaybookBackup.mirrorFolder(for: "https://github.com/me/graphitree-playbook.git"), ChatStore.url(for: URL(fileURLWithPath: "/g/graphify-out")), try GraphIndex.defaultCacheDirectory()]
check(keptInSupport.allSatisfy { $0.path.hasPrefix(supportFolder) }, "everything the app keeps in Application Support is in Graphitree's folder there")

// MARK: - Arrange and back up

try arrangeChecks()
try backupContentsChecks()
try backgroundAndRestoreChecks()
try moveChecks()
try memoryChecks()
try memoryMoveChecks()
try seedChecks()

// MARK: - Workflow

try workflowChecks()
try workflowServingChecks()
try workflowServeManyChecks()
try workflowCommitChecks()
try workflowSetupChecks()
try workflowStarterChecks()
try workflowKeepCurrentChecks()
try workflowSkillImportChecks()
try workflowFollowChecks()
try workflowTeamChecks()
try workflowFileChecks()

// MARK: - AI connections

try connectionChecks()
try usageChecks()
usageWeeklyPeriodChecks()
try usageSummaryChecks()
try codexChecks()
try openCodeChecks()
try geminiChecks()
try copilotChecks()
try menuBarAndWidgetChecks()

// MARK: - codegraph

try codegraphShapeChecks()
try setupChecks()
try databaseChecks()
try projectIndexChecks()
try projectRefresherChecks()
try projectPlacesChecks()
try leftOutNowChecks()
try askChecks()
try affectedChecks()
try answerToolChecks()
try dataFolderChecks()
try carriedDecisionChecks()
try dataMoveChecks()
try toolChangeChecks()

// MARK: - Uninstall

try uninstallChecks()

// MARK: - Getting graphify

try graphifySetupChecks()

// MARK: - Playbook lab

try labChecks()
try swiftLabChecks()

expectEqual(removeCheckSuites(), [], "the checks leave no defaults suites behind")
try? FileManager.default.removeItem(at: curationSandbox)

print(failures == 0 ? "\nAll checks passed." : "\n\(failures) check(s) failed.")
exit(failures == 0 ? 0 : 1)
