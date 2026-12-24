import Foundation

/// One utilization sample, persisted every ~5 minutes while Graphitree is open so
/// the Usage page can chart limit usage over time. JSONL in Graphitree's
/// Application Support folder; local only.
struct UsageSample: Codable, Identifiable {
    let ts: Date
    let session: Double?
    let weekly: Double?
    let opus: Double?
    let sonnet: Double?
    // Added later: absent from older lines, which still decode as nil.
    let fable: Double?
    /// Each window's reset as read with this sample, so charts can split
    /// history into cycles (a cycle runs from reset − span to reset). Nil
    /// for a window that wasn't reported or hadn't started.
    let sessionReset: Date?
    let weeklyReset: Date?
    let fableReset: Date?
    let opusReset: Date?
    let sonnetReset: Date?

    var id: Date { ts }
}

/// Readings are added to `usage-history.jsonl`. A full one is set aside as `usage-history.1.jsonl`,
/// then 2 and so on, and kept for as long as the charts look back.
enum UsageHistory {
    private static let minSampleGap: TimeInterval = 4 * 60
    /// How far back the charts look.
    static let kept: TimeInterval = 365 * 86400

    static func append(_ snapshot: UsageSnapshot) {
        let lastKey = ClaudeUsageStore.Key.lastHistorySample
        if let last = ClaudeUsageStore.defaults.object(forKey: lastKey) as? Date,
           Date().timeIntervalSince(last) < minSampleGap {
            return
        }
        ClaudeUsageStore.defaults.set(Date(), forKey: lastKey)

        let sample = UsageSample(
            ts: snapshot.fetchedAt,
            session: snapshot.session?.utilization,
            weekly: snapshot.weekly?.utilization,
            opus: snapshot.weeklyOpus?.utilization,
            sonnet: snapshot.weeklySonnet?.utilization,
            fable: snapshot.weeklyFable?.utilization,
            sessionReset: snapshot.session?.resetsAt,
            weeklyReset: snapshot.weekly?.resetsAt,
            fableReset: snapshot.weeklyFable?.resetsAt,
            opusReset: snapshot.weeklyOpus?.resetsAt,
            sonnetReset: snapshot.weeklySonnet?.resetsAt
        )
        add(sample)
    }

    static func add(_ sample: UsageSample, in folder: URL = ClaudeUsageStore.folder, limit: Int = 5_000_000) {
        let url = folder.appendingPathComponent(name)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard var line = try? encoder.encode(sample) else { return }
        line.append(0x0A)

        setAsideIfFull(url, limit: limit)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
        } else {
            try? line.write(to: url)
        }
    }

    /// Samples at or after `since`, oldest first. Lines are appended in time
    /// order, so each file is read back from its newest and stops at the first
    /// one older than `since`: a week costs a week of lines, not the whole file.
    static func load(since: Date, in folder: URL = ClaudeUsageStore.folder) -> [UsageSample] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var samples: [UsageSample] = []
        for file in files(in: folder) where file.lastAdded >= since {
            guard let content = try? String(contentsOf: file.url, encoding: .utf8) else { continue }
            for line in content.split(separator: "\n").reversed() {
                guard let sample = try? decoder.decode(UsageSample.self, from: Data(line.utf8)) else { continue }
                if sample.ts < since { break }
                samples.append(sample)
            }
        }
        return samples.sorted { $0.ts < $1.ts }
    }

    private static let name = "usage-history.jsonl"

    /// The one being added to and the ones set aside, and `usage-history.old.jsonl` from earlier versions.
    private static func files(in folder: URL) -> [(url: URL, lastAdded: Date)] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return all.filter { $0.lastPathComponent.hasPrefix("usage-history.") && $0.pathExtension == "jsonl" }.map { url in
            (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantFuture)
        }
    }

    /// 5 MB is about four months of a reading every 5 minutes, day and night.
    private static func setAsideIfFull(_ url: URL, limit: Int) {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > limit else { return }
        let manager = FileManager.default, folder = url.deletingLastPathComponent(), aside = files(in: folder).filter { $0.url.lastPathComponent != name }
        for file in aside where file.lastAdded < Date().addingTimeInterval(-kept) { try? manager.removeItem(at: file.url) }
        let last = aside.compactMap { Int($0.url.deletingPathExtension().pathExtension) }.max() ?? 0
        try? manager.moveItem(at: url, to: folder.appendingPathComponent("usage-history.\(last + 1).jsonl"))
    }
}
