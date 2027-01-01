import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    enum State {
        case loading
        case ready(WorkspaceSnapshot)
        /// Graphitree's folder isn't there yet, so nobody has said which projects to map.
        case nothingMapped
        case failed(String)
    }

    /// Graphitree's own copy of codegraph, which reads the code.
    enum CodegraphState: Equatable { case missing, installing(CodegraphSetup.Step), failed(String), ready }

    private(set) var state: State = .loading
    private(set) var outDirectory: URL
    /// Increases whenever what the map shows changes, so open detail lists know to reload.
    private(set) var revision = 0
    /// Bumped when a setting outside the graph changes, so panels reread it without redrawing the graph.
    private(set) var settingsRevision = 0
    private(set) var catalog: [GraphEntry] = []
    var errorMessage: String?
    /// Changes to the workflow wait to be reviewed, so its row in the rail says so.
    var workflowChangesWait = false
    /// Goes up when those changes are kept or the playbook is saved, so Workflow and the Playbook's chat
    /// take it in when they're open in another window.
    var workflowWrites = 0

    private(set) var codegraph: CodegraphState = .missing
    /// "Not now" on the install or the move screen, until the next launch.
    private(set) var isPutOff = false

    /// The project being refreshed, and how many of them are done.
    private(set) var refreshing: String?
    private(set) var refreshCount: (done: Int, of: Int) = (0, 0)
    /// Why no project could be refreshed at all. One that fails says so in its own status.
    private(set) var refreshError: String?

    /// The old folder, while Graphitree's files are still in it.
    private(set) var folderToMove: URL?
    private(set) var isMoving = false
    /// Nil while the projects are indexed, which comes first.
    private(set) var moveStep: DataMove.Step?
    private(set) var moveError: String?
    /// What the move did, until its screen is closed.
    private(set) var moveReport: DataMove.Report?
    /// What in AI tools' settings still leads to the old folder.
    private(set) var toolChanges: [ToolChange] = []
    /// What was changed in the old folder since the move, until the person has been told.
    private(set) var changedInOldFolder: [String] = []

    /// The notes AI tools keep about each project.
    let notes = NotesModel()

    /// The monthly library check, and when it last ran.
    var freshness = FreshnessSettings() {
        didSet { if freshness != oldValue { freshness.save() } }
    }

    // The Playbook's chat lives here, so a reply still arrives after its panel closes.
    private(set) var chatTurns: [ChatTurn] = []
    private(set) var isChatting = false
    private(set) var chatStartedAt: Date?

    @ObservationIgnored private var workspace: Workspace?
    @ObservationIgnored private var chatLoadedFor: URL?
    @ObservationIgnored private var refreshesGuideAfterLoad = false
    @ObservationIgnored private var lastBackupCheck: Date = .distantPast
    @ObservationIgnored private var chatTask: Task<Void, Never>?
    @ObservationIgnored private var chatProcess: ChatProcess?
    @ObservationIgnored private var loadGeneration = 0
    /// `Workspace` isn't thread-safe, so every decision runs here, in order.
    @ObservationIgnored private let workQueue = DispatchQueue(label: "com.marcuslai.Graphitree.workspace")
    /// Refreshing can take minutes the first time, so it has a queue and an index of its own, and
    /// the map stays usable.
    @ObservationIgnored private let refreshQueue = DispatchQueue(label: "com.marcuslai.Graphitree.refresh")
    @ObservationIgnored private var waitingRefreshes: [RefreshJob] = []
    private var refreshStop: RefreshRound.Stop?
    @ObservationIgnored private var lastCatchUp: Date = .distantPast

    init() {
        outDirectory = DataFolder.opened(saved: { UserDefaults.standard.string(forKey: $0) }, home: FileManager.default.homeDirectoryForCurrentUser.path)
        workflowChangesWait = WorkflowDraft.load(from: outDirectory) != nil
        freshness = FreshnessSettings.load()
        if CodegraphSetup.installed() != nil { codegraph = .ready }
        findFolderToMove()
        lookAtOldFolder()
        refreshAIOptions()
        startHalfMinuteLoop()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            await self?.checkConnections()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.syncBackgroundJob()
            self?.repointServedLinks()
        }
        let indexes = Self.indexDirectory
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { GraphIndex.removeOutdated(in: indexes) }
    }

    var snapshot: WorkspaceSnapshot? {
        if case .ready(let snapshot) = state { return snapshot }
        return nil
    }

    var isLoading: Bool {
        if case .loading = state { return true }
        return false
    }

    /// A folder that waits for a yes before it opens, because this Mac has never opened it. It can have
    /// come with someone's repo, and its Playbook and rules would count as the owner's.
    var folderToTrust: URL?

    func choose(_ directory: URL, isTrusted: Bool = false) {
        guard !isMoving else {
            errorMessage = "Wait for the move to finish before opening another map."
            return
        }
        guard isTrusted || !DataFolder.isThere(directory) || GraphLocator.knows(directory) else {
            folderToTrust = directory
            return
        }
        open(directory)
        lookAtOldFolder()
    }

    /// The yes. From then on it's known.
    func trust(_ directory: URL) {
        folderToTrust = nil
        remember(root: GraphLocator.remembered(directory))
        choose(directory, isTrusted: true)
        refreshCatalog()
    }

    private func open(_ directory: URL) {
        stopRefreshing()
        // The command trusts a folder above where it's run only once it has been open here.
        for folder in [outDirectory, directory] where DataFolder.isThere(folder) { remember(root: GraphLocator.remembered(folder)) }
        outDirectory = directory
        workflowChangesWait = WorkflowDraft.load(from: directory) != nil
        UserDefaults.standard.set(directory.path, forKey: DataFolder.settingsKey)
        // These are about the map that was open.
        (moveReport, changedInOldFolder, toolChanges) = (nil, [], [])
        findFolderToMove()
        load()
    }

    /// Where the combined index is. A picture or a check can point it elsewhere with `-indexDirectory`.
    private static var indexDirectory: URL {
        UserDefaults.standard.string(forKey: "indexDirectory").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? AppSupport.indexes
    }

    /// Opens the index as it is, which takes a moment, then refreshes every project.
    func load() {
        loadGeneration += 1
        let generation = loadGeneration
        let source = GraphSource(outDirectory: outDirectory)
        workspace = nil
        guard DataFolder.isThere(outDirectory) else {
            state = .nothingMapped
            return
        }
        state = .loading
        let cache = Self.indexDirectory
        workQueue.async { [weak self] in
            let result = Result { () throws -> (Workspace, WorkspaceSnapshot) in
                let workspace = try Workspace(source: source, cacheDirectory: cache)
                return (workspace, try workspace.snapshot())
            }
            Task { @MainActor in
                guard let self, generation == self.loadGeneration else { return }
                switch result {
                case .success(let (workspace, snapshot)):
                    self.workspace = workspace
                    self.state = .ready(snapshot)
                    self.revision += 1
                    if self.refreshesGuideAfterLoad {
                        self.refreshesGuideAfterLoad = false
                        self.refreshAgentGuideIfPresent()
                    }
                    self.refreshAll()
                case .failure(let error):
                    self.state = .failed(error.localizedDescription)
                }
            }
        }
    }

    private func update(_ work: @escaping @Sendable (Workspace) throws -> WorkspaceSnapshot) {
        guard let workspace else { return }
        let generation = loadGeneration
        workQueue.async { [weak self] in
            let result = Result { try work(workspace) }
            Task { @MainActor in
                guard let self, generation == self.loadGeneration else { return }
                switch result {
                case .success(let snapshot):
                    self.state = .ready(snapshot)
                    self.revision += 1
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Decisions

    func perform(_ actions: [CurationAction]) {
        update { try $0.perform(actions) }
    }

    func remove(_ findings: [Finding]) {
        perform(findings.map(\.removal))
    }

    func keep(_ findings: [Finding]) {
        perform(findings.map { .keep(findingID: $0.id, note: $0.title) })
    }

    func undoLast() {
        update { try $0.undoLastBatch() }
    }

    func undo(ruleIDs: [String]) {
        update { try $0.undo(ruleIDs: ruleIDs) }
    }

    /// Runs a read on the workspace queue. Reads that fail return `fallback`.
    private func ask<T: Sendable>(_ fallback: T, _ work: @escaping @Sendable (Workspace) throws -> T) async -> T {
        guard let workspace else { return fallback }
        return await withCheckedContinuation { continuation in
            workQueue.async {
                continuation.resume(returning: (try? work(workspace)) ?? fallback)
            }
        }
    }

    func details(for finding: Finding) async -> [FindingDetail] {
        await ask([]) { try $0.details(for: finding) }
    }

    func search(_ text: String) async -> [OutlineItem] {
        await ask([]) { try $0.search(text) }
    }

    func outlineChildren(of parent: OutlineItem?) async -> [OutlineItem] {
        await ask([]) { try $0.outlineChildren(of: parent) }
    }

    func nodeDetail(id: String) async -> NodeDetail? {
        await ask(nil) { try $0.nodeDetail(id: id) }
    }

    func rootLevel() async -> SceneLevel? {
        await ask(nil) { try $0.rootLevel() }
    }

    func childLevel(of level: SceneLevel, nodeID: String) async -> SceneLevel? {
        await ask(nil) { $0.childLevel(of: level, nodeID: nodeID) }
    }

    func title(of level: SceneLevel) async -> String {
        await ask("") { try $0.title(of: level) }
    }

    func scene(at level: SceneLevel, showHidden: Bool) async -> GraphScene? {
        await ask(nil) { try $0.scene(at: level, showHidden: showHidden) }
    }

    func ringScene(at level: SceneLevel, showHidden: Bool) async -> GraphScene? {
        await ask(nil) { try $0.ringScene(at: level, showHidden: showHidden) }
    }

    /// What a question's words are found in, across every project or in one, once they're up to
    /// date. `first` hears what the last refresh left, when that has an answer already.
    func askGraph(_ question: String, in project: String?, first: (Answers.Search) -> Void) async -> AskState {
        guard !needsSetup else { return .failed("Nothing can be searched yet. Build says what's left to set up.") }
        let answers = Answers(source: GraphSource(outDirectory: outDirectory), cwd: graphRoot, program: CodegraphSetup.installed(), cacheDirectory: Self.indexDirectory, locks: AppSupport.locks)
        func state(_ search: @escaping @Sendable () throws -> Answers.Search) async -> AskState {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        continuation.resume(returning: .ready(try search()))
                    } catch {
                        continuation.resume(returning: .failed(error.localizedDescription))
                    }
                }
            }
        }
        if case .ready(let found) = await state({ try answers.searchNow(question, in: project) }), !found.items.isEmpty { first(found) }
        let current = await state { try answers.search(question, in: project) }
        catchUp()
        return current
    }

    // MARK: - codegraph

    /// Whether the install or the move screen is up.
    var firstRunOpen: Bool {
        CodegraphSetup.hasWindow(isNeeded: needsSetup, isPutOff: isPutOff, isMoving: isMoving, hasMoved: moveReport != nil)
    }

    /// Whether the map waits for codegraph, or for the move out of the old folder.
    var needsSetup: Bool { codegraph != .ready || folderToMove != nil }

    /// "Not now": the Playbook, Workflow and Usage work, and the map waits until the next launch.
    func notNow() { isPutOff = true }

    /// Back to the install or the move screen, after "Not now".
    func setUp() { isPutOff = false }

    /// Downloads codegraph, checks it, and keeps it in Graphitree's own folder.
    func installCodegraph() {
        if case .installing = codegraph { return }
        codegraph = .installing(.downloading)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = Result {
                try CodegraphSetup.install(CodegraphSetup.thisMac, support: AppSupport.root, download: CodegraphSetup.fetch) { step in
                    Task { @MainActor in
                        guard let self, case .installing = self.codegraph else { return }
                        self.codegraph = .installing(step)
                    }
                }
            }
            Task { @MainActor in
                guard let self else { return }
                switch outcome {
                case .success:
                    self.codegraph = .ready
                    self.refreshAll()
                case .failure(let error):
                    self.codegraph = .failed(error.localizedDescription)
                }
            }
        }
    }

    // MARK: - Refreshing projects

    /// How each project's last refresh went.
    var projects: [ProjectStatus] { snapshot?.projects ?? [] }

    private struct RefreshJob: Equatable {
        /// Nil is every project.
        var project: String?
        var rebuild: Bool
    }

    /// Brings every project up to date, one at a time.
    func refreshAll(rebuild: Bool = false) { refresh(RefreshJob(project: nil, rebuild: rebuild)) }

    func refresh(_ project: String, rebuild: Bool) { refresh(RefreshJob(project: project, rebuild: rebuild)) }

    /// The project it's on is finished, and nothing after it starts.
    func stopRefreshing() {
        waitingRefreshes = []
        refreshStop?.now()
    }

    private func refresh(_ job: RefreshJob) {
        // Only the app itself refreshes: a picture or a check shows what's in the index.
        guard isTheApp, codegraph == .ready, folderToMove == nil, !isMoving, workspace != nil, !waitingRefreshes.contains(job) else { return }
        waitingRefreshes.append(job)
        startNextRefresh()
    }

    private func startNextRefresh() {
        guard refreshStop == nil, !waitingRefreshes.isEmpty else { return }
        guard var round = self.round(for: outDirectory) else {
            // codegraph has gone, and getting it again refreshes everything.
            waitingRefreshes = []
            return
        }
        let job = waitingRefreshes.removeFirst()
        let stop = round.stop
        refreshError = nil
        round.onEach = { [weak self] project, result in
            Task { @MainActor [weak self] in
                guard let self, stop === self.refreshStop else { return }
                if Date.now.timeIntervalSince(self.lastCatchUp) > 3 { self.catchUp() }
                // Something else is on it, such as an AI tool that just asked.
                if result == .stillIndexing { self.refreshLater(project) }
            }
        }
        refreshQueue.async { [weak self] in
            let result = Result { try round.run(job.project, rebuild: job.rebuild) }
            Task { @MainActor in self?.refreshEnded(result) }
        }
    }

    /// A round over the projects around a folder, which says on screen where it is.
    private func round(for folder: URL) -> RefreshRound? {
        guard let program = CodegraphSetup.installed() else {
            codegraph = .missing
            return nil
        }
        var round = RefreshRound(source: GraphSource(outDirectory: folder), program: program, cacheDirectory: Self.indexDirectory, locks: AppSupport.locks)
        let stop = round.stop
        refreshStop = stop
        round.onStart = { [weak self] project, done, of in
            Task { @MainActor [weak self] in
                guard let self, stop === self.refreshStop else { return }
                self.refreshing = project
                self.refreshCount = (done, of)
            }
        }
        return round
    }

    private func refreshEnded(_ result: Result<Void, Error>) {
        refreshing = nil
        refreshStop = nil
        if case .failure(let error) = result { refreshError = error.localizedDescription }
        catchUp(afterRefresh: true)
        startNextRefresh()
    }

    /// Tries a project again in a minute, unless it has gone or been left out by then.
    private func refreshLater(_ project: String) {
        let generation = loadGeneration, source = GraphSource(outDirectory: outDirectory)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            let isThere = await Task.detached { (try? LeftOut.now(for: source)).map { ProjectPlaces(source: source, leftOut: $0).projects().contains(project) } ?? false }.value
            guard let self, isThere, generation == self.loadGeneration else { return }
            self.refresh(project, rebuild: false)
        }
    }

    /// Shows what a refresh, the command or an AI tool wrote to the index since the last look. After
    /// a refresh, decisions that waited for a project can be carried over, and the guide is rewritten.
    private func catchUp(afterRefresh: Bool = false) {
        guard let workspace else { return }
        lastCatchUp = .now
        let generation = loadGeneration
        workQueue.async { [weak self] in
            // Busy for a moment is no news: the next look finds it.
            let news = try? workspace.catchUp()
            let carried = afterRefresh ? try? workspace.carryWaiting() : nil
            Task { @MainActor in
                guard let self, generation == self.loadGeneration else { return }
                if let snapshot = carried ?? news?.snapshot { self.state = .ready(snapshot) }
                if carried != nil || news?.isRedrawn == true { self.revision += 1 }
                if carried != nil, self.moveReport != nil { self.moveReport = DataMove.savedReport(in: self.outDirectory) }
                if afterRefresh { self.refreshAgentGuideIfPresent() }
            }
        }
    }

    // MARK: - Moving out of the old folder

    private func findFolderToMove() {
        folderToMove = outDirectory.lastPathComponent == DataFolder.oldName && DataFolder.isThere(outDirectory) ? outDirectory : nil
        moveError = nil
    }

    /// Indexes every project, then moves Graphitree's files into a folder of their own. Until that's
    /// done the old folder is the one in use, and it's never changed.
    func move() async {
        guard let old = folderToMove, !isMoving else { return }
        guard !isChatting else {
            moveError = "The Playbook chat is still answering. Wait for it, then move."
            return
        }
        guard refreshStop == nil else {
            moveError = "Graphitree is still finishing a refresh. Try again in a moment."
            return
        }
        // Without codegraph, the screen that gets it comes back.
        guard let round = self.round(for: old) else { return }
        isMoving = true
        moveStep = nil
        moveError = nil
        let result: Result<(folder: URL, report: DataMove.Report), Error> = await withCheckedContinuation { continuation in
            refreshQueue.async { [weak self] in
                continuation.resume(returning: Result {
                    try DataMove.runWhole(from: old, round: round, now: .now) { step in
                        Task { @MainActor [weak self] in self?.moveStep = step }
                    }
                })
            }
        }
        isMoving = false
        refreshing = nil
        refreshStop = nil
        switch result {
        case .success(let moved):
            open(moved.folder)
            moveReport = moved.report
            refreshCatalog()
            syncBackgroundJob()
            findToolChanges()
        case .failure(let error):
            moveError = error.localizedDescription
        }
    }

    /// What the move's screen shows.
    var moveStage: MoveFolderView.Stage {
        if let moveReport { return .done(moveReport) }
        if isMoving { return moveStep.map { .moving($0) } ?? .indexing(project: refreshing, done: refreshCount.done, of: refreshCount.of) }
        return moveError.map { .failed($0) } ?? .waiting
    }

    /// The old folder beside this one, whether or not it has moved.
    var oldFolder: URL { outDirectory.deletingLastPathComponent().appendingPathComponent(DataFolder.oldName, isDirectory: true) }

    /// Closes the move's last screen, for good.
    func finishMove() {
        moveReport = nil
        DataMove.close(in: outDirectory)
    }

    /// Goes on with a move that was cut off after the files had moved, or whose last screen was
    /// never closed. Otherwise, sees whether anything was changed in the old folder since.
    private func lookAtOldFolder() {
        guard isTheApp, DataFolder.isOne(outDirectory) else { return }
        let folder = outDirectory
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report = DataMove.resume(in: folder)
            let changed = DataMove.changedSince(in: folder)
            Task { @MainActor in
                guard let self, folder == self.outDirectory else { return }
                self.changedInOldFolder = changed
                guard let report else { return }
                self.moveReport = report
                self.findToolChanges()
            }
        }
    }

    /// The person has read what was changed in the old folder, so they aren't told again.
    func closeOldFolderNotice() {
        changedInOldFolder = []
        DataMove.rememberOld(in: outDirectory)
    }

    /// Looks for what in AI tools' settings still leads to the old folder. Until the files have moved,
    /// that's where it should lead.
    func findToolChanges() {
        guard DataFolder.isOne(outDirectory) else {
            toolChanges = []
            return
        }
        let custom = (UserDefaults.standard.string(forKey: "customAgentFiles") ?? "").split(separator: "\n").map(String.init)
        toolChanges = ToolChange.pending(home: agentHome, folder: outDirectory, root: graphRoot, customFiles: custom)
    }

    /// Makes the changes the person ticked. Returns what went wrong.
    func apply(_ changes: [ToolChange]) async -> [String] {
        let problems: [String] = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: changes.compactMap { change in
                    do { try change.apply(now: .now) } catch { return error.localizedDescription }
                    return nil
                })
            }
        }
        findToolChanges()
        refreshAgentGuideIfPresent()
        return problems
    }

    /// Links in served repos can still point at the old folder, such as in a repo that was on
    /// another disk during the move. There's nothing to do most times.
    private func repointServedLinks() {
        guard isTheApp, DataFolder.isOne(outDirectory) else { return }
        let new = outDirectory, old = oldFolder
        DispatchQueue.global(qos: .utility).async { _ = WorkflowServing.repoint(from: old, to: new) }
    }

    // MARK: - What's left out

    /// What's never indexed. The old list counts until the first change.
    func leftOut() -> [LeftOut.Line] {
        _ = settingsRevision
        return (try? LeftOut.now(for: GraphSource(outDirectory: outDirectory)).lines) ?? []
    }

    /// Leaves something out of the index, so no answer has it. Returns what went wrong, or nil.
    func leaveOut(_ lines: [LeftOut.Line]) async -> String? { await changeLeftOut(adding: lines) }

    func putBack(_ lines: [LeftOut.Line]) async -> String? { await changeLeftOut(removing: lines) }

    private func changeLeftOut(adding: [LeftOut.Line] = [], removing: [LeftOut.Line] = []) async -> String? {
        let source = GraphSource(outDirectory: outDirectory)
        let result: Result<[String], Error> = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Result { try LeftOut.change(in: source, adding: adding, removing: removing) })
            }
        }
        settingsRevision += 1
        switch result {
        case .failure(let error):
            return error.localizedDescription
        case .success(let projects):
            // A whole project that comes or goes changes the list of them. One that comes back can
            // change its folder's label too.
            if removing.contains(where: \.pattern.isEmpty) {
                reopenForFolders()
            } else if adding.contains(where: \.pattern.isEmpty) || projects.count > 5 {
                refreshAll()
            } else {
                for project in projects { refresh(project, rebuild: false) }
            }
            return nil
        }
    }

    /// The findings that can only be hidden, because their repo has codegraph settings of its own.
    func hiddenOnly(_ findings: [Finding]) -> [String] {
        LeftOut.hiddenOnly(Array(Set(findings.map(\.project))).sorted(), in: GraphSource(outDirectory: outDirectory))
    }

    // MARK: - Agents

    /// Where AI tools keep their settings. A test can point this elsewhere with the `agentHomeOverride` default.
    var agentHome: String {
        UserDefaults.standard.string(forKey: "agentHomeOverride") ?? FileManager.default.homeDirectoryForCurrentUser.path
    }

    var graphRoot: String { GraphSource(outDirectory: outDirectory).rootPath }
    var guidePath: String { outDirectory.appendingPathComponent(AgentGuide.fileName).path }

    func agentGuideText() async -> String? {
        guard let snapshot else { return nil }
        return await ask(nil) { try $0.agentGuideText(findings: snapshot.findings, overview: snapshot.overview) }
    }

    /// Writes the guide. Returns an error message, or nil when it worked.
    func writeAgentGuide() async -> String? {
        guard let snapshot else { return "No graph is open." }
        return await ask("The guide couldn't be written.") { workspace -> String? in
            let text = try workspace.agentGuideText(findings: snapshot.findings, overview: snapshot.overview)
            try workspace.writeAgentGuide(text)
            return nil
        }
    }

    /// Every file an AI tool reads its instructions from, the ones added by hand included.
    var instructionFiles: [String] {
        let custom = (UserDefaults.standard.string(forKey: "customAgentFiles") ?? "").split(separator: "\n").map(String.init)
        return AICatalog.codingTools.map { $0.instructionsFile(home: agentHome) } + custom
    }
    /// What went wrong the last time the tools' copies of your rules were brought up to date.
    private(set) var rulesProblems: [String] = []

    /// Your rules as each tool's file should have them.
    func rulesTexts(_ playbook: Playbook) -> [String: String] {
        RulesBlock.texts(for: instructionFiles, playbook, command: CommandLineTool.shellCommand(home: agentHome), hasNotes: NotesPlaces.hasSome(in: outDirectory), home: agentHome)
    }

    /// Brings the tools' copies of your rules up to date, in the files that have them.
    func refreshRules(_ playbook: Playbook) {
        let texts = rulesTexts(playbook)
        rulesProblems = RulesBlock.refresh(files: instructionFiles) { texts[$0] }.problems
    }

    /// The first notes were moved here, or the last ones went back to Claude.
    func notesCameOrWent() {
        refreshAgentGuideIfPresent()
        refreshRules(loadPlaybook())
    }

    /// Keeps an existing guide in step with the graph. A guide nobody asked for is never created.
    func refreshAgentGuideIfPresent() {
        guard FileManager.default.fileExists(atPath: guidePath) else { return }
        Task { _ = await writeAgentGuide() }
    }

    // MARK: - AI connections

    /// Every model that can build right now. Read again whenever a connection changes.
    private(set) var aiOptions: [ModelOption] = []
    /// What each connection's last check found, by coding tool or provider id.
    private(set) var connectionHealth: [String: ConnectionHealth] = [:]
    private(set) var checkingConnections: Set<String> = []
    private(set) var connectionsCheckedAt: Date?
    /// A connection AI Models should open at, set by a banner's Fix button.
    var modelsFocus: String?
    /// Problems the person closed, by id, so the same one isn't raised again.
    private var dismissedProblems: [String: String] = UserDefaults.standard.dictionary(forKey: "dismissedConnectionProblems") as? [String: String] ?? [:]
    @ObservationIgnored private var lastActiveCheck: Date = .distantPast

    private var storedChatChoice: String {
        UserDefaults.standard.string(forKey: ChatChoice.defaultsKey) ?? ChatChoice.automatic
    }

    /// The model the Playbook and Workflow chats talk to, or nil when there's none.
    var chatModelID: String? {
        _ = settingsRevision
        return ChatChoice.chatModel(storedChatChoice, options: aiOptions.map(\.id))
    }

    /// The problem the main window raises, if any.
    var raisedProblem: String? {
        ConnectionProblems.next(chat: chatModelID, health: connectionHealth, dismissed: dismissedProblems)
    }

    func refreshAIOptions() {
        let options = ChatChoice.options(home: agentHome, store: .standard).map { ModelOption(id: $0.id, name: $0.name) }
        if options != aiOptions { aiOptions = options }
        // A connection that's gone has nothing to report.
        for id in connectionHealth.keys where !options.contains(where: { $0.id == id }) { connectionHealth[id] = nil }
    }

    /// Checks every connection, or only the ones given. Problems that cleared can be raised again.
    func checkConnections(_ ids: [String]? = nil) async {
        refreshAIOptions()
        let targets = (ids ?? aiOptions.map(\.id)).filter { !checkingConnections.contains($0) }
        guard !targets.isEmpty else { return }
        checkingConnections.formUnion(targets)
        let home = agentHome
        await withTaskGroup(of: (String, ConnectionHealth?).self) { group in
            for id in targets {
                group.addTask { (id, await ConnectionChecker.check(id, home: home, store: .standard)) }
            }
            for await (id, found) in group {
                connectionHealth[id] = previewHealth(id) ?? found
                if connectionHealth[id]?.isProblem != true, dismissedProblems[id] != nil {
                    dismissedProblems[id] = nil
                    UserDefaults.standard.set(dismissedProblems, forKey: "dismissedConnectionProblems")
                }
            }
        }
        checkingConnections.subtract(targets)
        if ids == nil { connectionsCheckedAt = .now }
    }

    /// `-claudeSignInPreview signedOut` or `endsSoon` shows a sign-in problem, for screenshots and checks.
    private func previewHealth(_ id: String) -> ConnectionHealth? {
        guard id == "claude-code", let preview = UserDefaults.standard.string(forKey: "claudeSignInPreview") else { return nil }
        let signIn: ClaudeSignIn
        switch preview {
        case "signedOut": signIn = ClaudeSignIn(loggedIn: false)
        case "endsSoon": signIn = ClaudeSignIn(loggedIn: true, method: "claude.ai", plan: "max", expiresAt: .now.addingTimeInterval(2 * 86400 - 600))
        default: return nil
        }
        return ConnectionCheck.claudeCode(signIn, now: .now)
    }

    func useForChat(_ id: String) {
        UserDefaults.standard.set(id, forKey: ChatChoice.defaultsKey)
        settingsRevision += 1
    }

    /// After a model is connected: the chats use it, unless you've picked one.
    func connected(_ id: String) {
        refreshAIOptions()
        if !ChatChoice.isChosen(storedChatChoice) { useForChat(id) }
        Task { await checkConnections([id]) }
    }

    /// After a model is removed.
    func disconnected(_ id: String) {
        if storedChatChoice == id { UserDefaults.standard.set(ChatChoice.automatic, forKey: ChatChoice.defaultsKey) }
        connectionHealth[id] = nil
        refreshAIOptions()
        settingsRevision += 1
    }

    func dismissProblem(_ id: String) {
        guard let found = connectionHealth[id] else { return }
        dismissedProblems[id] = found.problemKey
        UserDefaults.standard.set(dismissedProblems, forKey: "dismissedConnectionProblems")
    }

    /// Coming back to the app, such as after signing in in Terminal, checks what was wrong again.
    func appBecameActive() {
        notes.appBecameActive(model: self)
        let problems = connectionHealth.filter { $0.value.isProblem }.map(\.key)
        guard !problems.isEmpty, Date.now.timeIntervalSince(lastActiveCheck) > 15 else { return }
        lastActiveCheck = .now
        Task { await checkConnections(problems) }
    }

    /// Checks again every six hours while the app is open.
    private func connectionTick() async {
        guard Date.now.timeIntervalSince(connectionsCheckedAt ?? .distantPast) > ConnectionCheck.interval else { return }
        await checkConnections()
    }

    /// Opens Terminal on a command that needs the person, such as signing in through the browser.
    /// A small script file is opened rather than Terminal scripted, so no permission is asked.
    /// `closing` is shown once the command ends; nil shows nothing.
    func runInTerminal(_ command: String, name: String = "graphitree-sign-in", closing: String? = "Done. Go back to Graphitree, which checks again.") {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).command")
        var text = "#!/bin/zsh -l\nclear\n\(command)\n"
        if let closing { text += "echo\necho \(UpdateAgent.shellQuoted(closing))\n" }
        do {
            try text.write(to: script, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            NSWorkspace.shared.open(script)
        } catch {
            errorMessage = "Couldn't open Terminal: \(error.localizedDescription)"
        }
    }

    /// `claude auth login`, run with the copy of Claude Code the chats use.
    func signInToClaudeCode() {
        guard let command = ToolLocator.command(["claude"], home: agentHome) else { return }
        runInTerminal("'\(command)' auth login")
    }

    // MARK: - Playbook

    /// The playbook lives next to the guide.
    var playbookDirectory: URL { outDirectory }

    func loadPlaybook() -> Playbook { PlaybookFile.load(from: playbookDirectory) }

    /// Writes the playbook and the guide, which carries its picks.
    /// `directory` is the graph the playbook was loaded from: after a switch to another graph, an
    /// edit still lands in its own. Returns an error message or nil.
    func savePlaybook(_ playbook: Playbook, in directory: URL? = nil) -> String? {
        let directory = directory ?? playbookDirectory
        do {
            try PlaybookFile.save(playbook, to: directory)
        } catch {
            return error.localizedDescription
        }
        workflowWrites += 1
        // Repos the workflow is served to link to these skills, so they change with the playbook.
        WorkflowServing.refreshStore(outDirectory: directory)
        if directory.standardizedFileURL == playbookDirectory.standardizedFileURL {
            refreshAgentGuideIfPresent()
            refreshRules(playbook)
        }
        return nil
    }

    // MARK: - Starters

    /// The coding tools a starter writes files for: Claude Code when it's on this Mac, and Gemini
    /// CLI when it's connected. Every other tool reads AGENTS.md, which every starter has.
    func starterTools() -> [String] {
        let home = agentHome
        var tools: [String] = []
        if let claude = AICatalog.codingTools.first(where: { $0.id == Seeds.claudeCode }), ToolLocator.isInstalled(claude, home: home) {
            tools.append(claude.id)
        }
        if let gemini = AICatalog.codingTools.first(where: { $0.id == Seeds.geminiCLI }), CodingToolState.read(gemini, home: home).isConnected {
            tools.append(gemini.id)
        }
        return tools
    }

    /// The person's GitHub logins and SSH aliases, to tell from each repo's remote whose it is.
    /// Read once per launch, off the main thread, since it asks gh.
    @ObservationIgnored private var starterOwnersRead: Seeds.Owners?

    func starterOwners() async -> Seeds.Owners {
        if let starterOwnersRead { return starterOwnersRead }
        let home = agentHome
        let owners = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: Seeds.Owners.read(home: home)) }
        }
        starterOwnersRead = owners
        return owners
    }

    /// Which repos can get a starter, each on its side by its purpose and its remote.
    func starterSurvey() async -> Seeds.Survey {
        let owners = await starterOwners()
        _ = settingsRevision
        return Seeds.survey(root: graphRoot, map: folderMap(), leftOut: LeftOut(lines: leftOut()), book: Seeds.load(from: outDirectory), moves: FolderMoves.load(from: outDirectory), owners: owners)
    }

    /// What a repo's starter would hold, from the playbook as it is now.
    /// A repo that's only the person's follows the workflow from the start: the skills its
    /// stations name are linked, not copied. A shared one gets copies, and can be served by hand.
    func starter(for repo: Seeds.Repo) -> [Seeds.Item] {
        Seeds.starter(for: repo.path, root: graphRoot, purpose: repo.skillPurpose, playbook: loadPlaybook(), tools: starterTools(),
                      served: repo.isShared ? nil : WorkflowServing.storeURL(outDirectory))
    }

    /// Writes a starter. Nothing that's there is overwritten, and nothing is committed.
    /// Written away from the screen, because another move of notes can keep the repo's waiting for seconds.
    func seed(_ repo: Seeds.Repo, items: [Seeds.Item]) async -> Result<Seeds.WriteResult, Error> {
        let out = outDirectory, playbook = loadPlaybook(), tools = starterTools(), root = graphRoot, home = agentHome
        let outcome: Result<Seeds.WriteResult, Error> = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Result {
                    if items.contains(where: \.isServed) {
                        // The links need the skills there to point at.
                        try WorkflowServing.writeStore(workflow: playbook.workflow ?? .standard, playbook: playbook, outDirectory: out)
                    }
                    var result = try Seeds.write(items, project: repo.path, folder: repo.folder, tools: tools, root: root, outDirectory: out)
                    result.problems = WorkflowServing.recordStarter(items, written: result, repo: (root as NSString).appendingPathComponent(repo.path), project: repo.path, purpose: repo.skillPurpose,
                                                                    outDirectory: out, notes: NotesMover.unavailable(out) == nil ? .live(out, home: home) : nil)
                    return result
                })
            }
        }
        settingsRevision += 1
        // Its notes can be the first ones here.
        if case .success = outcome, WorkflowServing.servesStarter(items), out == outDirectory { notesCameOrWent() }
        return outcome
    }

    @discardableResult
    func setStarterSkipped(_ project: String, _ skipped: Bool) -> String? {
        do { try Seeds.setSkipped(project, skipped, in: outDirectory) } catch { return error.localizedDescription }
        settingsRevision += 1
        return nil
    }

    /// How a seeded repo's files compare with what Graphitree wrote.
    func starterStatus(of project: String) -> [Seeds.FileStatus] {
        let book = Seeds.load(from: outDirectory)
        guard let found = Seeds.record(for: project, in: book, moves: FolderMoves.load(from: outDirectory)) else { return [] }
        return Seeds.status(of: project, key: found.key, record: found.record, root: graphRoot, outDirectory: outDirectory)
    }

    /// Skills the graph's repos wrote for themselves.
    func foundSkills() async -> [Seeds.FoundSkill] {
        let owners = await starterOwners()
        return Seeds.foundSkills(root: graphRoot, map: folderMap(), leftOut: LeftOut(lines: leftOut()), book: Seeds.load(from: outDirectory), moves: FolderMoves.load(from: outDirectory), owners: owners)
    }

    func nodeCount(inProject project: String) async -> Int {
        await ask(0) { try $0.nodeCount(inProject: project) }
    }

    func scanStack() async -> StackScanResult {
        let projects = await projectSizes().map(\.project)
        let root = graphRoot
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: StackScan.scan(root: root, projects: projects))
            }
        }
    }

    /// Asks Claude Code to describe libraries, a few per call. Returns drafts by library id.
    func draftLibraries(_ libraries: [PlaybookLibrary]) async -> Result<[UUID: LibraryDraft], PlaybookError> {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let claude = ToolLocator.command(["claude"], home: home) else {
            return .failure(PlaybookError(message: "Claude Code's claude command isn't installed where Graphitree looks for it."))
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                // Batches run side by side, so a long list takes about as long as one batch.
                let batches = stride(from: 0, to: libraries.count, by: PlaybookResearch.batchSize).map {
                    Array(libraries[$0..<min($0 + PlaybookResearch.batchSize, libraries.count)])
                }
                let lock = NSLock()
                var found: [UUID: LibraryDraft] = [:]
                var lastError: String?
                DispatchQueue.concurrentPerform(iterations: batches.count) { index in
                    do {
                        let matched = PlaybookResearch.match(try PlaybookResearch.run(batches[index], claude: claude), to: batches[index])
                        lock.lock()
                        found.merge(matched) { _, new in new }
                        lock.unlock()
                    } catch {
                        lock.lock()
                        lastError = error.localizedDescription
                        lock.unlock()
                    }
                }
                if found.isEmpty, let lastError {
                    continuation.resume(returning: .failure(PlaybookError(message: lastError)))
                } else {
                    continuation.resume(returning: .success(found))
                }
            }
        }
    }

    // MARK: - Playbook chat

    /// The model the chat talks to: the one picked in AI Models, or the first one set up.
    func chatEngine() -> Result<ChatEngine, PlaybookError> {
        _ = settingsRevision
        let stored = UserDefaults.standard.string(forKey: ChatChoice.defaultsKey) ?? ChatChoice.automatic
        return ChatEngine.resolve(stored: stored, home: agentHome, store: .standard)
    }

    func loadChatIfNeeded() {
        guard chatLoadedFor != outDirectory else { return }
        chatTurns = ChatStore.load(for: outDirectory)
        chatLoadedFor = outDirectory
    }

    func sendChat(_ text: String, playbook: Playbook, scan: StackScanResult?, extraContext: String? = nil) {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !isChatting else { return }
        loadChatIfNeeded()
        chatTurns.append(ChatTurn(role: .user, text: message))
        ChatStore.save(chatTurns, for: outDirectory)
        let engine: ChatEngine
        switch chatEngine() {
        case .success(let found): engine = found
        case .failure(let error):
            chatTurns.append(ChatTurn(role: .assistant, text: error.message, isError: true))
            ChatStore.save(chatTurns, for: outDirectory)
            return
        }
        let process = ChatProcess()
        chatProcess = process
        isChatting = true
        chatStartedAt = .now
        let turns = chatTurns
        let directory = outDirectory
        chatTask = Task { [weak self] in
            let reply: ChatTurn
            do {
                let answer = try await PlaybookChat.send(turns, playbook: playbook, scan: scan, engine: engine, extraContext: extraContext) { process.started($0) }
                reply = ChatTurn(role: .assistant, text: answer.text.isEmpty ? "No answer came back." : answer.text, changes: answer.changes, isError: answer.text.isEmpty && answer.changes.isEmpty)
            } catch {
                reply = ChatTurn(role: .assistant, text: process.wasStopped || Task.isCancelled ? "Stopped." : error.localizedDescription, isError: true)
            }
            guard let self else { return }
            self.isChatting = false
            self.chatStartedAt = nil
            self.chatProcess = nil
            self.addTurn(reply, toChatOf: directory)
        }
    }

    /// Adds a turn to a graph's chat. When the person switched graphs while it was coming, it
    /// goes into that graph's saved chat, not the one on screen.
    private func addTurn(_ turn: ChatTurn, toChatOf directory: URL) {
        if outDirectory == directory {
            loadChatIfNeeded()
            chatTurns.append(turn)
            ChatStore.save(chatTurns, for: directory)
        } else {
            ChatStore.save(ChatStore.load(for: directory) + [turn], for: directory)
        }
    }

    func stopChat() {
        chatProcess?.stop()
        chatTask?.cancel()
    }

    func setChange(_ changeID: UUID, in turnID: UUID, to state: PlaybookChange.State) {
        guard let turn = chatTurns.firstIndex(where: { $0.id == turnID }),
              let change = chatTurns[turn].changes.firstIndex(where: { $0.id == changeID }) else { return }
        chatTurns[turn].changes[change].state = state
        ChatStore.save(chatTurns, for: outDirectory)
    }

    func clearChat() {
        guard !isChatting else { return }
        chatTurns = []
        ChatStore.save([], for: outDirectory)
    }

    func githubAccounts() async -> [String] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async { continuation.resume(returning: PlaybookBackup.accounts()) }
        }
    }

    /// Creates the private repo when `create` is set, then backs up the playbook in `directory`
    /// (the current graph's when nil). Returns the remote URL. When the repo has a playbook this
    /// Mac hasn't seen, the error carries it, unless `replacing` says to back up over it. The
    /// graph's backup settings record the outcome either way.
    func backUpPlaybook(remote: String?, createNamed name: String?, account: String, from directory: URL? = nil, replacing: Bool = false) async -> Result<String, PlaybookError> {
        let directory = directory ?? playbookDirectory
        let result: Result<String, PlaybookError> = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var url = remote ?? ""
                // An empty playbook has nothing to push, so a repo is only any use when it
                // already holds one to bring here: it's never created empty.
                let isEmpty = PlaybookFile.load(from: directory).isEmpty && !PlaybookFile.isUnreadable(in: directory)
                do {
                    if let name {
                        url = "https://github.com/\(account)/\(name).git"
                        if !isEmpty {
                            do {
                                url = try PlaybookBackup.createRepo(named: name, account: account)
                            } catch let error as PlaybookError where error.message.contains("already exists") {}
                        }
                    }
                    try PlaybookBackup.backUp(from: directory, remote: url, account: account, replacing: replacing)
                    continuation.resume(returning: .success(url))
                } catch let error as PlaybookError {
                    if name != nil, isEmpty, error.remoteCopy == nil {
                        let place = url.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: ".git", with: "")
                        continuation.resume(returning: .failure(PlaybookError(message: "\(place) has no playbook to bring here. Add something to the playbook first, then set up the repo.")))
                    } else {
                        continuation.resume(returning: .failure(error))
                    }
                } catch {
                    continuation.resume(returning: .failure(PlaybookError(message: error.localizedDescription)))
                }
            }
        }
        PlaybookBackupStore.update(for: directory) { settings in
            switch result {
            case .success(let url):
                settings.remote = url
                settings.account = account
                settings.lastBackup = .now
                settings.problem = nil
            case .failure(let error):
                settings.problem = error.message
            }
        }
        return result
    }

    /// Replaces the playbook in `directory` with the repo's latest, keeping this Mac's beside it
    /// as playbook.replaced-<time>.json. Returns the playbook now in place.
    func restorePlaybook(remote: String, account: String, into directory: URL? = nil) async -> Result<Playbook, PlaybookError> {
        let directory = directory ?? playbookDirectory
        let fetched: Result<(playbook: Playbook, commit: String), PlaybookError> = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: .success(try PlaybookBackup.takeRemoteCopy(remote: remote, account: account)))
                } catch let error as PlaybookError {
                    continuation.resume(returning: .failure(error))
                } catch {
                    continuation.resume(returning: .failure(PlaybookError(message: error.localizedDescription)))
                }
            }
        }
        let copy: (playbook: Playbook, commit: String)
        switch fetched {
        case .success(let found): copy = found
        case .failure(let error): return .failure(error)
        }
        if !PlaybookFile.load(from: directory).isEmpty {
            do {
                try PlaybookFile.keepAside(in: directory, as: "replaced")
            } catch {
                return .failure(PlaybookError(message: "Couldn't keep this Mac's playbook aside, so nothing was replaced: \(error.localizedDescription)"))
            }
        }
        if let error = savePlaybook(copy.playbook, in: directory) { return .failure(PlaybookError(message: error)) }
        PlaybookBackup.markSynced(copy.commit, in: PlaybookBackup.mirror(for: remote))
        PlaybookBackupStore.update(for: directory) { settings in
            settings.github = true
            settings.remote = remote
            settings.account = account
            settings.lastBackup = .now
            settings.problem = nil
        }
        return .success(PlaybookFile.load(from: directory))
    }

    func projectSizes() async -> [ProjectSize] {
        await ask([ProjectSize]()) { try $0.projectSizes().map { ProjectSize(project: $0.project, nodes: $0.nodes) } }
    }

    func reviewScene(for finding: Finding) async -> GraphScene? {
        await ask(nil) { try $0.reviewScene(for: finding) }
    }

    func location(ofNode id: String) async -> NodeLocation? {
        await ask(nil) { try $0.location(ofNode: id) }
    }

    // MARK: - Folders

    /// Folders whose map has been opened here, newest first.
    var mappedRoots: [String] { UserDefaults.standard.stringArray(forKey: UninstallPlan.mappedRootsKey) ?? [] }

    private func remember(root: String) {
        let path = URL(fileURLWithPath: root).standardizedFileURL.path
        let roots = [path] + mappedRoots.filter { $0 != path }
        UserDefaults.standard.set(Array(roots.prefix(200)), forKey: UninstallPlan.mappedRootsKey)
    }

    /// Maps the projects in a folder. Graphitree makes a folder of its own there, for what you
    /// decide. One that has it already, or the old one, opens as it is.
    func mapFolder(_ url: URL) {
        let folder = url.standardizedFileURL
        do {
            if let found = DataFolder.named(folder.path) {
                choose(found)
            } else {
                let made = try DataFolder.create(in: folder)
                remember(root: folder.path)
                choose(made)
            }
            refreshCatalog()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func folderMap() -> FolderMap? {
        _ = settingsRevision
        return FolderFile.load(from: outDirectory)
    }

    /// Every repo that can hold a pointer for cloud agents, with the block it would get now.
    func pointerRepos() async -> [PointerRepo] {
        let scan = await scanFolders()
        let labels = FolderScan.labels(saved: folderMap(), scan: scan)
        let places = ProjectPlaces(source: GraphSource(outDirectory: outDirectory), leftOut: LeftOut(lines: []))
        return PointerRepo.list(scan: scan, labels: labels, root: graphRoot) { repoPointerBlock(for: $0, labels: labels, places: places) }
    }

    func scanFolders() async -> FolderScanResult {
        let root = graphRoot
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: FolderScan.scan(root: root))
            }
        }
    }

    /// Moves top-level items into a folder, one at a time, stopping at the first problem. The
    /// arrangement follows a project that moves.
    func move(_ paths: [String], into folder: String) async -> String? {
        if let busy = moveBusyReason { return busy }
        let root = graphRoot
        let out = outDirectory
        let arrangement = await loadArrangement()
        let failure: String? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try FolderMoves.move(paths, into: folder, root: root, log: out, arrangement: arrangement)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error.localizedDescription)
                }
            }
        }
        reopenForFolders()
        return failure
    }

    var lastFolderMove: FolderMove? {
        _ = settingsRevision
        return FolderMoves.load(from: outDirectory).last
    }

    /// Puts the last move back, with its fix-ups.
    func undoLastMove() async -> String? {
        if let busy = moveBusyReason { return busy }
        let root = graphRoot
        let out = outDirectory
        let arrangement = await loadArrangement(), notes = NotesMover.live(out, home: agentHome)
        let failure: String? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try FolderMoves.undoLast(root: root, log: out, arrangement: arrangement, notes: notes)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: error.localizedDescription)
                }
            }
        }
        reopenForFolders()
        return failure
    }

    /// Why a project's folder can't move right now.
    var moveBusyReason: String? {
        refreshStop == nil ? nil : "Graphitree is refreshing your projects. Move it once that's done."
    }

    /// Everything the move sheet shows: what stops it, what it updates, git, and what's up to you.
    func checkMove(_ request: MoveRequest, arrangement: Arrangement) async -> MoveCheck {
        let root = graphRoot
        let out = outDirectory
        let busy = moveBusyReason
        let confirmed = BackupJob.confirmedLogins(.standard)
        let playbook = loadPlaybook()
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let accounts = BackupJob.accounts(for: arrangement, root: root, confirmed: confirmed)
                continuation.resume(returning: FolderMoves.check(request, root: root, outDirectory: out, arrangement: arrangement, rules: accounts.rules, accounts: accounts, busy: busy, playbook: playbook))
            }
        }
    }

    /// Moves or renames a project's folder, then reopens the map so it follows. `remote` points its remote somewhere new.
    func performMove(_ request: MoveRequest, remote: String?) async -> Result<FolderMove, PlaybookError> {
        // As it's saved now: the sheet can have been opened before the last move was read.
        let arrangement = await loadArrangement()
        if let busy = moveBusyReason { return .failure(PlaybookError(message: busy)) }
        let root = graphRoot
        let out = outDirectory, notes = NotesMover.live(out, home: agentHome)
        let result: Result<FolderMove, PlaybookError> = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: .success(try FolderMoves.perform(request, root: root, outDirectory: out, arrangement: arrangement, remote: remote, notes: notes)))
                } catch let error as PlaybookError {
                    continuation.resume(returning: .failure(error))
                } catch {
                    continuation.resume(returning: .failure(PlaybookError(message: error.localizedDescription)))
                }
            }
        }
        reopenForFolders()
        return result
    }

    /// Makes a folder at the top of the root, labelled to hold projects, for moving repos into.
    func newFolder(_ name: String, purpose: FolderPurpose) -> String? {
        do {
            try FolderMoves.newFolder(name, purpose: purpose, root: graphRoot, outDirectory: outDirectory)
            settingsRevision += 1
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// After a project moved, or labels or areas changed: forgets the folder lists kept from before,
    /// and reopens the map so it follows. That refreshes every project too, which takes the ones
    /// that left out of the index.
    private func reopenForFolders() {
        FolderScan.forgetDetectedGroups(root: graphRoot)
        settingsRevision += 1
        refreshesGuideAfterLoad = true
        load()
    }

    // MARK: - Arrange

    /// Undo for the open panel's own draft, which ⌘Z runs instead of undoing a cleanup decision.
    struct PanelUndo {
        let title: String
        let run: @MainActor () -> Void
    }

    var panelUndo: PanelUndo?

    /// Node counts by project in the open graph.
    func nodesByProject() async -> [String: Int] {
        await ask([:]) { workspace in
            Dictionary(try workspace.projectSizes().map { ($0.project, $0.nodes) }, uniquingKeysWith: +)
        }
    }

    /// The arrangement as saved, with the projects on disk now and their sizes in the graph.
    func loadArrangement(scan given: FolderScanResult? = nil) async -> Arrangement {
        let scan: FolderScanResult
        if let given { scan = given } else { scan = await scanFolders() }
        _ = settingsRevision
        let sizes = await nodesByProject()
        let out = outDirectory
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: BackupJob.arrangement(outDirectory: out, scan: scan, nodes: sizes))
            }
        }
    }

    /// Saves the arrangement, what it leaves out and its graphs, then reopens the map so it follows.
    /// `before` is the one it was changed from: what's the same in both isn't a decision.
    func saveArrangement(_ arrangement: Arrangement, from before: Arrangement) async -> String? {
        let source = GraphSource(outDirectory: outDirectory)
        let failure: String? = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try arrangement.save(from: before, in: source)
                    continuation.resume(returning: nil)
                } catch {
                    continuation.resume(returning: "Couldn't save the arrangement: \(error.localizedDescription)")
                }
            }
        }
        syncBackgroundJob()
        reopenForFolders()
        return failure
    }

    // MARK: - Back up

    /// Saves the backups set in Back Up. What's in each graph stays as it was saved.
    func saveGraphPlans(_ graphs: [GraphPlan]) -> String? { changeGraphPlans { GraphPlans.updating($0, with: graphs) } }

    /// Puts new main folders in a graph, so that what's decided about them goes in its backup.
    func place(_ folders: [String], inGraph id: String) -> String? { changeGraphPlans { GraphPlans.placing(folders, in: id, $0 ?? []) } }

    private func changeGraphPlans(_ edit: ([GraphPlan]?) -> [GraphPlan]) -> String? {
        do {
            try GraphPlans.change(in: outDirectory, edit)
            settingsRevision += 1
            return syncBackgroundJob()
        } catch {
            return "Couldn't save the backup settings: \(error.localizedDescription)"
        }
    }

    /// The owner's git rules and gh logins, with the login for each rule: confirmed ones, else a
    /// guess from the remotes of repos under it.
    func gitAccounts(for arrangement: Arrangement) async -> GitAccounts {
        let root = graphRoot
        let confirmed = BackupJob.confirmedLogins(.standard)
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: BackupJob.accounts(for: arrangement, root: root, confirmed: confirmed))
            }
        }
    }

    /// Remembers which login goes with a git rule (`""` for everything no rule covers).
    func confirmLogin(_ login: String, forRuleFolder folder: String) {
        var confirmed = BackupJob.confirmedLogins(.standard)
        confirmed[folder] = login
        UserDefaults.standard.set(confirmed, forKey: BackupJob.confirmedLoginsKey)
        settingsRevision += 1
    }

    /// Builds what a graph's backup would hold, without writing anything.
    func backupBundle(for graphID: String, arrangement: Arrangement) async -> Result<BackupBundle, PlaybookError> {
        let out = outDirectory
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: .success(try BackupContents.build(graphID: graphID, arrangement: arrangement, outDirectory: out, isPlaybookBackedUp: !PlaybookBackupStore.load(for: out).remote.isEmpty)))
                } catch {
                    continuation.resume(returning: .failure(PlaybookError(message: error.localizedDescription)))
                }
            }
        }
    }

    /// Graphs backing up now, and each one's log.
    private(set) var backingUp: Set<String> = []
    private(set) var backupLogs: [String: String] = [:]

    func backupRecords() -> [String: BackupStore.Record] {
        _ = settingsRevision
        return BackupStore.records()
    }

    /// Backs one graph up: builds its files, commits them as `identity` and pushes. Returns the
    /// outcome's message, or the error.
    func backUp(graphID: String, arrangement: Arrangement, identity: GitIdentity?, message: String) async -> Result<String, PlaybookError> {
        guard !backingUp.contains(graphID), let graph = arrangement.graphs.first(where: { $0.id == graphID }) else {
            return .failure(PlaybookError(message: "That backup is already running."))
        }
        backingUp.insert(graphID)
        backupLogs[graphID] = ""
        defer {
            backingUp.remove(graphID)
            settingsRevision += 1
        }
        let out = outDirectory
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let log: (String) -> Void = { line in
                    Task { @MainActor [weak self] in self?.backupLogs[graphID, default: ""] += line + "\n" }
                }
                do {
                    log("Gathering \(graph.name)'s files")
                    let bundle = try BackupContents.build(graphID: graphID, arrangement: arrangement, outDirectory: out)
                    let outcome = try BackupRunner.run(bundle: bundle, graph: graph, identity: identity, message: message, log: log)
                    log(outcome.message)
                    continuation.resume(returning: .success(outcome.message))
                } catch {
                    log("Stopped: \(error.localizedDescription)")
                    continuation.resume(returning: .failure(PlaybookError(message: error.localizedDescription)))
                }
            }
        }
    }

    @ObservationIgnored private var quietBackups = QuietBackups()
    @ObservationIgnored private var isRunningDueBackups = false

    /// Runs the open folder's backups that are due, every ten minutes. It's what the background job
    /// does, so they never both run one.
    private func runDueBackups() {
        lastBackupCheck = .now
        let out = outDirectory
        guard backingUp.isEmpty, !isRunningDueBackups, DataFolder.isOne(out), let plans = GraphPlans.load(from: out) else { return }
        let lastSaved = QuietBackups.lastSaved(in: out)
        let looked = quietBackups.worthALook(plans, records: BackupStore.records(), lastSaved: lastSaved)
        guard !looked.isEmpty else { return }
        isRunningDueBackups = true
        let confirmed = BackupJob.confirmedLogins(.standard)
        Task { [weak self] in
            let lines: [BackupJob.Line]? = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: try? BackupJob.run(outDirectory: out, options: .init(ifDue: true, ranFrom: "app, on its own"), confirmed: confirmed))
                }
            }
            guard let self else { return }
            self.isRunningDueBackups = false
            if lines == [] { self.quietBackups.foundNothing(in: looked, lastSaved: lastSaved) } else { self.settingsRevision += 1 }
        }
    }

    /// Whether this is Graphitree itself, not its screenshot or check tools, so only it changes the
    /// background job and the list of scheduled backups.
    private var isTheApp: Bool { Bundle.main.bundleIdentifier == GraphLocator.graphitreeDefaults }

    /// Lists the open graph for scheduled backups when it has any, then installs, updates or removes
    /// the background job to match the settings. Returns an error message or nil.
    @discardableResult
    func syncBackgroundJob() -> String? {
        guard isTheApp else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let hasScheduled: Bool
        if let plans = GraphPlans.load(from: outDirectory) {
            hasScheduled = ScheduledBackups.update(outDirectory: outDirectory, plans: plans)
        } else {
            hasScheduled = !ScheduledBackups.load().isEmpty
        }
        guard hasScheduled else { return UpdateAgent.sync(arguments: nil, home: home) }
        let cli = CommandLineTool.bundledPath ?? (CommandLineTool.isInstalled(home: home) ? CommandLineTool.linkPath(home: home) : nil)
        guard let cli else { return "Graphitree's command line wasn't found, so backups can't run while Graphitree is closed." }
        return UpdateAgent.sync(arguments: UpdateAgent.arguments(cli: cli), home: home)
    }

    /// Whether the background job will run this folder's scheduled backups.
    var backgroundBackupsReady: Bool {
        _ = settingsRevision
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return UpdateAgent.installedArguments(home: home)?.contains("background") == true
            && ScheduledBackups.load().contains(outDirectory.standardizedFileURL.path)
    }

    // MARK: - Restore

    private(set) var isRestoring = false
    private(set) var restoreLog = ""
    /// What the last restore did, with the folder it was for. It's kept here because the map opens
    /// again after one, and the screens with it.
    private var lastRestore: (folder: URL, result: Result<BackupRestore.Added, PlaybookError>)?

    var restoreResult: Result<BackupRestore.Added, PlaybookError>? { lastRestore.flatMap { $0.folder == outDirectory ? $0.result : nil } }

    func finishRestore() {
        lastRestore = nil
        restoreLog = ""
    }

    /// Fetches the chosen backups and adds what they have to the folder in use.
    func restore(_ sources: [BackupRestore.Source]) async {
        guard !isRestoring, !isMoving else { return }
        finishRestore()
        isRestoring = true
        let out = outDirectory, cache = Self.indexDirectory, home = agentHome
        let result: Result<BackupRestore.Added, PlaybookError> = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let log: (String) -> Void = { line in Task { @MainActor [weak self] in self?.restoreLog += line + "\n" } }
                let work = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-restore-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: work) }
                do {
                    var found: [BackupRestore.Decisions] = []
                    for (offset, source) in sources.enumerated() {
                        log("Fetching \(source.name)")
                        let folder = work.appendingPathComponent("\(offset)", isDirectory: true)
                        try BackupRestore.fetch(source, into: folder)
                        found.append(try BackupRestore.decisions(from: folder, index: GraphIndex.openCombined(source: GraphSource(outDirectory: out), cacheDirectory: cache)))
                    }
                    log("Adding what isn't here yet")
                    continuation.resume(returning: .success(try BackupRestore.add(found, to: out, now: .now, mover: { .live($0, home: home) })))
                } catch {
                    log("Stopped")
                    continuation.resume(returning: .failure(PlaybookError(message: error.localizedDescription)))
                }
            }
        }
        isRestoring = false
        lastRestore = (out, result)
        guard case .success(let added) = result, out == outDirectory else { return }
        // Other tools are told about notes once some are kept.
        if added.notes > 0 { refreshRules(loadPlaybook()) }
        FolderScan.forgetDetectedGroups(root: graphRoot)
        settingsRevision += 1
        syncBackgroundJob()
        refreshesGuideAfterLoad = true
        load()
    }

    // MARK: - Insights and learning

    private(set) var insights: UsageInsights?
    private(set) var isReadingSessions = false
    private(set) var isCheckingLibraries = false
    /// Set by Insights so the Playbook chat starts the session-learning flow when it opens.
    var wantsSessionLearning = false
    static let insightDays = 30

    /// What the last month of sessions and Graphitree's own log show.
    func loadInsights() async {
        guard !isReadingSessions else { return }
        isReadingSessions = true
        let since = Date().addingTimeInterval(-Double(Self.insightDays) * 24 * 3600)
        let source = GraphSource(outDirectory: outDirectory)
        let playbook = loadPlaybook()
        insights = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let sessions = SessionReader.scan(since: since)
                continuation.resume(returning: UsageInsights.build(events: UsageLog.load(since: since), sessions: sessions, playbook: playbook, root: source.rootPath, scheme: source.scheme))
            }
        }
        isReadingSessions = false
    }

    var logsUsage: Bool {
        get {
            _ = settingsRevision
            return UserDefaults.standard.object(forKey: UsageLog.defaultsKey) as? Bool ?? true
        }
        set {
            UserDefaults.standard.set(newValue, forKey: UsageLog.defaultsKey)
            settingsRevision += 1
        }
    }

    func clearUsageLog() {
        UsageLog.clear()
        Task { await loadInsights() }
    }

    /// The digest of the last month's sessions, and roughly what reading it costs the chat model.
    func sessionDigest() async -> (text: String, messages: Int, sessions: Int) {
        let since = Date().addingTimeInterval(-Double(Self.insightDays) * 24 * 3600)
        let source = GraphSource(outDirectory: outDirectory)
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let scan = SessionReader.scan(since: since)
                let digest = SessionDigest.make(scan, root: source.rootPath, scheme: source.scheme)
                continuation.resume(returning: (digest, scan.messages.count, scan.files))
            }
        }
    }

    /// Asks the chat model to suggest notes and picks from the owner's own sessions.
    func learnFromSessions(digest: String, playbook: Playbook, scan: StackScanResult?) {
        sendChat("Learn how I work from my Claude Code sessions in the last \(Self.insightDays) days.", playbook: playbook, scan: scan,
                 extraContext: SessionDigest.instructions + "\n\n" + digest)
    }

    /// Re-researches every library and puts what changed in the chat, for the person to apply.
    func checkLibraries() async {
        let directory = outDirectory
        let libraries = loadPlaybook().libraries
        guard !libraries.isEmpty, !isCheckingLibraries else { return }
        isCheckingLibraries = true
        let result = await draftLibraries(libraries)
        isCheckingLibraries = false
        freshness.lastLibraryCheck = .now
        switch result {
        case .success(let drafts):
            let changes = PlaybookCheck.changes(for: libraries, drafts: drafts)
            addTurn(ChatTurn(role: .assistant, text: PlaybookCheck.summary(checked: drafts.count, changes: changes), changes: changes), toChatOf: directory)
        case .failure(let error):
            addTurn(ChatTurn(role: .assistant, text: "The library check stopped: \(error.message)", isError: true), toChatOf: directory)
        }
    }

    // MARK: - Every half minute

    private func startHalfMinuteLoop() {
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                await self?.connectionTick()
                await self?.halfMinuteTick()
            }
        }
    }

    /// Shows what the command or an AI tool changed, and runs what's due.
    private func halfMinuteTick() async {
        guard case .ready = state, !isMoving else { return }
        if refreshStop == nil { catchUp() }
        if Date.now.timeIntervalSince(lastBackupCheck) > 600 { runDueBackups() }
        // The monthly library check, when it's on and Claude Code is there to do the research.
        if freshness.isLibraryCheckDue(now: .now), !isChatting, ToolLocator.command(["claude"], home: FileManager.default.homeDirectoryForCurrentUser.path) != nil {
            await checkLibraries()
        }
    }

    // MARK: - Pointers in repos

    /// The block for one repo: the playbook's picks and stack, and its folder's purpose.
    private func repoPointerBlock(for repo: String, labels: [FolderLabel], places: ProjectPlaces) -> String {
        let top = repo.split(separator: "/").first.map(String.init) ?? repo
        return RepoPointer.block(
            playbook: loadPlaybook(),
            folder: labels.first { $0.path == top },
            hasCommand: CommandLineTool.isInstalled(home: FileManager.default.homeDirectoryForCurrentUser.path),
            graph: places.graph(of: repo)
        )
    }

    /// Writes or updates the pointer in each repo. Returns what went wrong, or nil.
    func writeRepoPointers(_ repos: [String], labels: [FolderLabel]) -> String? {
        let places = ProjectPlaces(source: GraphSource(outDirectory: outDirectory), leftOut: LeftOut(lines: []))
        return changePointers(repos, "write the pointer in") { try RepoPointer.write(repoPointerBlock(for: $0, labels: labels, places: places), repo: $1) }
    }

    func removeRepoPointers(_ repos: [String]) -> String? {
        changePointers(repos, "remove the pointer from") { try RepoPointer.remove(repo: $1) }
    }

    /// One repo that can't be changed doesn't stop the rest.
    private func changePointers(_ repos: [String], _ what: String, _ change: (_ repo: String, _ path: String) throws -> Void) -> String? {
        let problems = repos.compactMap { repo -> String? in
            do { try change(repo, (graphRoot as NSString).appendingPathComponent(repo)) } catch { return "Couldn't \(what) \(repo): \(error.localizedDescription)" }
            return nil
        }
        return problems.isEmpty ? nil : problems.joined(separator: "\n")
    }

    // MARK: - Graph list

    func refreshCatalog() {
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/GitHub", isDirectory: true)
        let mapped = mappedRoots
        workQueue.async { [weak self] in
            var entries = GraphCatalog.discover(under: root)
            entries += GraphCatalog.mapped(mapped, excluding: Set(entries.map { $0.outDirectory.standardizedFileURL.path }))
            Task { @MainActor in self?.catalog = entries }
        }
    }

    var currentGraphName: String {
        catalog.first { $0.outDirectory.standardizedFileURL == outDirectory.standardizedFileURL }?.name
            ?? outDirectory.deletingLastPathComponent().lastPathComponent
    }
}

struct ProjectSize: Hashable, Sendable {
    let project: String
    let nodes: Int
}
