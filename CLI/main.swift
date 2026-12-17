import Foundation

// `graphitree`: the knowledge base and playbook from a terminal, a script or an AI tool's shell.
// `graphitree mcp` serves the same answers over MCP.

let usage = """
graphitree: your code knowledge base and playbook, for you and your AI tools.

  graphitree pick <job>            The library to use for a job, such as "toasts" or "date picker"
  graphitree stack                 The default stack for new work
  graphitree how                   How the owner likes to work
  graphitree playbook              The whole playbook
  graphitree workflow              The owner's workflow: stations, gates and the skills to use
      --setup                      How to set up the repo you're in for it, with the owner
  graphitree ask "<question>"      The code involved in a task, from the project or git worktree
                                   you're in. Elsewhere, names and places across projects
      --project <name>             Ask one project, such as --project shop
      --folder <name>              Look across one main folder
      --in <graph>                 Look across one of your separate graphs, such as --in Work
      --all                        Look across every project
      --budget <tokens>            About how much to return
  graphitree affected "<name>"     Where a function, class or file is used, such as Cart.add. Takes
                                   the same options
  graphitree folders               What each main folder is for
  graphitree guide                 The agent guide
  graphitree where                 What a question asked here would be about
  graphitree mcp                   Graphitree's MCP server, on stdin and stdout
  graphitree backup [graph]        Back up this knowledge base's graphs as set in Graphitree's
                                   Back Up, or one graph by name
      --if-due                     Only backups whose schedule says they're due
      --dry-run                    Say what would be saved, and write nothing
      --scheduled                  Every knowledge base's due backups
  graphitree background            What Graphitree's background job runs: every due backup
  graphitree index                 What Graphitree runs after a rebuild: brings its index of the
                                   graph up to date, in this short-lived process
  graphitree slices                Cuts the folder graphs and separate graphs again, as Graphitree
                                   does after a rebuild
  graphitree uninstall             What uninstalling Graphitree would remove and keep
      --yes                        Uninstall it, moving everything to the Trash. Quit
                                   Graphitree first

  --graph <folder>                 Use this graphify-out folder, or the one inside this folder

"""

var arguments = Array(CommandLine.arguments.dropFirst())
var options: [String: String] = [:]
var flags = Set<String>()
var words: [String] = []
var index = 0
while index < arguments.count {
    let argument = arguments[index]
    switch argument {
    case "--graph", "--project", "--folder", "--budget", "--update", "--in", "--cache":
        guard index + 1 < arguments.count else {
            FileHandle.standardError.write(Data("\(argument) needs a value.\n".utf8))
            exit(2)
        }
        options[argument] = arguments[index + 1]
        index += 2
    case "--all", "--json", "--if-due", "--dry-run", "--scheduled", "--yes", "--setup":
        flags.insert(argument)
        index += 1
    case "-h", "--help", "help":
        print(usage, terminator: "")
        exit(0)
    default:
        words.append(argument)
        index += 1
    }
}

guard let command = words.first else {
    print(usage, terminator: "")
    exit(2)
}
let text = words.dropFirst().joined(separator: " ")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("graphitree: \(message)\n".utf8))
    exit(1)
}

/// `graphitree backup`: runs Graphitree's backups without the app.
func runBackup() -> Never {
    let started = Date()
    let stamp = { () -> String in ISO8601DateFormatter().string(from: Date()) }
    let confirmed = BackupJob.confirmedLogins()
    let lines: [BackupJob.Line]
    if flags.contains("--scheduled") {
        lines = BackupJob.runScheduled(confirmed: confirmed) { print("\(stamp()) \($0)") }
        // The background job's log only notes runs that did something.
        guard !lines.isEmpty else { exit(0) }
    } else {
        guard let out = GraphLocator.outDirectory(explicit: options["--graph"]) else {
            fail("couldn't find a graph. Run this inside a folder Graphitree maps, or pass --graph <folder>.")
        }
        let jobOptions = BackupJob.Options(only: text.isEmpty ? nil : text, ifDue: flags.contains("--if-due"), dryRun: flags.contains("--dry-run"))
        do {
            lines = try BackupJob.run(outDirectory: out, options: jobOptions, confirmed: confirmed) { print($0) }
        } catch {
            fail(error.localizedDescription)
        }
        if lines.isEmpty {
            print("Nothing is due.")
            exit(0)
        }
    }
    for line in lines {
        print("\(flags.contains("--scheduled") ? stamp() + " " : "")\(line.graph): \(line.failed ? "failed. " : "")\(line.message)")
    }
    if flags.contains("--scheduled") { print("\(stamp()) Done in \(Int(Date().timeIntervalSince(started))) s.") }
    exit(lines.contains(where: \.failed) ? 1 : 0)
}

/// `graphitree background`: the background job, which runs every due backup. Running here rather than
/// in a shell means macOS asks for Documents access for Graphitree's command. Jobs set up by earlier
/// versions pass `--update <root>`, which no longer does anything: a project is brought up to date
/// when it's asked about.
func runBackground() -> Never {
    let stamp = { () -> String in ISO8601DateFormatter().string(from: Date()) }
    let lines = BackupJob.runScheduled(confirmed: BackupJob.confirmedLogins(), waitsForGraphify: false) { print("\(stamp()) \($0)") }
    for line in lines { print("\(stamp()) \(line.graph): \(line.failed ? "failed. " : "")\(line.message)") }
    exit(lines.contains(where: \.failed) ? 1 : 0)
}

