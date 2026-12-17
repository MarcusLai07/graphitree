import Foundation
import Security

// Everything Graphitree can connect, split by what it's for:
// - answering the Playbook and Workflow chats: Claude Code, API keys, and models on this Mac;
// - asking Graphitree about your projects: coding tools, through a pointer to the guide in their
//   instructions file, and chat apps, through Graphitree's own MCP server (`graphitree mcp`).
// Claude Code does both.

// MARK: - Coding tools

/// A coding agent that signs in with its own account. It works in your repos, and Graphitree's
/// lines in its instructions file tell it to read the guide and ask first.
struct CodingTool: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    /// What the person signs in with.
    let account: String
    /// Commands whose presence means the tool is installed.
    let commands: [String]
    /// App bundles whose presence means the tool is installed.
    let apps: [String]
    /// Where earlier versions had graphify put its skill, from the home folder. A tool that has only
    /// that is still listed, and the move offers to take it away (`ToolChange`).
    let skillPath: String
    /// The instructions file the tool reads at the start of every session, from the home folder.
    let instructionsPath: String
    /// Set when the Playbook and Workflow chats can run this tool with its own sign-in. The name is
    /// from when the same sign-in built the graph.
    var graphitreeBackend: String?

    func skillFile(home: String) -> String { home + "/" + skillPath }
    func instructionsFile(home: String) -> String { home + "/" + instructionsPath }
}

// MARK: - Models with a key, or on this Mac

/// A model the chats can call directly, with an API key or on this Mac.
struct ModelProvider: Identifiable, Hashable, Sendable {
    enum Access: Hashable, Sendable {
        case apiKey
        case local
    }

    struct Setting: Hashable, Sendable {
        /// What the value is saved under: the environment variable its maker uses.
        let variable: String
        let label: String
        let placeholder: String
        let isSecret: Bool
        let isRequired: Bool
    }

    let id: String
    let name: String
    let access: Access
    /// The model the chats use when none is saved, shown as the placeholder for the model field.
    let defaultModel: String
    let settings: [Setting]
    /// Where to get a key, or how to start the server.
    let note: String
    /// Whether the model field must be filled, because there's no sensible default.
    let needsModel: Bool

    /// Whether the chats can talk to it. Bedrock signs each request with AWS keys, which `ChatEngine`
    /// doesn't do, so it isn't offered.
    var answersChats: Bool { id != "bedrock" }
}

// MARK: - Chat apps

/// An app that can ask Graphitree's MCP server.
struct ChatApp: Identifiable, Hashable, Sendable {
    enum Format: Hashable, Sendable {
        /// `{"mcpServers": {name: {command, args}}}`, used by most clients.
        case mcpServers
        /// VS Code's `{"servers": {name: {type: "stdio", command, args}}}`.
        case vscode
    }

    let id: String
    let name: String
    let detail: String
    let apps: [String]
    /// The MCP settings file, from the home folder.
    let configPath: String
    let format: Format
    /// An app that was replaced. It still shows where it's installed, and uninstalling still
    /// cleans its settings, but it isn't offered on a Mac without it.
    var isRetired = false

    func configFile(home: String) -> String { home + "/" + configPath }
}

// MARK: - The catalog

