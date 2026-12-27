import Foundation

/// What one run of codegraph came to.
struct CodegraphRun: Sendable {
    var status: Int32
    var output: String
    var errors: String
    /// It went past its time limit.
    var timedOut: Bool
    /// It's a first index that went past its limit, and it carries on by itself.
    var isStillRunning: Bool

    /// The last thing it said, without the cross codegraph puts before what went wrong.
    var lastLine: String? {
        let lines = (output + "\n" + errors).components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.last { !$0.isEmpty }.map { $0.hasPrefix("✗ ") ? String($0.dropFirst(2)) : $0 }
    }
}

/// How Graphitree runs codegraph. The checks swap in a stand-in.
struct CodegraphProgram: Sendable {
    /// Runs one command in a project's folder, for at most that many seconds.
    var run: @Sendable (_ arguments: [String], _ project: URL, _ timeout: TimeInterval) throws -> CodegraphRun

    /// Set on every run: no tracking, no update check, nothing left running, and the index in a
    /// folder of Graphitree's own, apart from a `.codegraph` someone else may keep.
    static let environment = [
        "CODEGRAPH_DIR": ProjectDatabase.folderName,
        "CODEGRAPH_NO_DAEMON": "1",
        "CODEGRAPH_NO_UPDATE_CHECK": "1",
        "CODEGRAPH_NO_WATCH": "1",
        "CODEGRAPH_TELEMETRY": "0",
        "DO_NOT_TRACK": "1",
    ]

    /// The program at a path. Past the limit it's stopped, except a first index: that would have to
    /// start over, so it's left to finish.
    static func at(_ path: String) -> CodegraphProgram {
        CodegraphProgram { arguments, project, timeout in
            // Its own settings can have codegraph go into folders git ignores. A question only reads the index.
            if arguments.first != "explore" { try RepoGit.check(project.path, withIgnored: ProjectIndex.hasOwnSettings(project)) }
            // Files rather than pipes: a run left to finish by itself would die writing to a pipe
            // nobody reads any more.
            let said = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-codegraph-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: said, withIntermediateDirectories: true)
            // One left to finish by itself still needs the git in here. macOS clears it away later.
            var isLeft = false
            defer { if !isLeft { try? FileManager.default.removeItem(at: said) } }
            func handle(_ name: String) throws -> FileHandle {
                let url = said.appendingPathComponent(name)
                try Data().write(to: url)
                return try FileHandle(forWritingTo: url)
            }
            func text(_ name: String) -> String {
                String(decoding: (try? Data(contentsOf: said.appendingPathComponent(name))) ?? Data(), as: UTF8.self)
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.currentDirectoryURL = project
            var environment = ProcessInfo.processInfo.environment
            // Options meant for someone's own Node would reach the one inside codegraph.
            environment["NODE_OPTIONS"] = nil
            // It runs git in the project, and in every repo it finds there.
            try RepoGit.writeGit(in: said)
            environment["PATH"] = said.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            process.environment = environment.merging(RepoGit.environment()) { _, ours in ours }.merging(Self.environment) { _, ours in ours }
            // Graphitree's MCP server takes its messages on stdin, which codegraph must not read.
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = try handle("output")
            process.standardError = try handle("errors")
            let ended = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in ended.signal() }
            try process.run()

            if ended.wait(timeout: .now() + timeout) == .success {
                return CodegraphRun(status: process.terminationStatus, output: text("output"), errors: text("errors"), timedOut: false, isStillRunning: false)
            }
            guard arguments.first != "init" else {
                isLeft = true
                return CodegraphRun(status: 0, output: "", errors: "", timedOut: true, isStillRunning: true)
            }
            process.terminate()
            if ended.wait(timeout: .now() + 5) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            return CodegraphRun(status: -1, output: text("output"), errors: text("errors"), timedOut: true, isStillRunning: false)
        }
    }
}
