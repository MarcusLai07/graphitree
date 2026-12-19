import Foundation

// What Graphitree does on its own: the Playbook's monthly library check, and the backups that run
// while it's closed.

/// Saved in defaults. 0.11 kept the graph's update schedule here too, and those keys are ignored.
struct FreshnessSettings: Codable, Equatable, Sendable {
    /// Re-research the playbook's libraries once a month, while Graphitree is open.
    var checksLibrariesMonthly = false
    var lastLibraryCheck: Date?

    static let defaultsKey = "freshness"

    /// The monthly library check is due a month after the last one.
    func isLibraryCheckDue(now: Date) -> Bool {
        checksLibrariesMonthly && now.timeIntervalSince(lastLibraryCheck ?? .distantPast) > 30 * 24 * 3600
    }

    static func load(_ defaults: UserDefaults = .standard) -> FreshnessSettings {
        guard let data = defaults.data(forKey: defaultsKey) else { return FreshnessSettings() }
        return (try? JSONDecoder().decode(FreshnessSettings.self, from: data)) ?? FreshnessSettings()
    }

    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

// MARK: - When Graphitree is closed

/// A LaunchAgent that runs the backups that are due every few hours, even with Graphitree closed. The
/// names are from when it also updated the graph, so that this takes the place of a job from then.
enum UpdateAgent {
    static let label = "com.marcuslai.Graphitree.update"
    static let interval = 4 * 3600

    static func plistURL(home: String) -> URL {
        URL(fileURLWithPath: home).appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static func logPath(home: String) -> String { home + "/Library/Logs/Graphitree-update.log" }

    /// What the job runs: Graphitree's command itself, so macOS asks for Documents access for it
    /// rather than for the shell.
    static func arguments(cli: String) -> [String] { [cli, "background"] }

    static func plist(arguments: [String], home: String) -> String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
        \(arguments.map { "        <string>\(escaped($0))</string>" }.joined(separator: "\n"))
            </array>
            <key>EnvironmentVariables</key>
            <dict>
                <key>PATH</key>
                <string>\(escaped(home))/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string>
            </dict>
            <key>StartInterval</key>
            <integer>\(interval)</integer>
            <key>LowPriorityIO</key>
            <true/>
            <key>Nice</key>
            <integer>10</integer>
            <key>StandardOutPath</key>
            <string>\(escaped(logPath(home: home)))</string>
            <key>StandardErrorPath</key>
            <string>\(escaped(logPath(home: home)))</string>
        </dict>
        </plist>

        """
    }

    static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func isInstalled(home: String) -> Bool {
        FileManager.default.fileExists(atPath: plistURL(home: home).path)
    }

    /// What the installed job runs, or nil when there's no job.
    static func installedArguments(home: String) -> [String]? {
        guard let data = FileManager.default.contents(atPath: plistURL(home: home).path),
              let job = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        return job["ProgramArguments"] as? [String]
    }

    /// Installs, updates or removes the job so it runs `arguments`. Leaves a job that already
    /// matches alone. Returns an error message or nil.
    @discardableResult
    static func sync(arguments: [String]?, home: String) -> String? {
        guard let arguments else {
            if isInstalled(home: home) { uninstall(home: home) }
            return nil
        }
        let url = plistURL(home: home)
        let text = plist(arguments: arguments, home: home)
        if (try? String(contentsOf: url, encoding: .utf8)) == text { return nil }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return error.localizedDescription
        }
        let domain = "gui/\(getuid())"
        _ = try? ProcessRunner.run("/bin/launchctl", ["bootout", "\(domain)/\(label)"], timeout: 20)
        guard let result = try? ProcessRunner.run("/bin/launchctl", ["bootstrap", domain, url.path], timeout: 20) else {
            return "launchctl couldn't be run."
        }
        return result.status == 0 ? nil : result.errors.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func uninstall(home: String) {
        _ = try? ProcessRunner.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"], timeout: 20)
        try? FileManager.default.removeItem(at: plistURL(home: home))
    }
}