enum AICatalog {
    static let codingTools: [CodingTool] = [
        CodingTool(
            id: "claude-code",
            name: "Claude Code",
            account: "Claude Pro or Max plan, or an Anthropic API key",
            commands: ["claude"],
            apps: ["Claude.app"],
            skillPath: ".claude/skills/graphify/SKILL.md",
            instructionsPath: ".claude/CLAUDE.md",
            graphitreeBackend: "claude-cli"
        ),
        CodingTool(
            id: "codex",
            name: "Codex CLI",
            account: "ChatGPT Plus, Pro or Business, or an OpenAI API key",
            commands: ["codex"],
            apps: ["Codex.app"],
            skillPath: ".codex/skills/graphify/SKILL.md",
            instructionsPath: ".codex/AGENTS.md"
        ),
        CodingTool(
            id: "gemini",
            name: "Gemini CLI",
            // Since 18 June 2026, personal Google accounts, AI Pro and Ultra included, use Antigravity.
            account: "Gemini Code Assist Standard or Enterprise, or a Gemini API key",
            commands: ["gemini"],
            apps: [],
            skillPath: ".gemini/skills/graphify/SKILL.md",
            instructionsPath: ".gemini/GEMINI.md"
        ),
        CodingTool(
            id: "antigravity",
            name: "Antigravity",
            account: "A Google account, including Google AI Pro and Ultra",
            commands: ["agy"],
            apps: ["Antigravity.app"],
            // The app and the `agy` CLI share ~/.gemini/config for skills, rules and MCP settings.
            skillPath: ".gemini/config/skills/graphify/SKILL.md",
            instructionsPath: ".gemini/config/AGENTS.md"
        ),
        CodingTool(
            id: "copilot",
            name: "GitHub Copilot CLI",
            account: "A GitHub Copilot plan",
            commands: ["copilot"],
            apps: [],
            skillPath: ".copilot/skills/graphify/SKILL.md",
            instructionsPath: ".copilot/copilot-instructions.md"
        ),
        CodingTool(
            id: "opencode",
            name: "OpenCode",
            account: "Any provider it supports, by sign-in or API key",
            commands: ["opencode"],
            apps: [],
            skillPath: ".config/opencode/skills/graphify/SKILL.md",
            instructionsPath: ".config/opencode/AGENTS.md"
        ),
        // These also read one instructions file for every project, as their own docs say. Kimi CLI,
        // Aider, Trae and Hermes don't, and OpenClaw's moves with its profile and agents, so for
        // those the person adds a file by hand, under Guide.
        CodingTool(
            id: "amp", name: "Amp", account: "An Amp account",
            commands: ["amp"], apps: [],
            skillPath: ".config/agents/skills/graphify/SKILL.md", instructionsPath: ".config/amp/AGENTS.md"
        ),
        CodingTool(
            id: "droid", name: "Factory Droid", account: "A Factory account",
            commands: ["droid"], apps: [],
            skillPath: ".factory/skills/graphify/SKILL.md", instructionsPath: ".factory/AGENTS.md"
        ),
        CodingTool(
            id: "kiro", name: "Kiro", account: "A Kiro account",
            commands: ["kiro-cli"], apps: ["Kiro.app"],
            skillPath: ".kiro/skills/graphify/SKILL.md", instructionsPath: ".kiro/steering/AGENTS.md"
        ),
        CodingTool(
            id: "kilo", name: "Kilo Code", account: "A Kilo account, or a provider's API key",
            commands: ["kilo"], apps: [],
            skillPath: ".config/kilo/skills/graphify/SKILL.md", instructionsPath: ".config/kilo/AGENTS.md"
        ),
        CodingTool(
            id: "pi", name: "Pi", account: "Any provider it supports, by sign-in or API key",
            commands: ["pi"], apps: [],
            skillPath: ".pi/agent/skills/graphify/SKILL.md", instructionsPath: ".pi/agent/AGENTS.md"
        ),
        CodingTool(
            id: "codebuddy", name: "CodeBuddy", account: "A CodeBuddy account",
            commands: ["codebuddy"], apps: [],
            skillPath: ".codebuddy/skills/graphify/SKILL.md", instructionsPath: ".codebuddy/CODEBUDDY.md"
        ),
        CodingTool(
            id: "devin-cli", name: "Devin CLI", account: "A Devin account",
            commands: ["devin"], apps: [],
            skillPath: ".config/devin/skills/graphify/SKILL.md", instructionsPath: ".config/devin/AGENTS.md"
        ),
    ]

    private static func key(_ variable: String, _ label: String = "API key") -> ModelProvider.Setting {
        ModelProvider.Setting(variable: variable, label: label, placeholder: "Paste the key", isSecret: true, isRequired: true)
    }

