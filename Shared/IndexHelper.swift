import Foundation

/// Runs `graphitree index` or `graphitree slices` from inside Graphitree.app. Decoding `graph.json`
/// takes several times its size in memory, and macOS is slow to take freed memory back from a
/// process that stays open, so the app hands the whole-graph reads to a process that ends.
enum IndexHelper {
    enum Outcome: Equatable {
        case done
        /// It ran and said why it stopped.
        case failed(String)
        /// There's no helper to run, such as in the checks, or it couldn't start.
        case unavailable
    }

    /// The helper runs for as long as reading the graph takes, which is minutes for a big one only
    /// on a slow disk; past this it's stuck.
    static let timeout: TimeInterval = 15 * 60

    enum Job: String {
        /// Brings the index up to date.
        case index
        /// Cuts the folder graphs and separate graphs again.
        case slices
    }

    /// Runs one job. On `.unavailable` the caller does the work itself, as Graphitree did before.
    static func run(
        _ job: Job,
        outDirectory: URL,
        cacheDirectory: URL? = nil,
        qualityOfService: QualityOfService,
        cli: String? = CommandLineTool.bundledPath
    ) -> Outcome {
        guard let cli else { return .unavailable }
        var arguments = [job.rawValue, "--graph", outDirectory.path]
        if let cacheDirectory { arguments += ["--cache", cacheDirectory.path] }
        guard let result = try? ProcessRunner.run(cli, arguments, timeout: timeout, qualityOfService: qualityOfService) else {
            return .unavailable
        }
        if result.status == 0 { return .done }
        if result.timedOut { return .failed("reading the graph took longer than \(Int(timeout / 60)) minutes") }
        let message = result.errors.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "graphitree: ", with: "")
        return .failed(message.isEmpty ? "graphitree \(job.rawValue) stopped with exit \(result.status)" : message)
    }
}
