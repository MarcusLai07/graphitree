import Foundation

// Who a team's roles can run on: the AIs connected on this Mac, their models, and each model's efforts.

/// An AI a role can run on: a coding tool with its own sign-in, which a lead can start with a model
/// and an effort. The raw values are saved in front of a model's name.
enum WorkflowAI: String, CaseIterable, Identifiable, Sendable {
    case claude, codex

    var id: String { rawValue }
    /// What its models are called together.
    var title: String { self == .claude ? "Claude" : "GPT" }
    /// The tool that runs them.
    var toolName: String { self == .claude ? "Claude Code" : "Codex" }

    /// The tool in AI Models.
    private var tool: CodingTool? {
        let id = self == .claude ? "claude-code" : "codex"
        return AICatalog.codingTools.first { $0.id == id }
    }

    /// The command that starts a worker.
    var command: String { rawValue }

    /// Whether AI Models lists it under Connected. File checks only.
    func isConnected(home: String) -> Bool {
        tool.map { $0.isListedConnected(CodingToolState.read($0, home: home), home: home) } ?? false
    }

    /// Whether it can start a worker here: with its command, or for Claude from its app.
    func canStart(home: String) -> Bool {
        ToolLocator.command([command], home: home) != nil || (self == .claude && ToolLocator.app(["Claude.app"], home: home) != nil)
    }
}

/// A model a role can run on. Saved as `opus` for Claude's, and `codex/gpt-6.3-astra` for another AI's.
struct WorkflowModel: Hashable, Identifiable, Sendable {
    let ai: WorkflowAI
    /// What the tool's own `--model` takes.
    let name: String

    private init(ai: WorkflowAI, name: String) {
        self.ai = ai
        self.name = name
    }

    // Each stands for the newest of its kind.
    static let sonnet = WorkflowModel(ai: .claude, name: "sonnet")
    static let opus = WorkflowModel(ai: .claude, name: "opus")
    static let fable = WorkflowModel(ai: .claude, name: "fable")
    /// Cheapest first. Haiku is left out on purpose: in tests the lead's own context grew most with it.
    static let claude = [sonnet, opus, fable]

    /// Nil when it isn't a model a role can have. The name goes into the command that starts a worker,
    /// and a workflow can come from someone else, so only a plain name counts.
    init?(_ saved: String) {
        if let known = Self.claude.first(where: { $0.name == saved }) {
            self = known
            return
        }
        let parts = saved.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let ai = WorkflowAI(rawValue: String(parts[0])), ai != .claude else { return nil }
        let name = String(parts[1])
        func isPlain(_ letter: Character) -> Bool { letter.isASCII && (letter.isLetter || letter.isNumber) }
        guard name.count <= 64, let first = name.first, isPlain(first), name.allSatisfy({ isPlain($0) || "._-".contains($0) }) else { return nil }
        self.init(ai: ai, name: name)
    }

    var id: String { ai == .claude ? name : "\(ai.rawValue)/\(name)" }
    var title: String { ai == .claude ? name.capitalized : CodexSessions.displayName(for: name) }
    /// What the lead reads.
    var told: String { ai == .claude ? name : "\(name) on \(ai.toolName)" }
}

extension WorkflowModel: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let saved = try container.decode(String.self)
        guard let model = WorkflowModel(saved) else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a model a role can have") }
        self = model
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(id)
    }
}

/// What a role runs on, and where. Nil is not set: a worker follows the lead's model and effort and
/// the team's place, and the lead is whatever the person opened.
struct WorkflowRunsOn: Codable, Equatable, Sendable {
    /// Lowest first. The raw values are what the tools take. Low is left out as too little for this
    /// work, and Codex's ultra and persistent because they start agents of their own or don't stop.
    enum Effort: String, Codable, CaseIterable, Identifiable, Comparable, Sendable {
        case medium, high, xhigh, max

        var id: String { rawValue }
        var title: String { self == .xhigh ? "Extra high" : rawValue.capitalized }

        static func < (one: Effort, other: Effort) -> Bool { allCases.firstIndex(of: one)! < allCases.firstIndex(of: other)! }
    }

    var model: WorkflowModel?
    var effort: Effort?
    var host: WorkflowTeam.Host?

    /// Whether the model or the effort is higher than the other's. What isn't set isn't held against
    /// anything, and neither is another AI's model.
    func isAbove(_ other: WorkflowRunsOn) -> Bool {
        if let mine = effort, let theirs = other.effort, mine > theirs { return true }
        guard let mine = model.flatMap(WorkflowModel.claude.firstIndex), let theirs = other.model.flatMap(WorkflowModel.claude.firstIndex) else { return false }
        return mine > theirs
    }
}

extension WorkflowRunsOn {
    /// A part that can't be read is not set, so the others are kept.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        model = try? values.decodeIfPresent(WorkflowModel.self, forKey: .model)
        effort = try? values.decodeIfPresent(Effort.self, forKey: .effort)
        host = try? values.decodeIfPresent(WorkflowTeam.Host.self, forKey: .host)
    }
}