    static let providers: [ModelProvider] = [
        ModelProvider(
            id: "anthropic", name: "Anthropic (Claude)", access: .apiKey,
            defaultModel: ChatEngine.anthropicDefaultModel, settings: [key("ANTHROPIC_API_KEY")],
            note: "Get a key at console.anthropic.com. Billed per use.", needsModel: false
        ),
        ModelProvider(
            id: "openai", name: "OpenAI (GPT)", access: .apiKey,
            defaultModel: "gpt-4.1-mini", settings: [key("OPENAI_API_KEY")],
            note: "Get a key at platform.openai.com. Billed per use.", needsModel: false
        ),
        ModelProvider(
            id: "gemini", name: "Google Gemini", access: .apiKey,
            defaultModel: "gemini-3-flash-preview", settings: [key("GEMINI_API_KEY")],
            note: "Get a key at aistudio.google.com. Has a free tier.", needsModel: false
        ),
        ModelProvider(
            id: "kimi", name: "Moonshot Kimi", access: .apiKey,
            defaultModel: "kimi-k2.6", settings: [key("MOONSHOT_API_KEY")],
            note: "Get a key at platform.moonshot.ai. Billed per use.", needsModel: false
        ),
        ModelProvider(
            id: "deepseek", name: "DeepSeek", access: .apiKey,
            defaultModel: "deepseek-v4-flash", settings: [key("DEEPSEEK_API_KEY")],
            note: "Get a key at platform.deepseek.com. Billed per use.", needsModel: false
        ),
        ModelProvider(
            id: "azure", name: "Azure OpenAI", access: .apiKey,
            defaultModel: "gpt-4o",
            settings: [
                key("AZURE_OPENAI_API_KEY"),
                ModelProvider.Setting(variable: "AZURE_OPENAI_ENDPOINT", label: "Endpoint", placeholder: "https://name.openai.azure.com", isSecret: false, isRequired: true),
            ],
            note: "Your organisation's Azure deployment. The model is the deployment name.", needsModel: false
        ),
        ModelProvider(
            id: "bedrock", name: "Amazon Bedrock", access: .apiKey,
            defaultModel: "anthropic.claude-3-5-sonnet-20241022-v2:0",
            settings: [
                ModelProvider.Setting(variable: "AWS_PROFILE", label: "AWS profile", placeholder: "default", isSecret: false, isRequired: true),
                ModelProvider.Setting(variable: "AWS_REGION", label: "Region", placeholder: "us-east-1", isSecret: false, isRequired: true),
            ],
            note: "Signs in with a profile from ~/.aws, so there's no key to paste here.", needsModel: false
        ),
        ModelProvider(
            id: "ollama", name: "Ollama", access: .local,
            defaultModel: "qwen2.5-coder:7b",
            settings: [
                ModelProvider.Setting(variable: "OLLAMA_BASE_URL", label: "Server", placeholder: "http://localhost:11434/v1", isSecret: false, isRequired: false),
            ],
            note: "Free and private. Install it from ollama.com, then pull a model.", needsModel: false
        ),
        ModelProvider(
            id: "openai-compatible", name: "LM Studio, llama.cpp or vLLM", access: .local,
            defaultModel: "the model your server serves",
            settings: [
                ModelProvider.Setting(variable: "OPENAI_BASE_URL", label: "Server", placeholder: "http://localhost:1234/v1", isSecret: false, isRequired: true),
            ],
            note: "Any server on this Mac that speaks the OpenAI API.", needsModel: true
        ),
    ]

    static let chatApps: [ChatApp] = [
        ChatApp(
            id: "claude-desktop", name: "Claude Desktop",
            detail: "Chats in the Claude app. Its Code tab is Claude Code, which is set up under Models.",
            apps: ["Claude.app"], configPath: "Library/Application Support/Claude/claude_desktop_config.json", format: .mcpServers
        ),
        ChatApp(
            id: "cursor", name: "Cursor",
            detail: "Cursor's agent and chat.",
            apps: ["Cursor.app"], configPath: ".cursor/mcp.json", format: .mcpServers
        ),
        ChatApp(
            id: "devin", name: "Devin Desktop",
            detail: "Devin Local, the agent that replaced Windsurf's Cascade.",
            apps: ["Devin.app"], configPath: ".config/devin/mcp_config.json", format: .mcpServers
        ),
        ChatApp(
            id: "windsurf", name: "Windsurf",
            detail: "Windsurf's Cascade agent. Windsurf became Devin Desktop in June 2026.",
            apps: ["Windsurf.app"], configPath: ".codeium/windsurf/mcp_config.json", format: .mcpServers,
            isRetired: true
        ),
        ChatApp(
            id: "vscode", name: "VS Code (Copilot Chat)",
            detail: "Agent mode in Copilot Chat.",
            apps: ["Visual Studio Code.app"], configPath: "Library/Application Support/Code/User/mcp.json", format: .vscode
        ),
        ChatApp(
            id: "lmstudio", name: "LM Studio",
            detail: "Chats with models on this Mac.",
            apps: ["LM Studio.app"], configPath: ".lmstudio/mcp.json", format: .mcpServers
        ),
    ]
}

