import Foundation

/// Asks a repo's remotes without the repo's own settings having a say: those can name programs for git
/// to run on the way, and files for it to write. So git goes from an empty repo of Graphitree's own, to
/// the remote's address, with the person's settings as they are in that repo. It borrows the repo's
/// history and writes nothing there.
final class RemoteGit {
    /// What the remote is called here.
    static let name = "asked"
    private let folder: URL
    /// The person's own settings, with those that are only for some folders.
    private let settings: [(String, String)]

    /// `tips` are what the repo has, by name, so that only what's new is fetched.
    init(for repo: String, tips: [(name: String, commit: String)] = []) throws {
        func ask(_ arguments: [String]) throws -> String {
            let result = try RepoGit.run(arguments, in: repo)
            guard result.status == 0 else { throw PlaybookError(message: "git can't read \(AgentGuide.abbreviate(repo))") }
            return result.output
        }
        let listed = try ask(["config", "--list", "--includes", "--show-scope", "-z"]).split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        settings = stride(from: 0, to: listed.count - 1, by: 2).compactMap { at in
            // Apple's git has settings of its own, which it calls unknown.
            guard ["system", "global", "unknown"].contains(listed[at]) else { return nil }
            let parts = listed[at + 1].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            // What a file includes is in the list already. A name by itself means yes.
            return parts[0].hasPrefix("include.") || parts[0].hasPrefix("includeif.") ? nil : (parts[0], parts.count == 2 ? parts[1] : "true")
        }
        let places = try ask(["rev-parse", "--path-format=absolute", "--git-path", "objects", "--git-path", "shallow", "--show-object-format"]).split(separator: "\n").map(String.init)
        guard places.count == 3 else { throw PlaybookError(message: "git can't say where \(AgentGuide.abbreviate(repo)) keeps its history") }

        folder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-remote-\(UUID().uuidString)", isDirectory: true)
        for inside in ["refs", "objects/info"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(inside), withIntermediateDirectories: true) }
        func write(_ text: String, _ name: String) throws { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
        try write("ref: refs/heads/none\n", "HEAD")
        // A partial clone of nothing, so git gets what's missing when it's asked to show it.
        try write("""
        [core]
        \trepositoryformatversion = 1
        \tbare = true
        [extensions]
        \tobjectformat = \(places[2])
        \tpartialclone = \(Self.name)
        [remote "\(Self.name)"]
        \tpromisor = true
        \tpartialclonefilter = blob:none

        """, "config")
        try write(places[0] + "\n", "objects/info/alternates")
        try write(tips.map { "\($0.commit) \($0.name)\n" }.joined(), "packed-refs")
        if FileManager.default.fileExists(atPath: places[1]) { try FileManager.default.copyItem(atPath: places[1], toPath: folder.appendingPathComponent("shallow").path) }
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Runs git there. With an address it may go to it, as the remote `asked`.
    func run(_ arguments: [String], at address: String? = nil, environment extra: [String: String] = [:], timeout: TimeInterval = 20) throws -> ProcessOutput {
        // The repo it borrows from isn't asked for its branches, which it would be with its own settings.
        let more = settings + [("core.alternateRefsCommand", "true")] + (address.map { [("remote.\(Self.name).url", $0)] } ?? [])
        var environment = RepoGit.environment(adding: more, asksRemote: address != nil)
        (environment["GIT_CONFIG_GLOBAL"], environment["GIT_CONFIG_NOSYSTEM"]) = ("/dev/null", "1")
        return try RepoGit.start(["--git-dir=" + folder.path] + arguments, alone: address == nil, environment: environment.merging(extra) { _, asked in asked }, timeout: timeout)
    }

    /// Where a repo's remote is. One in a folder is told from the repo.
    static func address(of remote: String, in repo: String) -> String? {
        guard let result = try? RepoGit.run(["config", "-z", "--get-all", "remote.\(remote).url"], in: repo), result.status == 0,
              let url = result.output.split(separator: "\0").first.map(String.init) else { return nil }
        let isFolder = url.firstIndex(of: ":").map { colon in url.firstIndex(of: "/").map { $0 < colon } ?? false } ?? true
        return isFolder && !url.hasPrefix("/") ? (repo as NSString).appendingPathComponent(url) : url
    }

    /// The remote a partial clone gets what it lacks from.
    static func source(of repo: String) -> String? {
        guard let result = try? RepoGit.run(["config", "-z", "--name-only", "--get-regexp", #"^remote\..*\.promisor$"#], in: repo), result.status == 0 else { return nil }
        return result.output.split(separator: "\0").first.map { String($0.dropFirst("remote.".count).dropLast(".promisor".count)) }
    }
}