/// What the Team tab can offer on this Mac.
struct WorkflowChoices: Equatable, Sendable {
    struct Option: Equatable, Sendable {
        let model: WorkflowModel
        /// Lowest first.
        let efforts: [WorkflowRunsOn.Effort]
    }

    struct Connected: Equatable, Sendable {
        let ai: WorkflowAI
        /// Empty when the tool hasn't listed its models yet.
        var options: [Option]
    }

    /// The connected AIs, Claude first.
    var models: [Connected]
    var hasHerdr: Bool
    var hasClaudeApp: Bool
    /// Connected, but without the command that starts a worker.
    var withoutCommand: [WorkflowAI] = []

    static func read(home: String) -> WorkflowChoices {
        let connected = WorkflowAI.allCases.filter { $0.isConnected(home: home) }
        return WorkflowChoices(
            models: connected.filter { $0.canStart(home: home) }.map { ai in
                Connected(ai: ai, options: ai == .claude ? WorkflowModel.claude.map { Option(model: $0, efforts: WorkflowRunsOn.Effort.allCases) } : codexModels(home: home))
            },
            // Another program could be called hc, so Herdr is both of its commands.
            hasHerdr: ["hc", "herdr-app"].allSatisfy { ToolLocator.command([$0], home: home) != nil },
            hasClaudeApp: ToolLocator.app(["Claude.app"], home: home) != nil,
            withoutCommand: connected.filter { !$0.canStart(home: home) }
        )
    }