// MARK: - Finding tools on this Mac

enum ToolLocator {
    /// Folders where command-line tools usually live. Apps launched from Finder don't get the shell's PATH.
    static func commandFolders(home: String) -> [String] {
        var folders = [
            home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.npm-global/bin",
            home + "/.bun/bin", home + "/.volta/bin", home + "/.cargo/bin", home + "/bin", home + "/.opencode/bin",
        ]
        let nvm = home + "/.nvm/versions/node"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm) {
            folders += versions.sorted().reversed().map { "\(nvm)/\($0)/bin" }
        }
        return folders
    }

    static func command(_ names: [String], home: String) -> String? {
        for folder in commandFolders(home: home) {
            for name in names where FileManager.default.isExecutableFile(atPath: "\(folder)/\(name)") {
                return "\(folder)/\(name)"
            }
        }
        return nil
    }

    static func app(_ names: [String], home: String) -> String? {
        for folder in ["/Applications", home + "/Applications"] {
            for name in names where FileManager.default.fileExists(atPath: "\(folder)/\(name)") {
                return "\(folder)/\(name)"
            }
        }
        return nil
    }

    static func isInstalled(_ tool: CodingTool, home: String) -> Bool {
        command(tool.commands, home: home) != nil || app(tool.apps, home: home) != nil
    }

    static func isInstalled(_ app: ChatApp, home: String) -> Bool {
        self.app(app.apps, home: home) != nil
    }
}

// MARK: - State

/// What's in a coding tool on this Mac.
struct CodingToolState: Equatable, Sendable {
    var isInstalled: Bool
    /// Graphitree's pointer is in the tool's instructions, so it reads the guide and asks first.
    /// Nothing else connects a tool.
    var isConnected: Bool
    /// graphify's skill, which earlier versions put in the tool. It only keeps the tool listed.
    var hasGraphifySkill: Bool

    static func read(_ tool: CodingTool, home: String) -> CodingToolState {
        let instructions = (try? String(contentsOfFile: tool.instructionsFile(home: home), encoding: .utf8)) ?? ""
        return CodingToolState(
            isInstalled: ToolLocator.isInstalled(tool, home: home),
            isConnected: AgentSetup.isConnected(instructions),
            hasGraphifySkill: FileManager.default.fileExists(atPath: tool.skillFile(home: home))
        )
    }
}

extension CodingTool {
    /// What AI Models says about the tool: what it does now, or what's needed first.
    func detail(_ state: CodingToolState) -> String {
        if !state.isInstalled {
            let places = "the \(commands.joined(separator: " or ")) command" + (apps.isEmpty ? "" : " or \(apps.joined(separator: ", "))")
            return "Graphitree looks for \(places). Install \(name), then come back."
        }
        return state.isConnected ? "Asks Graphitree before it reads code in your projects." : "Connect it, and it asks Graphitree before it reads code in your projects."
    }

    /// Said where the tool is offered as a model to add, which is only while its command is missing.
    var neededByChats: String? {
        graphitreeBackend == nil ? nil : "To answer your chats, Graphitree needs the \(commands.joined(separator: " or ")) command. Install \(name), then come back."
    }

    /// What connecting or disconnecting the tool changes, said before it's done. Connecting shows
    /// the lines themselves under this.
    func changeSummary(connect: Bool, home: String) -> String {
        let file = AgentGuide.abbreviate(instructionsFile(home: home))
        return connect
            ? "\(name) reads \(file) at the start of every session. This adds these lines to the end of it:"
            : "Removes Graphitree's lines from \(file). Everything else in it stays."
    }
}

