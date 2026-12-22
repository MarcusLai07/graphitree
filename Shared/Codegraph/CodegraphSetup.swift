import CryptoKit
import Foundation

/// Getting codegraph, which reads each project's code. Graphitree downloads one version from
/// codegraph's own releases and keeps it in Graphitree's Application Support folder. A copy someone
/// installed themselves is never used or changed.
enum CodegraphSetup {
    /// Graphitree reads codegraph's database, and its layout changes between versions, so a newer
    /// codegraph comes with a newer Graphitree.
    static let version = "1.6.7"
    /// An AI tool's server from before an update looks for the version it was made for.
    static let notInstalled = "codegraph \(version) isn't installed. Open Graphitree to install it. If Graphitree was just updated, start your AI tool again."
    private static let releases = URL(string: "https://github.com/colbymchenry/codegraph/releases/download/v\(version)")!

    /// One archive from the release, and what it must turn out to be.
    struct Build: Equatable, Sendable { var archive, sha256: String; var bytes: Int }

    static let appleSilicon = Build(archive: "codegraph-darwin-arm64.tar.gz", sha256: "76ed0835ec605ee7c3542325c33af358e53f75db9280eae1eea6636f62f7542e", bytes: 59_998_893)
    static let intel = Build(archive: "codegraph-darwin-x64.tar.gz", sha256: "7948dfea4a74d63bfb68c700091de89dbd372e76c47ba9ce56fecb021afa430e", bytes: 61_239_860)

    /// This asks the Mac rather than the app, which can be running as an Intel one on Apple silicon.
    static var thisMac: Build {
        var isAppleSilicon: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("hw.optional.arm64", &isAppleSilicon, &size, nil, 0)
        return isAppleSilicon == 1 ? appleSilicon : intel
    }

    enum Step: String, Sendable { case downloading, checking, unpacking }

    private static func folder(_ support: URL) -> URL {
        support.appendingPathComponent(AppSupport.folderName, isDirectory: true).appendingPathComponent("codegraph", isDirectory: true)
    }

    private static func program(in copy: URL) -> String { copy.appendingPathComponent("bin/codegraph").path }

    static func programPath(support: URL) -> String { program(in: folder(support).appendingPathComponent(version, isDirectory: true)) }

    /// Graphitree's copy of this version, or nil when there isn't one that can be run.
    static func installed(support: URL = AppSupport.root) -> CodegraphProgram? {
        let path = programPath(support: support)
        return FileManager.default.isExecutableFile(atPath: path) ? .at(path) : nil
    }

    /// Downloads a build, checks it and puts it in place. Until the last moment, a copy that's
    /// already there stays as it is.
    static func install(_ build: Build, support: URL, download: (URL, URL) throws -> Void, onStep: (Step) -> Void) throws {
        let files = FileManager.default
        let folder = folder(support)
        // Beside the final place, so that the last step is a rename and nobody finds half a copy.
        let work = folder.appendingPathComponent(".installing-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }

        onStep(.downloading)
        let archive = work.appendingPathComponent(build.archive)
        try download(releases.appendingPathComponent(build.archive), archive)

        // Anything could have come down, so nothing opens it before this.
        onStep(.checking)
        guard try sha256(of: archive) == build.sha256 else {
            throw PlaybookError(message: "The download isn't the codegraph Graphitree expects, so it was thrown away. Try again, or check your network.")
        }

        onStep(.unpacking)
        let result = try ProcessRunner.run("/usr/bin/tar", ["-xzf", archive.path, "-C", work.path], timeout: 600)
        guard result.status == 0 else {
            let reason = result.timedOut ? "It took too long, so it was stopped." : result.errors.trimmingCharacters(in: .whitespacesAndNewlines)
            throw PlaybookError(message: "codegraph couldn't be unpacked. \(reason)")
        }
        // The archive holds one folder, named after itself.
        let unpacked = work.appendingPathComponent(build.archive.replacingOccurrences(of: ".tar.gz", with: ""), isDirectory: true)
        guard files.isExecutableFile(atPath: program(in: unpacked)) else {
            throw PlaybookError(message: "The download has no codegraph program in it, so it wasn't installed.")
        }

        let place = folder.appendingPathComponent(version, isDirectory: true)
        if files.fileExists(atPath: place.path) {
            _ = try files.replaceItemAt(place, withItemAt: unpacked)
        } else {
            try files.moveItem(at: unpacked, to: place)
        }
        // Older versions, and what an install that was cut off left. The new copy works whether or
        // not these can be removed.
        for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? [] where name != version {
            try? files.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Whether the install or the move has the window. "Not now" puts it off until the next launch,
    /// but not a move that's under way, or what one did.
    static func hasWindow(isNeeded: Bool, isPutOff: Bool, isMoving: Bool, hasMoved: Bool) -> Bool {
        isMoving || hasMoved || (isNeeded && !isPutOff)
    }

    /// Removes Graphitree's copy, every version of it.
    static func remove(support: URL) throws {
        let folder = folder(support)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    /// The real download, for `install`. There's no short limit on the whole of it, because 60 MB
    /// takes a while on a slow line. It gives up when almost nothing has come for a minute.
    static func fetch(_ url: URL, to destination: URL) throws {
        let result = try ProcessRunner.run("/usr/bin/curl", [
            "-fsSL", "--proto", "=https", "--retry", "2", "--connect-timeout", "30", "--speed-limit", "1000", "--speed-time", "60",
            "-o", destination.path, url.absoluteString,
        ], timeout: 3600)
        // With --retry, some versions of curl refuse an address and still say it went well.
        guard result.status == 0, FileManager.default.fileExists(atPath: destination.path) else {
            throw PlaybookError(message: "Couldn't download codegraph. Check the internet connection and try again.")
        }
    }

    /// Read in parts, so 60 MB is never in memory at once.
    private static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let part = try handle.read(upToCount: 1 << 20), !part.isEmpty { hasher.update(data: part) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
