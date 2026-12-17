import Foundation

/// Something in an AI tool's settings that still leads to graphify's folder after the move. Each is
/// shown, and changed only where the person ticks it.
struct ToolChange: Identifiable, Equatable, Sendable {
    enum Kind: Sendable {
        /// Graphitree's marked lines in an instructions file.
        case pointer
        /// The folder a chat app starts Graphitree's MCP server with.
        case chatApp
        /// graphify's skill, which tells a tool to ask the old graph. It goes to the Trash.
        case graphifySkill
        /// The person's own, or graphify's. Shown for them to change, never changed.
        case yours
    }

    var tool: String
    /// The file, or a skill's folder.
    var file: String
    var kind: Kind
    /// What's there now, and what it becomes.
    var before: String?
    var after: String?

    var id: String { "\(kind):\(file)" }
    /// Whether it's what connects a tool to Graphitree, so that until it's made the tool reads the old guide.
    var isConnection: Bool { kind == .pointer || kind == .chatApp }

    /// What's left to change for the Graphitree folder in `root`. `customFiles` are instructions
    /// files the person added by hand.
    static func pending(home: String, folder: URL, root: String, customFiles: [String] = []) -> [ToolChange] {
        let old = (root as NSString).appendingPathComponent(DataFolder.oldName)
        let guide = folder.appendingPathComponent(AgentGuide.fileName).path
        var pointers: [ToolChange] = [], chatApps: [ToolChange] = [], skills: [ToolChange] = [], yours: [ToolChange] = []

        var seen = Set<String>()
        let instructions = AICatalog.codingTools.map { ($0.name, $0.instructionsFile(home: home)) } + customFiles.map(AgentSetup.customTarget).map { ($0.name, $0.file) }
        for (tool, file) in instructions where seen.insert(file).inserted {
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
            let olds = [old + "/", AgentGuide.abbreviate(old) + "/"]
            if let block = AgentSetup.blocks(in: text).first(where: { block in olds.contains { block.contains($0) } }) {
                pointers.append(ToolChange(tool: tool, file: file, kind: .pointer, before: block, after: AgentSetup.block(guidePath: guide, root: root)))
            }
            if let lines = mentions(of: "graphify", in: AgentSetup.removing(from: text)) {
                yours.append(ToolChange(tool: tool, file: file, kind: .yours, before: lines))
            }
        }

        for app in AICatalog.chatApps {
            let file = app.configFile(home: home)
            guard let data = FileManager.default.contents(atPath: file) else { continue }
            if AgentSetup.mcpPointing(data, format: app.format, from: old, to: folder.path) != nil {
                chatApps.append(ToolChange(tool: app.name, file: file, kind: .chatApp, before: old, after: folder.path))
            }
            let others = AgentSetup.mcpOtherServers(data, format: app.format)
            // Settings with comments in them can't be read, so they can't be changed safely either.
            let lines = others.map { $0.filter { $0.localizedCaseInsensitiveContains("graphify") }.joined(separator: "\n") } ?? mentions(of: old, in: String(decoding: data, as: UTF8.self)) ?? ""
            if !lines.isEmpty { yours.append(ToolChange(tool: app.name, file: file, kind: .yours, before: lines)) }
        }

        let places = AICatalog.codingTools.map { ($0.name, ($0.skillFile(home: home) as NSString).deletingLastPathComponent) }
            // Where graphify puts it for tools that share one folder of skills, and what it adds to OpenCode.
            + [("Other AI tools", home + "/.agents/skills/graphify"), ("OpenCode", home + "/.config/opencode/plugins/graphify.js")]
        for (tool, path) in places where isGraphifys(path) { skills.append(ToolChange(tool: tool, file: path, kind: .graphifySkill)) }
        return pointers + chatApps + skills + yours
    }

    /// Makes the change, after copying a settings file aside. `trash` moves something to the Trash.
    func apply(now: Date, trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) throws {
        let changed = PlaybookError(message: "\(AgentGuide.abbreviate(file)) has changed since it was shown here, so it was left alone.")
        switch kind {
        case .yours:
            return
        case .graphifySkill:
            guard Self.isGraphifys(file) else { throw changed }
            try trash(URL(fileURLWithPath: file))
        case .pointer:
            let text = try String(contentsOfFile: file, encoding: .utf8)
            guard let before, let after, text.contains(before) else { throw changed }
            try AgentSetup.backUp(file, now: now)
            try AgentSetup.write(text.replacingOccurrences(of: before, with: after), to: file)
        case .chatApp:
            let app = AICatalog.chatApps.first { file.hasSuffix("/" + $0.configPath) }
            guard let before, let after, let app, let data = FileManager.default.contents(atPath: file),
                  let updated = AgentSetup.mcpPointing(data, format: app.format, from: before, to: after) else { throw changed }
            try AgentSetup.backUp(file, now: now)
            try AgentSetup.write(updated, to: file)
        }
    }

    /// Whether a skill folder, or a plugin's file, is graphify's. Someone's own can have the same name.
    private static func isGraphifys(_ path: String) -> Bool {
        if path.hasSuffix(".js") { return (try? String(contentsOfFile: path, encoding: .utf8))?.contains("graphify") == true }
        return (try? String(contentsOfFile: path + "/SKILL.md", encoding: .utf8)).map { Seeds.parseSkill($0).name == "graphify" } ?? false
    }

    /// The lines that mention something, or nil when none do.
    private static func mentions(of word: String, in text: String) -> String? {
        let lines = text.components(separatedBy: "\n").filter { $0.localizedCaseInsensitiveContains(word) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