// MARK: - Keys and settings

/// Secrets live in the login Keychain, one item per provider setting.
struct AIKeychain: Sendable {
    let service: String

    static let standard = AIKeychain(service: "Graphitree AI keys")

    func read(_ account: String) -> String? {
        Self.item(account, service: service)
    }

    private static func item(_ account: String, service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ value: String, for account: String) throws {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let data = Data(value.utf8)
        let status = SecItemUpdate(match as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = match
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "Graphitree: \(account)"
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(status: added) }
        } else if status != errSecSuccess {
            throw KeychainError(status: status)
        }
    }

    func delete(_ account: String) {
        Self.deleteItem(account, service: service)
    }

    private static func deleteItem(_ account: String, service: String) {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(match as CFDictionary)
    }

    struct KeychainError: LocalizedError {
        let status: OSStatus
        var errorDescription: String? {
            (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)"
        }
    }
}

/// Settings for the models the chats call directly. Secrets go to the Keychain, the rest to defaults.
struct AIProviderStore: @unchecked Sendable {
    let defaults: UserDefaults
    let keychain: AIKeychain

    static let standard = AIProviderStore(defaults: .standard, keychain: .standard)

    private static let settingsKey = "aiProviderSettings"
    static let modelVariable = "model"

    private func account(_ provider: ModelProvider, _ variable: String) -> String { "\(provider.id).\(variable)" }

    private var allPlain: [String: [String: String]] {
        defaults.dictionary(forKey: Self.settingsKey) as? [String: [String: String]] ?? [:]
    }

    /// Every saved value for the provider, secrets included, keyed by variable (and `model`).
    func values(for provider: ModelProvider) -> [String: String] {
        var result = allPlain[provider.id] ?? [:]
        for setting in provider.settings where setting.isSecret {
            if let secret = keychain.read(account(provider, setting.variable)) { result[setting.variable] = secret }
        }
        return result
    }

    func isConfigured(_ provider: ModelProvider) -> Bool {
        let saved = values(for: provider)
        // A provider with nothing to fill in still counts as set up only once it's been saved.
        guard allPlain[provider.id] != nil || provider.settings.contains(where: \.isSecret) else { return false }
        let settingsFilled = provider.settings.filter(\.isRequired).allSatisfy { !(saved[$0.variable] ?? "").isEmpty }
        let modelFilled = !provider.needsModel || !(saved[Self.modelVariable] ?? "").isEmpty
        return settingsFilled && modelFilled
    }

