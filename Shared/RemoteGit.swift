import Foundation

/// Asks a repo's remotes without the repo's own settings having a say: those can name programs for git
/// to run on the way, and files for it to write. So git goes from an empty repo of Graphitree's own, to
/// the remote's address, with the person's settings as they are in that repo. It borrows the repo's
/// history and writes nothing there.
final class RemoteGit {
    /// What the remote is called here.
    static let name = "asked"
    private let folder: URL
    /// Where the repo keeps its own things, and the folder its files are in.
    private let own: String, top: String

    /// `tips` are what the repo has, by name, so that only what's new is fetched.
    init(for repo: String, tips: [(name: String, commit: String)] = []) throws {
        let result = try RepoGit.run(["rev-parse", "--path-format=absolute", "--git-path", "objects", "--git-path", "shallow", "--absolute-git-dir", "--show-toplevel", "--show-object-format"], in: repo)
        let places = result.output.split(separator: "\n").map(String.init)
        guard result.status == 0, places.count == 5 else { throw PlaybookError(message: "git can't say where \(AgentGuide.abbreviate(repo)) keeps its history") }
        (own, top) = (places[2], places[3])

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
        \tobjectformat = \(places[4])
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

    /// Runs git there. With an address it may go to it, as the remote `asked`. `gone` is a folder to hide
    /// from a remote on this Mac: it then answers with what it has without that folder.
    func run(_ arguments: [String], at address: String? = nil, without gone: String? = nil, environment extra: [String: String] = [:], timeout: TimeInterval = 20) throws -> ProcessOutput {
        // The repo it borrows from isn't asked for its branches, which it would be with its own settings.
        let more = try address.map { try settings(for: $0) + [("core.alternateRefsCommand", "true"), ("remote.\(Self.name).url", $0)] } ?? []
        var environment = RepoGit.environment(adding: more, asksRemote: address != nil)
        (environment["GIT_CONFIG_GLOBAL"], environment["GIT_CONFIG_NOSYSTEM"]) = ("/dev/null", "1")
        // An address in a folder is told from the repo's own.
        return try RepoGit.start(["-C", top, "--git-dir=" + folder.path] + arguments, alone: address == nil, without: address.map(Self.isHere) == true ? gone : nil,
                                 environment: environment.merging(extra) { _, asked in asked }, timeout: timeout)
    }

    /// The person's own settings, with those that are only for some folders or some remotes. The address
    /// is the only one in view: a repo can name any other, to be given what the person keeps for that one.
    private func settings(for address: String) throws -> [(String, String)] {
        var environment = RepoGit.environment(adding: [("remote.\(Self.name).url", address)])
        // The repo tells its place and its branch, and the empty one has the settings.
        (environment["GIT_DIR"], environment["GIT_COMMON_DIR"]) = (own, folder.path)
        let result = try RepoGit.start(["config", "--list", "--includes", "--show-scope", "-z"], alone: true, environment: environment, timeout: 20)
        guard result.status == 0 else { throw PlaybookError(message: "git can't read your settings") }
        let listed = result.output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        return stride(from: 0, to: listed.count - 1, by: 2).compactMap { at in
            // Apple's git has settings of its own, which it calls unknown.
            guard ["system", "global", "unknown"].contains(listed[at]) else { return nil }
            let parts = listed[at + 1].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            // What a file includes is in the list already. A name by itself means yes.
            return parts[0].hasPrefix("include.") || parts[0].hasPrefix("includeif.") ? nil : (parts[0], parts.count == 2 ? parts[1] : "true")
        }
    }

    /// Whether git takes an address for a place on this Mac.
    private static func isHere(_ address: String) -> Bool {
        guard !address.hasPrefix("file:"), let colon = address.firstIndex(of: ":") else { return true }
        return address.firstIndex(of: "/").map { $0 < colon } ?? false
    }

    /// Where a repo's remote is. An empty one takes back those before it.
    static func address(of remote: String, in repo: String) -> String? {
        guard let result = try? RepoGit.run(["config", "-z", "--get-all", "remote.\(remote).url"], in: repo), result.status == 0 else { return nil }
        return result.output.split(separator: "\0", omittingEmptySubsequences: false).dropLast().split(separator: "", omittingEmptySubsequences: false).last?.first.map(String.init)
    }

    /// The remote a partial clone gets what it lacks from.
    static func source(of repo: String) -> String? {
        guard let result = try? RepoGit.run(["config", "-z", "--name-only", "--get-regexp", #"^remote\..*\.promisor$"#], in: repo), result.status == 0 else { return nil }
        return result.output.split(separator: "\0").first.map { String($0.dropFirst("remote.".count).dropLast(".promisor".count)) }
    }
}
