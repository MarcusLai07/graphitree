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
  graphitree notes [words]         What's been learned about the project you're in: the list, or the
                                   notes that fit the words, in full
      --all                        Also name the notes of projects that go with it
      --cleaned                    Say that these notes were just cleaned up with the owner
  graphitree notes save            Save a note on the project you're in, with its text on standard
                                   input. It can't have keys or passwords in it
      --name <name>                A short name, such as round-once
      --about <line>               What it's about, in a line
      --kind <kind>                project, feedback, reference or user
      --by <tool>                  Which AI tool is saving it
      --replace                    Put it in place of the note with that name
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
  graphitree index [project]       Bring every project's index up to date, or one project's
      --rebuild                    Make it again from nothing
  graphitree uninstall             What uninstalling Graphitree would remove and keep
      --yes                        Uninstall it, moving the app and its files to the Trash.
                                   Quit Graphitree first

  --graph <folder>                 Use this Graphitree folder, or the one inside this folder

"""

var arguments = Array(CommandLine.arguments.dropFirst())
var options: [String: String] = [:]
var flags = Set<String>()
var words: [String] = []
var index = 0
while index < arguments.count {
    let argument = arguments[index]
    switch argument {
    case "--graph", "--project", "--folder", "--budget", "--update", "--in", "--name", "--about", "--kind", "--by":
        guard index + 1 < arguments.count else {
            FileHandle.standardError.write(Data("\(argument) needs a value.\n".utf8))
            exit(2)
        }
        options[argument] = arguments[index + 1]
        index += 2
    case "--all", "--json", "--if-due", "--dry-run", "--scheduled", "--yes", "--setup", "--rebuild", "--replace", "--cleaned":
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

let noFolder = "couldn't find Graphitree's folder. Open a map in Graphitree, then run this again."

/// Graphitree's folder for this command. One that was passed over is told beside the answer, not in it.
func findFolder() -> URL? {
    let found = GraphLocator.find(explicit: options["--graph"])
    if let passedOver = found.passedOver { FileHandle.standardError.write(Data("graphitree: \(GraphLocator.passedOverNote(passedOver))\n".utf8)) }
    return found.folder
}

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
        guard let out = findFolder() else {
            fail(noFolder)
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
    let lines = BackupJob.runScheduled(confirmed: BackupJob.confirmedLogins()) { print("\(stamp()) \($0)") }
    for line in lines { print("\(stamp()) \(line.graph): \(line.failed ? "failed. " : "")\(line.message)") }
    exit(lines.contains(where: \.failed) ? 1 : 0)
}

/// `graphitree index`: refreshes every project, or the one that's named, as Graphitree does when its
/// window opens.
func runIndex() -> Never {
    guard let out = findFolder() else { fail(noFolder) }
    guard let program = CodegraphSetup.installed() else { fail(CodegraphSetup.notInstalled) }
    var round = RefreshRound(source: GraphSource(outDirectory: out), program: program, cacheDirectory: AppSupport.indexes, locks: AppSupport.locks)
    var hasFailed = false
    round.onEach = { project, result in
        print(RefreshRound.line(project, result))
        // Printed as it goes, also into a file or a pipe.
        fflush(stdout)
        switch result {
        case .failed, .old: hasFailed = true
        case .ready, .noCode, .stillIndexing: break
        }
    }
    do {
        try round.run(options["--project"] ?? (text.isEmpty ? nil : text), rebuild: flags.contains("--rebuild"))
    } catch {
        fail(error.localizedDescription)
    }
    exit(hasFailed ? 1 : 0)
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
if command == "index" { runIndex() }
if command == "uninstall" { runUninstall() }

guard let out = findFolder() else {
    fail(noFolder)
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
    case "notes":
        if flags.contains("--cleaned") {
            guard text.isEmpty, options["--name"] == nil else { fail("to say that the notes of the project you're in were cleaned up, run: graphitree notes --cleaned") }
            print(try tools.notesCleaned())
        } else if let name = options["--name"] {
            // `notes save` alone looks for the word.
            guard text == "save" else { fail("to save a note, run: graphitree notes save --name \(name) --about <line> --kind <kind>, with the text on standard input") }
            guard isatty(STDIN_FILENO) == 0 else { fail("give the note's text on standard input, such as: echo \"...\" | graphitree notes save --name \(name) …") }
            let note = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            print(try tools.saveNote(name: name, about: options["--about"] ?? "", kind: options["--kind"] ?? "", by: options["--by"], text: note, replacing: flags.contains("--replace")))
        } else {
            print(try tools.notes(text, all: flags.contains("--all")))
            if text == "save" { print("\nTo save a note: graphitree notes save --name <name> --about <line> --kind <project|feedback|reference|user> --by <your name>, with its text on standard input") }
        }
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