    func save(_ values: [String: String], for provider: ModelProvider) throws {
        var plain: [String: String] = [:]
        for setting in provider.settings {
            let value = (values[setting.variable] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if setting.isSecret {
                if value.isEmpty { continue } // Leaving a key blank keeps the saved one.
                try keychain.save(value, for: account(provider, setting.variable))
            } else if !value.isEmpty {
                plain[setting.variable] = value
            }
        }
        let model = (values[Self.modelVariable] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.isEmpty { plain[Self.modelVariable] = model }
        var all = allPlain
        all[provider.id] = plain
        defaults.set(all, forKey: Self.settingsKey)
    }

    func remove(_ provider: ModelProvider) {
        for setting in provider.settings where setting.isSecret {
            keychain.delete(account(provider, setting.variable))
        }
        var all = allPlain
        all[provider.id] = nil
        defaults.set(all, forKey: Self.settingsKey)
    }
}

// MARK: - The chats' model

/// Only `GraphRebuilder` still makes graphify's steps from this, and it goes with it. The chats use
/// `Billing`. A second pass after `graphify update`: `graphify extract`, which sends new or changed docs,
/// papers and images to a model, then `graphify label`, which names new groups with it.
struct DocsPass: Equatable, Sendable {
    enum Billing: Equatable, Sendable {
        case plan
        case apiAccount
        case thisMac
    }

    let name: String
    let backend: String
    let model: String?
    let environment: [String: String]
    let billing: Billing
    /// The Python module graphify needs for this backend, if any.
    let module: String?

    /// `extract` reads the docs; `label --missing-only` then names only the groups that have no
    /// real name yet (update gives them stand-ins) and rewrites the report, which `extract` leaves alone.
    func steps(root: String) -> [[String]] {
        [
            ["extract", root, "--backend", backend] + (model.map { ["--model", $0] } ?? []),
            ["label", root, "--missing-only", "--backend=\(backend)"] + (model.map { ["--model=\($0)"] } ?? []),
        ]
    }
}

/// Which model the Playbook and Workflow chats talk to. Stored as a coding tool's or provider's id.
/// The names are from when the same model also built the graph, so a choice made then still holds.
enum BuildChoice {
    static let defaultsKey = "buildModel"

    /// Every choice that is set up right now, as (id, name).
    static func options(home: String, store: AIProviderStore) -> [(id: String, name: String)] {
        var result: [(String, String)] = []
        for tool in AICatalog.codingTools where tool.graphitreeBackend != nil && ToolLocator.command(tool.commands, home: home) != nil {
            result.append((tool.id, "\(tool.name), with your plan"))
        }
        for provider in AICatalog.providers where provider.answersChats && store.isConfigured(provider) {
            result.append((provider.id, provider.name))
        }
        return result
    }

    /// graphify gives each call 10 minutes, then throws the work away and retries the chunk in
    /// halves. A Claude Code call over a chunk heavy with images can need longer than that, so it
    /// gets 30 minutes: a slow chunk finishes once instead of being paid for again in pieces.
    static func environment(forCodingBackend backend: String) -> [String: String] {
        backend == "claude-cli" ? ["GRAPHIFY_API_TIMEOUT": "1800"] : [:]
    }
}

// MARK: - MCP settings files

/// How a chat app starts Graphitree's MCP server: the command line inside Graphitree.app, told which graph to use.
struct MCPLaunch: Equatable, Sendable {
    let command: String
    let args: [String]

    static func graphitree(cli: String, outDirectory: String) -> MCPLaunch {
        MCPLaunch(command: cli, args: ["mcp", "--graph", outDirectory])
    }
}

/// The `graphitree` command: it ships inside Graphitree.app and is linked into `~/.local/bin`.
enum CommandLineTool {
    static let executableName = "graphitree-cli"
    static let commandName = "graphitree"

    /// The copy inside the running app, when there is one.
    static var bundledPath: String? { Bundle.main.url(forAuxiliaryExecutable: executableName)?.path }

    static func linkPath(home: String) -> String { home + "/.local/bin/" + commandName }

    /// Where the link points, or nil when there's no link.
    static func linkTarget(home: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath(home: home))
    }

    static func isInstalled(home: String) -> Bool { FileManager.default.isExecutableFile(atPath: linkPath(home: home)) }

    /// How to run it from a shell: by name once it's linked, else the app's own copy by its path.
    static func shellCommand(home: String, bundled: String? = bundledPath) -> String? {
        isInstalled(home: home) ? commandName : bundled.map { "\"\($0)\"" }
    }

    /// Links the command. Never replaces a real file someone else put there.
    static func link(to target: String, home: String) throws {
        let fileManager = FileManager.default
        let path = linkPath(home: home)
        try fileManager.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if (try? fileManager.attributesOfItem(atPath: path)) != nil || linkTarget(home: home) != nil {
            guard linkTarget(home: home) != nil else {
                throw PlaybookError(message: "\(AgentGuide.abbreviate(path)) is already a file that isn't Graphitree's, so it was left alone.")
            }
            try fileManager.removeItem(atPath: path)
        }
        try fileManager.createSymbolicLink(atPath: path, withDestinationPath: target)
    }

    /// Removes the link if it's Graphitree's.
    static func unlink(home: String) {
        guard let target = linkTarget(home: home), target.hasSuffix("/" + executableName) else { return }
        try? FileManager.default.removeItem(atPath: linkPath(home: home))
    }
}

extension AgentSetup {
    private static func serversKey(_ format: ChatApp.Format) -> String {
        format == .vscode ? "servers" : "mcpServers"
    }

    static func mcpEntry(_ format: ChatApp.Format, launch: MCPLaunch) -> [String: Any] {
        var entry: [String: Any] = ["command": launch.command, "args": launch.args]
        if format == .vscode { entry["type"] = "stdio" }
        return entry
    }

