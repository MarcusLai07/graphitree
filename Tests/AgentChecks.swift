import Foundation

// Checks for AI tools: the agent guide, the pointer that leads each tool to it, MCP settings, and
// the models Graphitree can use. Called from main.swift.

func agentChecks() throws {
    let sceneWorkspace = try openCuration()

    // The agent guide, and the pointers that lead each tool to it.
    let guideSnapshot = try sceneWorkspace.snapshot()
    let guide = try sceneWorkspace.agentGuideText(findings: guideSnapshot.findings, overview: guideSnapshot.overview)
    check(guide.contains("## Before you read or change code"), "the guide starts with the steps")
    check(guide.contains("ask \"<the task>\"`") || guide.contains("Use Graphitree's MCP tools"), "the guide shows how to ask")
    check(guide.contains("**work/one**"), "the guide lists projects")
    check(guide.contains("`src/a.ts`") || guide.contains("`src/b.ts`"), "the guide names entry files inside the project")
    check(!guide.contains("`src/generated/User.ts`"), "generated files are never entry points")
    check(!guide.contains("`json` in personal/two"), "links between projects aren't a trap any more, because answers have none")

    expectEqual(AgentGuide.purpose(fromReadme: "# Title\n\n[![badge](x)](y)\n\nA **fast** tool for [planning](https://x) your week ahead.\n"), "A fast tool for planning your week ahead.", "README purpose skips headings and badges")
    expectEqual(AgentGuide.purpose(fromReadme: "# Only a title\n"), nil, "a README without a sentence has no purpose")
    expectEqual(AgentGuide.purpose(fromReadme: "Branch note: dev is the default branch and may be unstable.\n\nA private assistant that runs your own models locally.\n"), "A private assistant that runs your own models locally.", "README notes are skipped")
    expectEqual(SourcePath.noiseKind(of: "personal/app/Resources/graph.bundle.js"), .generated, "bundled output is generated")
    expectEqual(SourcePath.noiseKind(of: "personal/engine/third_party/stb/stb_image.h"), .vendored, "third_party is vendored")

    let pointer = AgentSetup.block(guidePath: "/g/graphify-out/AGENT_GUIDE.md", root: "/g")
    let mine = "# My notes\nKeep this.\n"
    let connected = AgentSetup.applying(pointer, to: mine)
    check(connected.hasPrefix(mine), "connecting keeps the file's own text first")
    check(AgentSetup.isConnected(connected), "a connected file is recognised")
    expectEqual(AgentSetup.applying(pointer, to: connected), connected, "connecting twice changes nothing")
    expectEqual(AgentSetup.removing(from: connected), "# My notes\nKeep this.\n", "disconnecting restores the original text")
    expectEqual(AgentSetup.applying(pointer, to: ""), pointer + "\n", "an empty file gets only the pointer")
    let claudeLine = "run `graphify query \"<question>\"` from `~/Documents/GitHub`."
    expectEqual(AgentSetup.pointingQueriesAtCleanGraph(claudeLine, cleanGraph: "graphify-out/graph.clean.json"), "run `graphify query \"<question>\" --graph graphify-out/graph.clean.json` from `~/Documents/GitHub`.", "Claude Code's query line can point at the clean graph")
    expectEqual(AgentSetup.pointingQueriesAtCleanGraph("nothing here", cleanGraph: "x"), nil, "no query line, no change")
    let customFolder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-custom-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: customFolder, withIntermediateDirectories: true)
    expectEqual((AgentSetup.customTarget(path: customFolder.path).file as NSString).lastPathComponent, "AGENTS.md", "picking a folder means its AGENTS.md")
    check(!AgentSetup.pastableBlock(guidePath: "/g/AGENT_GUIDE.md", root: "/g").contains("graphitree:"), "the pasteable pointer has no markers")
    let testLaunch = MCPLaunch.graphitree(cli: "/Applications/Graphitree.app/Contents/MacOS/graphitree-cli", outDirectory: "/g/graphify-out")
    check(AgentSetup.mcpSnippet(testLaunch).contains("\"mcp\"") && AgentSetup.mcpSnippet(testLaunch).contains("\"--graph\""), "the MCP snippet runs Graphitree's server for one graph")

    // MCP settings files, in both formats.
    let desktop = try AgentSetup.mcpConfig(Data(#"{"theme":"dark","mcpServers":{"other":{"command":"x"},"graphify":{"command":"/py","args":["-m","graphify.serve","/g.json"]}}}"#.utf8), format: .mcpServers, launch: testLaunch)
    check(AgentSetup.mcpHasServer(desktop, format: .mcpServers), "a chat app gets Graphitree's server")
    let desktopJSON = try JSONSerialization.jsonObject(with: desktop) as? [String: Any]
    expectEqual(desktopJSON?["theme"] as? String, "dark", "other settings are kept")
    expectEqual(((desktopJSON?["mcpServers"] as? [String: Any])?.keys.sorted()) ?? [], ["graphitree", "other"], "other MCP servers are kept, and graphify's old server is replaced")
    check(!String(decoding: desktop, as: UTF8.self).contains("\\/"), "paths are written without escaped slashes")
    let someoneElsesGraphify = try AgentSetup.mcpConfig(Data(#"{"mcpServers":{"graphify":{"command":"my-own-thing"}}}"#.utf8), format: .mcpServers, launch: testLaunch)
    expectEqual(((try JSONSerialization.jsonObject(with: someoneElsesGraphify) as? [String: Any])?["mcpServers"] as? [String: Any])?.keys.sorted() ?? [], ["graphify", "graphitree"], "a server called graphify that isn't graphify's own is left alone")
    let desktopWithout = try AgentSetup.mcpConfigRemovingServer(desktop, format: .mcpServers)
    check(!AgentSetup.mcpHasServer(desktopWithout, format: .mcpServers), "Graphitree's server can be removed again")
    let vscode = try AgentSetup.mcpConfig(nil, format: .vscode, launch: testLaunch)
    let vscodeServer = ((try JSONSerialization.jsonObject(with: vscode) as? [String: Any])?["servers"] as? [String: Any])?["graphitree"] as? [String: Any]
    expectEqual(vscodeServer?["type"] as? String, "stdio", "VS Code's entry says it runs over stdio")
    expectEqual(vscodeServer?["args"] as? [String], ["mcp", "--graph", "/g/graphify-out"], "the server is told which graph to use")
    check(AgentSetup.mcpHasServer(vscode, format: .vscode) && !AgentSetup.mcpHasServer(vscode, format: .mcpServers), "VS Code uses its own servers key")
    let fromBlank = try AgentSetup.mcpConfig(Data("  \n".utf8), format: .mcpServers, launch: testLaunch)
    check(AgentSetup.mcpHasServer(fromBlank, format: .mcpServers), "an empty settings file is treated as empty settings")
    check((try? AgentSetup.mcpConfig(Data("[1]".utf8), format: .mcpServers, launch: testLaunch)) == nil, "a settings file that isn't an object is left alone")
    check(AgentSetup.mcpPreview(.mcpServers, launch: testLaunch).contains("\"mcpServers\""), "the preview shows the entry as it will be written")

    // The catalog: which tools can be pointed to the guide, and which models the chats can use.
    expectEqual(Set(AICatalog.codingTools.map(\.id)).count, AICatalog.codingTools.count, "coding tool ids are unique")
    // Connecting writes Graphitree's lines into a tool's own file, and disconnecting takes them out,
    // so two tools sharing a file would undo each other.
    expectEqual(Set(AICatalog.codingTools.map(\.instructionsPath)).count, AICatalog.codingTools.count, "no two coding tools share an instructions file")
    expectEqual(Set(AICatalog.codingTools.map(\.skillPath)).count, AICatalog.codingTools.count, "no two coding tools share an earlier version's skill")
    expectEqual(Set(AICatalog.chatApps.map(\.configPath)).count, AICatalog.chatApps.count, "no two chat apps share an MCP settings file")
    expectEqual(Set(AICatalog.providers.map(\.id)).count, AICatalog.providers.count, "provider ids are unique")
    expectEqual(AICatalog.codingTools.filter { $0.graphitreeBackend != nil }.map(\.id), ["claude-code"], "only Claude Code's sign-in can answer the chats")
    // Where each tool's own docs say it reads instructions for every project.
    let documented = ["amp": ".config/amp/AGENTS.md", "droid": ".factory/AGENTS.md", "kiro": ".kiro/steering/AGENTS.md", "kilo": ".config/kilo/AGENTS.md",
                      "pi": ".pi/agent/AGENTS.md", "codebuddy": ".codebuddy/CODEBUDDY.md", "devin-cli": ".config/devin/AGENTS.md"]
    for (id, file) in documented.sorted(by: { $0.key < $1.key }) {
        expectEqual(AICatalog.codingTools.first { $0.id == id }?.instructionsPath, file, "\(id) is pointed to the guide from the file it reads")
    }

    // Tool state in a fake home: Graphitree's pointer connects a tool, and nothing else does.
    let fakeHome = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-home-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: fakeHome) }
    func install(_ command: String) { FileManager.default.createFile(atPath: fakeHome + "/.local/bin/" + command, contents: Data("#!/bin/sh\n".utf8), attributes: [.posixPermissions: 0o755]) }
    func tool(_ id: String) -> CodingTool { AICatalog.codingTools.first { $0.id == id }! }
    func state(_ id: String) -> CodingToolState { CodingToolState.read(tool(id), home: fakeHome) }
    try FileManager.default.createDirectory(atPath: fakeHome + "/.local/bin", withIntermediateDirectories: true)
    check(!state("codex").isInstalled && !state("codex").isConnected && !state("codex").isListed, "nothing is set up in an empty home")
    install("codex")
    expectEqual(ToolLocator.command(["codex"], home: fakeHome), fakeHome + "/.local/bin/codex", "a tool's command is found in ~/.local/bin")
    check(state("codex").isInstalled && !state("codex").isConnected && !state("codex").isListed, "a tool that's only installed isn't connected")
    try AgentSetup.write(AgentSetup.applying(pointer, to: ""), to: tool("codex").instructionsFile(home: fakeHome))
    check(state("codex").isConnected && state("codex").isListed, "a tool is connected by Graphitree's pointer alone")
    install("copilot")
    try AgentSetup.write("---\nname: graphify\n---\n", to: tool("copilot").skillFile(home: fakeHome))
    check(!state("copilot").isConnected, "the skill an earlier version put in a tool doesn't connect it")
    check(state("copilot").isListed, "but it's still listed, so it doesn't vanish from Usage")

    // What AI Models says about a tool, and before it changes one.
    let connects = tool("codex").changeSummary(connect: true, home: fakeHome), disconnects = tool("codex").changeSummary(connect: false, home: fakeHome)
    check(connects.contains("/.codex/AGENTS.md") && connects.contains("adds these lines"), "connecting says which file gets the lines shown")
    check(disconnects.contains("/.codex/AGENTS.md") && disconnects.contains("Everything else"), "disconnecting says which file loses them, and that the rest stays")
    let missing = CodingToolState(isInstalled: false, isConnected: false, hasGraphifySkill: false)
    check(tool("copilot").detail(state("copilot")).hasPrefix("Connect it") && !tool("codex").detail(state("codex")).hasPrefix("Connect it"), "only a tool that isn't connected is asked to be")
    check(tool("antigravity").detail(missing).contains("agy command or Antigravity.app"), "a tool that isn't on this Mac says what Graphitree looks for")
    expectEqual(AICatalog.codingTools.filter { $0.neededByChats != nil }.map(\.id), ["claude-code"], "Claude Code is the one tool that's also offered as a model")
    check(tool("claude-code").neededByChats?.contains("claude command") == true, "and it says the chats need its command, which the Claude app alone doesn't have")
    let onScreen = [connects, disconnects] + AICatalog.codingTools.flatMap { [$0.name, $0.account, $0.neededByChats ?? "", $0.detail(missing), $0.detail(state("codex")), $0.detail(state("copilot"))] }
        + AICatalog.chatApps.map(\.detail) + AICatalog.providers.flatMap { [$0.name, $0.defaultModel] }
    expectEqual(onScreen.filter { $0.range(of: "graphify|build", options: [.regularExpression, .caseInsensitive]) != nil }, [], "nothing said about a tool, an app or a model mentions graphify or building")

    // The models the chats can use: their settings and keys.
    let testDefaults = checkSuite("checks")
    let testKeychain = AIKeychain(service: "Graphitree checks \(UUID().uuidString)")
    let store = AIProviderStore(defaults: testDefaults, keychain: testKeychain)
    let anthropic = AICatalog.providers.first { $0.id == "anthropic" }!
    let lmStudio = AICatalog.providers.first { $0.id == "openai-compatible" }!
    let ollama = AICatalog.providers.first { $0.id == "ollama" }!
    check(!store.isConfigured(anthropic) && !store.isConfigured(ollama), "nothing is set up at first")
    try store.save(["ANTHROPIC_API_KEY": "sk-test-1", "model": "claude-haiku-test"], for: anthropic)
    check(store.isConfigured(anthropic), "a saved key sets the provider up")
    expectEqual(testKeychain.read("anthropic.ANTHROPIC_API_KEY"), "sk-test-1", "the key goes to the Keychain")
    check((testDefaults.dictionary(forKey: "aiProviderSettings")?.description ?? "").contains("sk-test") == false, "the key never goes to defaults")
    try store.save(["ANTHROPIC_API_KEY": "", "model": "claude-haiku-test"], for: anthropic)
    expectEqual(testKeychain.read("anthropic.ANTHROPIC_API_KEY"), "sk-test-1", "leaving the key blank keeps the saved one")
    try store.save(["OPENAI_BASE_URL": "http://localhost:1234/v1"], for: lmStudio)
    check(!store.isConfigured(lmStudio), "a local server needs its model named")
    try store.save(["OPENAI_BASE_URL": "http://localhost:1234/v1", "model": "qwen3-8b"], for: lmStudio)
    try store.save([:], for: ollama)
    check(store.isConfigured(ollama), "Ollama needs nothing filled in once it's saved")
    let bedrock = AICatalog.providers.first { $0.id == "bedrock" }!
    try store.save(["AWS_PROFILE": "default", "AWS_REGION": "us-east-1"], for: bedrock)
    expectEqual(BuildChoice.options(home: fakeHome, store: store).map(\.id), ["anthropic", "ollama", "openai-compatible"], "only set-up models the chats can talk to can be chosen, which leaves Bedrock out")
    store.remove(bedrock)
    install("claude")
    expectEqual(BuildChoice.options(home: fakeHome, store: store).first?.id, "claude-code", "Claude Code can be chosen once its command is there, and comes first")
    store.remove(anthropic)
    check(!store.isConfigured(anthropic) && testKeychain.read("anthropic.ANTHROPIC_API_KEY") == nil, "removing a provider deletes its key")
    store.remove(lmStudio)
    store.remove(ollama)
}