/// `graphitree index` and `graphitree slices`: what Graphitree runs after a rebuild. Reading the
/// whole graph takes several times its size in memory, so it happens here, and that memory goes when
/// this process ends instead of staying in the app. `--cache <folder>` puts the index elsewhere, for checks.
func runAfterRebuild(_ command: String) -> Never {
    // The folder exactly as Graphitree passes it: the index's name comes from this path.
    let given = options["--graph"].map { URL(fileURLWithPath: $0) }
    let exact = given.flatMap { FileManager.default.fileExists(atPath: $0.appendingPathComponent("graph.json").path) ? $0 : nil }
    guard let out = exact ?? GraphLocator.outDirectory(explicit: options["--graph"]) else {
        fail("couldn't find a graph. Run this inside a folder Graphitree maps, or pass --graph <folder>.")
    }
    if command == "slices" {
        if let failure = GraphSlicing.writeAll(outDirectory: out) { fail(failure) }
        print("Cut the folder graphs and separate graphs again.")
        exit(0)
    }
    do {
        let cache = try options["--cache"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? GraphIndex.defaultCacheDirectory()
        let built = try GraphIndex.prepare(source: GraphSource(outDirectory: out), cacheDirectory: cache)
        print(built ? "Built the index." : "The index was already up to date.")
    } catch {
        fail(error.localizedDescription)
    }
    exit(0)
}

/// `graphitree uninstall`: the same uninstall as Graphitree › Uninstall Graphitree…, for when the
/// app won't open. Without --yes it only says what it would do.
func runUninstall() -> Never {
    // The app this command ships in, or the usual copy when it runs from a build folder.
    let executable = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
    let bundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let appURL = bundle.pathExtension == "app" ? bundle : URL(fileURLWithPath: "/Applications/Graphitree.app")
    let plan = UninstallPlan.current(appURL: appURL, settings: GraphLocator.graphitreeSettings)
    guard flags.contains("--yes") else {
        print(plan.text)
        print("\nRun `graphitree uninstall --yes` to do it.")
        exit(0)
    }
    if (try? ProcessRunner.run("/usr/bin/pgrep", ["-x", "Graphitree"], timeout: 5))?.status == 0 {
        fail("Graphitree is open. Quit it first, or use Graphitree › Uninstall Graphitree… in the app.")
    }
    let problems = Uninstaller.perform(plan)
    if problems.isEmpty {
        print("Graphitree is uninstalled. \(Uninstaller.trashNote)")
        exit(0)
    }
    print("Graphitree is uninstalled, except for this:")
    for problem in problems { print("  • " + problem) }
    exit(1)
}

if command == "backup" { runBackup() }
if command == "background" { runBackground() }
if command == "index" || command == "slices" { runAfterRebuild(command) }
if command == "uninstall" { runUninstall() }

guard let out = GraphLocator.outDirectory(explicit: options["--graph"]) else {
    fail("couldn't find a graph. Open one in Graphitree, run this inside a folder Graphitree maps, or pass --graph <folder>.")
}
let source = GraphSource(outDirectory: out)
var tools = GraphitreeTools(source: source, cwd: FileManager.default.currentDirectoryPath)
tools.usageLog = UsageLog.isEnabled ? UsageLog.url : nil
if command == "mcp" { tools.via = "mcp" }
if let budget = options["--budget"], Int(budget) == nil { fail("--budget needs a number, such as 2000") }
let asked = AskOptions(project: options["--project"], folder: options["--folder"], graph: options["--in"], all: flags.contains("--all"), budget: options["--budget"].flatMap(Int.init))

do {
    switch command {
    case "pick":
        guard !text.isEmpty else { fail("say which job, such as: graphitree pick toasts") }
        print(tools.pick(text))
    case "stack":
        print(tools.stack())
    case "how", "habits":
        print(tools.habits())
    case "playbook":
        print(tools.playbookText(), terminator: "")
    case "workflow":
        print(flags.contains("--setup") ? tools.workflowSetup() : tools.workflow(), terminator: "")
    case "ask":
        guard !text.isEmpty else { fail("ask a question, such as: graphitree ask \"where are payments handled\"") }
        print(try tools.ask(text, asked))
    case "affected":
        guard !text.isEmpty else { fail("name a function, class or file") }
        print(try tools.affected(text, asked))
    case "folders":
        print(tools.folders())
    case "guide":
        let guide = out.appendingPathComponent(AgentGuide.fileName)
        guard let content = try? String(contentsOf: guide, encoding: .utf8) else { fail("there's no guide yet. Write it from Graphitree's AI Models panel.") }
        print(content, terminator: "")
    case "where":
        print("Graphitree's folder: \(AgentGuide.abbreviate(out.path))")
        print("Projects under: \(AgentGuide.abbreviate(source.rootPath))")
        print(try tools.about(asked))
    case "mcp":
        MCPServer(tools: tools).run()
    default:
        fail("unknown command \(command). Run graphitree --help.")
    }
} catch {
    fail(error.localizedDescription)
}