    /// Adds or replaces Graphitree's server, keeping every other setting and server. graphify's own
    /// server, which earlier versions set up, goes, since Graphitree's answers the same questions.
    static func mcpConfig(_ data: Data?, format: ChatApp.Format, launch: MCPLaunch) throws -> Data {
        var root = try parseObject(data)
        var servers = root[serversKey(format)] as? [String: Any] ?? [:]
        if isGraphifyServe(servers[legacyServerName]) { servers[legacyServerName] = nil }
        servers[serverName] = mcpEntry(format, launch: launch)
        root[serversKey(format)] = servers
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    static func mcpConfigRemovingServer(_ data: Data, format: ChatApp.Format) throws -> Data {
        var root = try parseObject(data)
        var servers = root[serversKey(format)] as? [String: Any] ?? [:]
        servers[serverName] = nil
        if isGraphifyServe(servers[legacyServerName]) { servers[legacyServerName] = nil }
        root[serversKey(format)] = servers
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// Only graphify's own server is replaced under the old name, never something else called that.
    private static func isGraphifyServe(_ entry: Any?) -> Bool {
        ((entry as? [String: Any])?["args"] as? [String])?.contains("graphify.serve") == true
    }

    static func mcpHasServer(_ data: Data?, format: ChatApp.Format) -> Bool {
        guard let root = try? parseObject(data), let servers = root[serversKey(format)] as? [String: Any] else { return false }
        return servers[serverName] != nil
    }

    /// The settings with Graphitree's server told to use another folder, or nil when it isn't using
    /// `old`. Nothing else changes, not even the order.
    static func mcpPointing(_ data: Data, format: ChatApp.Format, from old: String, to new: String) -> Data? {
        guard var root = try? parseObject(data), var servers = root[serversKey(format)] as? [String: Any],
              var entry = servers[serverName] as? [String: Any], var args = entry["args"] as? [String],
              let place = args.firstIndex(of: "--graph").map({ $0 + 1 }), args.indices.contains(place),
              WorkflowServing.standard(args[place]) == WorkflowServing.standard(old) else { return nil }
        let given = args[place]
        args[place] = new
        entry["args"] = args
        servers[serverName] = entry
        root[serversKey(format)] = servers
        // Writing the whole file again would put it in another order, so only the folder's text is
        // replaced, as long as that gives the same settings.
        func written(_ text: String) -> String { (try? JSONEncoder().encode(text)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
        let text = String(decoding: data, as: UTF8.self)
        for form in [written(given), written(given).replacingOccurrences(of: "\\/", with: "/")] {
            let updated = Data(text.replacingOccurrences(of: form, with: written(new).replacingOccurrences(of: "\\/", with: "/")).utf8)
            if let read = try? parseObject(updated), (read as NSDictionary).isEqual(to: root) { return updated }
        }
        return try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// The servers that aren't Graphitree's, each as its name and how it's started, or nil when the
    /// settings can't be read.
    static func mcpOtherServers(_ data: Data, format: ChatApp.Format) -> [String]? {
        guard let root = try? parseObject(data) else { return nil }
        return (root[serversKey(format)] as? [String: Any] ?? [:]).filter { $0.key != serverName }.sorted { $0.key < $1.key }.map { name, entry in
            let entry = entry as? [String: Any] ?? [:]
            return "\(name): " + ([entry["command"] as? String ?? ""] + (entry["args"] as? [String] ?? [])).joined(separator: " ")
        }
    }

    /// The entry as it would appear in the file, for the preview.
    static func mcpPreview(_ format: ChatApp.Format, launch: MCPLaunch) -> String {
        let entry = [serverName: mcpEntry(format, launch: launch)]
        let data = (try? JSONSerialization.data(withJSONObject: [serversKey(format): entry], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func parseObject(_ data: Data?) throws -> [String: Any] {
        guard let data, !data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) else { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MCPConfigError.notAnObject
        }
        return object
    }

    enum MCPConfigError: LocalizedError {
        case notAnObject
        var errorDescription: String? { "The settings file isn't a JSON object, so Graphitree left it alone." }
    }
}
