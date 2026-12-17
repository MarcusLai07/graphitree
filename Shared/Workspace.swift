import Foundation

struct RuleRow: Identifiable, Hashable, Sendable {
    let id: String
    let batch: String?
    let at: Date
    let summary: String
    let affects: String
    let isKeep: Bool
    /// True when nothing in the current graph matches this rule any more.
    let isOrphaned: Bool
}

struct WorkspaceSnapshot: Sendable {
    let overview: OverviewData
    let findings: [Detector: [Finding]]
    let rules: [RuleRow]
    /// How each project's last refresh went.
    let projects: [ProjectStatus]
    let unreadableLogLines: Int
    let canUndo: Bool

    func count(_ detector: Detector) -> Int { findings[detector]?.count ?? 0 }
}

/// The index the screens read, plus your decisions. Not thread-safe: callers must serialise access.
final class Workspace: @unchecked Sendable {
    let source: GraphSource
    private let index: GraphIndex
    private var log: CurationLog
    private var rules: RuleSet
    private var effects: [String: GraphIndex.RuleEffect] = [:]
    /// The index as it was last shown.
    private var seen: GraphIndex.Version

    var logURL: URL { source.outDirectory.appendingPathComponent("curation.jsonl") }

    convenience init(source: GraphSource, cacheDirectory: URL) throws {
        try self.init(source: source, index: .openCombined(source: source, cacheDirectory: cacheDirectory))
    }

    init(source: GraphSource, index: GraphIndex) throws {
        self.source = source
        self.index = index
        log = try CurationLog(url: source.outDirectory.appendingPathComponent("curation.jsonl"))
        rules = RuleSet(entries: log.entries)
        // Before the rules, so that what's written meanwhile counts as new.
        seen = try index.version()
        effects = try index.apply(rules)
    }

    /// What to show when another process, or a refresh, has written to the index since the last
    /// look. Nil when none has. The map is drawn again only when something in a project changed.
    func catchUp() throws -> (snapshot: WorkspaceSnapshot, isRedrawn: Bool)? {
        let now = try index.version()
        guard now != seen else { return nil }
        let isRedrawn = now.contents != seen.contents
        // Whoever wrote it may have read your decisions before the last one was made.
        if isRedrawn { effects = try index.apply(rules) }
        let news = try snapshot()
        // Last, so that a look that fails is made again.
        seen = now
        return (news, isRedrawn)
    }

    // MARK: - Decisions

    func perform(_ actions: [CurationAction]) throws -> WorkspaceSnapshot {
        guard !actions.isEmpty else { return try snapshot() }
        try log.append(log.entries(for: actions))
        return try refreshRules()
    }

    func undo(ruleIDs: [String]) throws -> WorkspaceSnapshot {
        guard !ruleIDs.isEmpty else { return try snapshot() }
        try log.append(log.revocations(of: ruleIDs))
        return try refreshRules()
    }

    /// Reverses the most recent batch that still has live rules.
    func undoLastBatch() throws -> WorkspaceSnapshot {
        guard let last = rules.active.last else { return try snapshot() }
        let ids = rules.active.filter { $0.batch != nil && $0.batch == last.batch }.map(\.id)
        return try undo(ruleIDs: ids.isEmpty ? [last.id] : ids)
    }

    private func refreshRules() throws -> WorkspaceSnapshot {
        rules = RuleSet(entries: log.entries)
        effects = try index.apply(rules)
        return try snapshot()
    }

    func projectSizes() throws -> [(project: String, nodes: Int)] { try index.projectSizes() }

    func nodeCount(inProject project: String) throws -> Int { try index.nodeCount(inProject: project) }

    // MARK: - Reading

    func snapshot() throws -> WorkspaceSnapshot {
        WorkspaceSnapshot(
            overview: try index.overview(),
            findings: try index.findings(rules: rules),
            rules: ruleRows(),
            projects: try index.projectStatuses(),
            unreadableLogLines: log.unreadableLines,
            canUndo: !rules.active.isEmpty
        )
    }

    func details(for finding: Finding) throws -> [FindingDetail] {
        try index.details(for: finding)
    }

    func search(_ text: String) throws -> [OutlineItem] {
        try index.search(text)
    }

    func outlineChildren(of parent: OutlineItem?) throws -> [OutlineItem] {
        try index.outlineChildren(of: parent)
    }

    func rootLevel() throws -> SceneLevel { try index.rootLevel() }

    func childLevel(of level: SceneLevel, nodeID: String) -> SceneLevel? {
        index.childLevel(of: level, nodeID: nodeID)
    }

    func title(of level: SceneLevel) throws -> String { try index.title(of: level) }

    func scene(at level: SceneLevel, showHidden: Bool, nodeLimit: Int = GraphScene.nodeLimit) throws -> GraphScene {
        try index.scene(at: level, showHidden: showHidden, nodeLimit: nodeLimit)
    }

    func ringScene(at level: SceneLevel, showHidden: Bool, nodeLimit: Int = GraphScene.nodeLimit) throws -> GraphScene {
        try index.ringScene(at: level, showHidden: showHidden, nodeLimit: nodeLimit)
    }

    var guideURL: URL { source.outDirectory.appendingPathComponent(AgentGuide.fileName) }
    var playbookMarkdownPath: String { source.outDirectory.appendingPathComponent(PlaybookFile.markdownName).path }

