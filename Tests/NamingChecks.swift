import Foundation

// Checks on the source itself. Called from main.swift.

/// Graphitree reads code with codegraph. graphify is only mentioned where it's thanked, where its old
/// files and settings are read, and where Graphitree's own files move out of its folder.
func graphifyMentionChecks() throws {
    let allowed: Set<String> = [
        // Thanks.
        "App/AboutPanel.swift",
        // Reading what it left, and moving out of its folder.
        "Shared/Codegraph/OldGraph.swift", "Shared/Codegraph/LeftOut.swift", "Shared/Codegraph/DataFolder.swift",
        "Shared/Codegraph/DataMove.swift", "Shared/Codegraph/ToolChanges.swift", "Shared/Codegraph/BuildWords.swift",
        "App/Views/MoveFolderView.swift", "App/Views/MapStatusView.swift",
        // Its skill and its server in AI tools' settings, which connecting and the move take away.
        "Shared/AIConnections.swift", "Shared/AgentSetup.swift",
        // What uninstalling says about a graphify that an earlier version installed.
        "Shared/Uninstall.swift",
    ]
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    var mentions = Set<String>(), read = 0
    for folder in ["App", "CLI", "Scripts", "Shared", "Widget", "Web/src"] {
        for case let path as String in FileManager.default.enumerator(atPath: root.appendingPathComponent(folder).path) ?? .init() {
            // The lab's bundle has it in a made-up step of a demo.
            guard path != "Resources/lab.bundle.js", let text = try? String(contentsOf: root.appendingPathComponent(folder + "/" + path), encoding: .utf8) else { continue }
            read += 1
            if text.localizedCaseInsensitiveContains("graphify") { mentions.insert(folder + "/" + path) }
        }
    }
    check(read > 100, "the source is there to read: \(read) files")
    expectEqual(mentions.subtracting(allowed).sorted(), [], "nothing else mentions graphify")
    expectEqual(allowed.subtracting(mentions).sorted(), [], "and what may mention it still does")
}