    /// The models Codex last listed for the person's account, best first, each with its efforts. Codex
    /// saves them for its own menu, and only that part of the file is read. Reading them here means
    /// there's no list in Graphitree to go out of date.
    private static func codexModels(home: String) -> [Option] {
        struct Entry: Decodable {
            struct Level: Decodable { let effort: String }
            let slug: String
            let visibility: String
            let priority: Int?
            let supported_reasoning_levels: [Level]
        }
        /// One that can't be read doesn't take the others with it.
        struct Loose: Decodable {
            let entry: Entry?
            init(from decoder: Decoder) throws { entry = try? Entry(from: decoder) }
        }
        struct Saved: Decodable { let models: [Loose] }
        guard let data = FileManager.default.contents(atPath: home + "/.codex/models_cache.json"), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return [] }
        let entries = saved.models.compactMap(\.entry).filter { $0.visibility == "list" }
        return entries.sorted { ($0.priority ?? .max) < ($1.priority ?? .max) }.compactMap { entry in
            guard let model = WorkflowModel("codex/" + entry.slug) else { return nil }
            return Option(model: model, efforts: entry.supported_reasoning_levels.compactMap { WorkflowRunsOn.Effort(rawValue: $0.effort) }.sorted())
        }
    }

    // MARK: Menus

    /// The models a role can be given. A worker on another AI than the lead's needs Herdr.
    func models(for role: WorkflowRole, in team: WorkflowTeam) -> [Connected] {
        models.filter { !$0.options.isEmpty && (role == .lead || hasHerdr || $0.ai == team.ai(of: .lead)) }
    }

    /// The efforts of the model a role runs on: its own, or the lead's. All of them when that isn't known.
    func efforts(for role: WorkflowRole, in team: WorkflowTeam) -> [WorkflowRunsOn.Effort] {
        guard let model = team.runsOn(role).model ?? team.runsOn(.lead).model else { return WorkflowRunsOn.Effort.allCases }
        return option(model)?.efforts ?? WorkflowRunsOn.Effort.allCases
    }

    func option(_ model: WorkflowModel) -> Option? { models.lazy.flatMap(\.options).first { $0.model == model } }

    /// The places workers can open on this Mac, and the one that's set even when it isn't here.
    func hosts(keeping set: WorkflowTeam.Host?) -> [WorkflowTeam.Host] {
        [.sessions, .herdr, .subagents, .auto].filter { isHere($0) || $0 == set }
    }

    struct Place: Equatable, Sendable {
        /// Nil follows the one setting for every worker.
        let host: WorkflowTeam.Host?
        let title: String
    }

    /// The places a role's row offers, or none when there's nothing to pick: the person opens the
    /// lead, and only Herdr runs a worker on another AI than the lead's.
    func places(for role: WorkflowRole, in team: WorkflowTeam) -> [Place] {
        guard role != .lead, !team.isOnAnotherAI(role) else { return [] }
        let canUseApp = team.ai(of: role) == .claude
        let follows = canUseApp || team.host != .sessions ? "As above: \(team.host.title)" : "\(WorkflowTeam.Host.herdr.title) instead"
        return [Place(host: nil, title: follows)]
            + hosts(keeping: place(of: role, in: team)).filter { canUseApp || $0 != .sessions }.map { Place(host: $0, title: $0.title) }
    }

    /// The one of those that's picked. One it can't use shows as where it really opens.
    func place(of role: WorkflowRole, in team: WorkflowTeam) -> WorkflowTeam.Host? {
        team.runsOn(role).host == nil ? nil : team.host(of: role)
    }

    func isHere(_ host: WorkflowTeam.Host) -> Bool {
        switch host {
        case .auto, .subagents: return true
        case .herdr: return hasHerdr
        case .sessions: return hasClaudeApp
        }
    }

    // MARK: Notes

    /// What won't run the way it's set, or can't be picked here, and what to do about it.
    func notes(for workflow: Workflow) -> [String] {
        let team = workflow.team
        let workers = workflow.teamRoles.filter { $0 != .lead }
        func opening(in host: WorkflowTeam.Host) -> [WorkflowRole] { workers.filter { team.host(of: $0) == host } }
        func list(_ roles: [WorkflowRole]) -> String {
            let names = roles.map(\.title)
            return names.count < 2 ? names.joined() : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
        var notes: [String] = []
        // What the table names and this Mac doesn't have.
        for role in workflow.teamRoles {
            let set = team.runsOn(role)
            // A role with neither is on the lead's, which has its own note.
            if set.model != nil || set.effort != nil, let model = set.model ?? team.runsOn(.lead).model,
               let effort = set.effort ?? team.runsOn(.lead).effort, !efforts(for: role, in: team).contains(effort) {
                notes.append(set.effort != nil ? "\(role.title) is set to \(effort.title.lowercased()) effort, which \(model.title) doesn't have. Pick another."
                             : "\(role.title) follows the lead to \(effort.title.lowercased()) effort, which \(model.title) doesn't have. Pick one for it.")
            }
            guard let model = set.model, option(model) == nil, !withoutCommand.contains(model.ai) else { continue }
            guard let connected = models.first(where: { $0.ai == model.ai }) else {
                notes.append("\(role.title) is set to \(model.title), and \(model.ai.toolName) isn't connected on this Mac. Connect it in AI Models, or pick another model.")
                continue
            }
            if !connected.options.isEmpty { notes.append("\(role.title) is set to \(model.title), which \(model.ai.toolName) doesn't list for your account. Pick another model.") }
        }
        for connected in models where connected.options.isEmpty {
            notes.append("\(connected.ai.toolName) is connected, but it hasn't listed its models on this Mac yet. Run it once, then come back.")
        }
        for ai in withoutCommand {
            notes.append("\(ai.toolName) is connected, but Graphitree can't find its \(ai.command) command, which starts a worker. Install \(ai.toolName)'s command line tool, then come back.")
        }
        if models.isEmpty, notes.isEmpty {
            notes.append("No AI that can run a worker is connected on this Mac. Connect Claude Code or Codex in AI Models, and their models show here.")
        }
        // Without Claude, a lead that isn't set stands in every other role's way.
        let leadFirst = team.runsOn(.lead).model == nil && !(models.map(\.ai) + withoutCommand).contains(.claude) ? models.first { !$0.options.isEmpty } : nil
        if let other = leadFirst?.ai.title {
            notes.append("Lead isn't set, so it counts as Claude, which isn't connected on this Mac. Set Lead to a \(other) model, and the others can be on \(other) too.")
        }
        // Where they can't open.
        if team.leadSkill == nil, workers.contains(where: { [.herdr, .sessions].contains(team.host(of: $0)) }) {
            let stuck = workers.filter(team.isOnAnotherAI)
            return notes + ["Graphitree's short instructions run every worker inside the lead's session. To open them anywhere else, pick a skill that knows how, under How to lead."
                            + (stuck.first.map { " Until then, \(list(stuck)) can't run on \(team.ai(of: $0).title)." } ?? "")]
        }
        for (host, name) in [(WorkflowTeam.Host.herdr, "Herdr"), (.sessions, "The Claude app")] where !isHere(host) && !opening(in: host).isEmpty {
            notes.append("\(name) isn't on this Mac, so \(list(opening(in: host))) can't open there. Install it, or pick another place or model.")
        }
        if !hasHerdr, leadFirst == nil, opening(in: .herdr).isEmpty, let other = models.first(where: { $0.ai != team.ai(of: .lead) && !$0.options.isEmpty }) {
            notes.append("Only the lead can be on \(other.ai.title) for now: a \(other.ai.title) worker opens in Herdr, which isn't on this Mac.")
        }
        let inClaude = opening(in: .sessions)
        guard hasClaudeApp, !inClaude.isEmpty else { return notes }
        notes.append("Open the lead in the Claude app. From Herdr or a terminal it can't open sub-sessions, so those workers run inside its own session.")
        let above = inClaude.filter { team.runsOn($0).isAbove(team.runsOn(.lead)) }
        if !above.isEmpty {
            notes.append("A Claude app sub-session can't go above its lead. \(list(above)) "
                         + (above.count == 1 ? "is set higher, so it runs inside the lead's session." : "are set higher, so they run inside the lead's session."))
        }
        return notes
    }
}