    /// The agent guide: how to ask, then what's here.
    func agentGuideText(findings: [Detector: [Finding]], overview: OverviewData, now: Date = .now) throws -> String {
        var (projects, others) = try index.guideProjects()
        for index in projects.indices {
            projects[index].purpose = readmePurpose(of: projects[index].name)
        }
        let traps = ReviewQueue.ordered(findings[.generated] ?? []).prefix(4).filter { $0.count >= 100 }.map {
            "`\($0.location)` is generated code (\($0.affects)). Read what it's generated from instead."
        }
        let hasPlaybook = FileManager.default.fileExists(atPath: playbookMarkdownPath)
        let places = ProjectPlaces(source: source, leftOut: (try? LeftOut.now(for: source)) ?? LeftOut(lines: []))
        return AgentGuide.text(AgentGuide.Inputs(
            root: source.rootPath,
            projects: projects,
            otherProjects: others,
            visibleItems: overview.visibleNodes,
            traps: Array(traps),
            generatedAt: now,
            playbookPath: hasPlaybook ? playbookMarkdownPath : nil,
            playbookSummary: hasPlaybook ? PlaybookFile.guideSummary(PlaybookFile.load(from: source.outDirectory)) : [],
            folders: guideFolders(),
            graphs: places.graphs.map { GuideGraph(name: $0.name, projects: $0.projects) },
            command: CommandLineTool.shellCommand(home: NSHomeDirectory())
        ))
    }

    /// The person's folder labels.
    private func guideFolders() -> [GuideFolder] {
        guard source.scheme.singleRepoName == nil, let map = FolderFile.load(from: source.outDirectory) else { return [] }
        return map.folders.map { label in
            GuideFolder(path: label.path, purpose: label.purpose, note: label.note, holdsProjects: label.holdsProjects, isIncluded: label.isIncluded)
        }
    }

    /// The first sentence of a project's README, if it has one.
    private func readmePurpose(of project: String) -> String? {
        let folder = source.scheme.singleRepoName != nil ? source.rootPath : SourcePath.absolute(project, root: source.rootPath)
        for name in ["README.md", "readme.md", "Readme.md", "README"] {
            let path = (folder as NSString).appendingPathComponent(name)
            guard let handle = FileHandle(forReadingAtPath: path) else { continue }
            defer { try? handle.close() }
            let data = (try? handle.read(upToCount: 8_192)) ?? Data()
            return AgentGuide.purpose(fromReadme: String(decoding: data, as: UTF8.self))
        }
        return nil
    }

    func writeAgentGuide(_ text: String) throws {
        try AgentSetup.write(text, to: guideURL.path)
    }

    /// What a question's words are found in, across every project.
    func ask(_ question: String) throws -> [AnswerItem] {
        try index.searchItems(question, in: try index.projectStatuses().map(\.project))
    }

    func reviewScene(for finding: Finding) throws -> GraphScene {
        try index.reviewScene(for: finding)
    }

    func location(ofNode id: String) throws -> NodeLocation? {
        try index.location(ofNode: id)
    }

    func nodeDetail(id: String) throws -> NodeDetail? {
        guard let node = try index.nodeRow(id: id) else { return nil }
        let (neighbours, total) = try index.neighbours(of: id)
        let ruleID = rules.hidingRule(for: node.facts)
        let rule = ruleID.flatMap { id in rules.active.first { $0.id == id } }
        return NodeDetail(
            id: id,
            label: node.label,
            path: node.facts.path,
            location: node.location,
            project: node.facts.project,
            fileType: node.facts.fileType,
            communityLabel: node.communityLabel,
            isHidden: node.hidden,
            hidingRuleID: ruleID,
            hidingRuleSummary: rule.map(Self.summary),
            absolutePath: node.facts.path.isEmpty ? nil : source.existingPath(for: node.facts.path),
            neighbours: neighbours,
            neighbourTotal: total
        )
    }

    private func ruleRows() -> [RuleRow] {
        let parser = ISO8601DateFormatter()
        let orphaned = (try? index.orphanedRules(rules)) ?? []
        return rules.active.reversed().map { entry in
            let effect = effects[entry.id] ?? GraphIndex.RuleEffect()
            return RuleRow(
                id: entry.id,
                batch: entry.batch,
                at: parser.date(from: entry.at) ?? .distantPast,
                summary: Self.summary(of: entry),
                affects: orphaned.contains(entry.id) ? "Matches nothing" : Self.affects(entry, effect: effect),
                isKeep: entry.op == CurationEntry.Op.keep,
                isOrphaned: orphaned.contains(entry.id)
            )
        }
    }

    private static func summary(of entry: CurationEntry) -> String {
        switch entry.op {
        case CurationEntry.Op.hidePath: return "Hide \(entry.glob ?? "")"
        case CurationEntry.Op.hideNode: return "Hide \(entry.note ?? entry.node ?? "")"
        case CurationEntry.Op.hideConfigLabel: return "Hide config key \(entry.label ?? "")"
        case CurationEntry.Op.rejectEdges: return "Reject cross-project code links on \(entry.note ?? entry.target ?? "")"
        case CurationEntry.Op.rejectEdge: return "Reject link \(entry.note ?? "")"
        case CurationEntry.Op.keep: return "Keep \(entry.note ?? entry.finding ?? "")"
        default: return entry.op
        }
    }

    private static func affects(_ entry: CurationEntry, effect: GraphIndex.RuleEffect) -> String {
        switch entry.op {
        case CurationEntry.Op.keep: return "Stays out of the queue"
        case CurationEntry.Op.rejectEdges, CurationEntry.Op.rejectEdge:
            return "\(effect.edges.formatted()) \(effect.edges == 1 ? "link" : "links")"
        default:
            return "\(effect.nodes.formatted()) \(effect.nodes == 1 ? "item" : "items")"
        }
    }
}
