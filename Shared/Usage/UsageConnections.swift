import Foundation

extension CodingToolState {
    /// AI Models lists the tool under Connected: it's on this Mac with Graphitree's pointer in it, or
    /// with the skill an earlier version put there, so its usage doesn't vanish with an update.
    /// (Claude Code is also listed when the chats can use it.)
    var isListed: Bool { isInstalled && (isConnected || hasGraphifySkill) }
}

extension CodingTool {
    /// Whether AI Models lists the tool under Connected: the chats can use it, or it's listed for
    /// what's in it.
    func isListedConnected(_ state: CodingToolState, home: String) -> Bool {
        if graphitreeBackend != nil, ToolLocator.command(commands, home: home) != nil { return true }
        return state.isListed
    }
}

extension UsageProvider {
    /// The coding tool in AI Models whose usage this is.
    var codingTool: CodingTool? { AICatalog.codingTools.first { $0.id == connectionID } }

    /// The providers whose tool AI Models lists under Connected, in the switch's order. Only these
    /// show on the Usage page, in the menu bar, on the widgets and in alerts. File checks only.
    static func shown(home: String) -> [UsageProvider] {
        allCases.filter { provider in
            guard let tool = provider.codingTool else { return false }
            return tool.isListedConnected(CodingToolState.read(tool, home: home), home: home)
        }
    }
}
