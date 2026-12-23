import Foundation

// The workflow: how work moves from an idea to production, as one line of stations. Each station
// has a job and a gate (when work leaves it), and can list its steps in order. Work gets on at a
// station (a way in), goes back along a path when a gate fails, and small tasks skip stations
// (routes by size).
//
// It's kept in playbook.json as `workflow`. Missing means Graphitree's default line, so someone
// who never edits it gets the default as Graphitree improves it. The default has no skills in it:
// it's a process anyone can start from and change.

struct WorkflowStep: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID().uuidString
    var name: String
    /// What happens in this step.
    var what = ""
}

struct WorkflowStation: Codable, Identifiable, Equatable, Hashable, Sendable {
    /// Short and readable, such as `shape`, so a model can name it. It never changes with the name.
    var id: String
    var name: String
    /// What the station is for, in one line.
    var job = ""
    /// When work leaves the station, written to follow "Leaves when".
    var gate = ""
    var steps: [WorkflowStep] = []
    /// Playbook skills to use at this station, by name. They're what Graphitree serves to repos
    /// whose own skills leave the station empty.
    var skills: [String] = []
    /// Whether a team may share the station's work. It matters only while the workflow runs as a team.
    var split = WorkflowSplit.never
}

/// How a team may share a station's work.
enum WorkflowSplit: String, Codable, CaseIterable, Identifiable, Sendable {
    case never
    /// Workers look things up and report; they change nothing.
    case read
    /// One worker per lane of the plan, each building in its own worktree.
    case lanes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .never: return "Never split"
        case .read: return "Read-only workers"
        case .lanes: return "One worker per lane"
        }
    }

    /// Under the station's name on the line.
    var short: String {
        switch self {
        case .never: return ""
        case .read: return "read-only"
        case .lanes: return "one per lane"
        }
    }

    /// What a station saved before there were teams gets, the same as on Graphitree's default line.
    static func standard(for station: String) -> WorkflowSplit {
        switch station {
        case "shape", "review": return .read
        case "build": return .lanes
        default: return .never
        }
    }
}

/// How work runs: one session does it all (the default), or the session the person opens leads
/// and shares some stations' work with workers.
struct WorkflowTeam: Codable, Equatable, Sendable {
    /// Where a worker opens. The raw values are what the workflow tells the lead.
    enum Host: String, Codable, CaseIterable, Identifiable, Sendable {
        case auto, subagents, herdr, sessions

        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: return "Let the lead choose"
            case .subagents: return "Inside the lead's session"
            case .herdr: return "Herdr terminals"
            case .sessions: return "Claude app sub-sessions"
            }
        }
        /// What that means for the person.
        var about: String {
            switch self {
            case .auto: return "The lead uses what the app it's in has, so it can differ from one time to the next."
            case .subagents: return "Nothing opens. Each worker still has a context of its own, and only its report goes to the lead."
            case .herdr: return "Each worker is a terminal of its own in Herdr, and starts by itself. A worker on a different AI from the lead always opens here."
            case .sessions: return "Each worker is a session of its own in the Claude app's sidebar, where pictures and pages show. You click a card to start each one."
            }
        }
        /// After a role, such as "Designer: opens in a Herdr terminal".
        var opens: String {
            switch self {
            case .auto: return "opens where the lead chooses"
            case .subagents: return "runs inside the lead's session"
            case .herdr: return "opens in a Herdr terminal"
            case .sessions: return "opens as a Claude app sub-session"
            }
        }
        /// What the lead reads. The raw value comes first: a lead's skill can look for that word.
        var told: String {
            switch self {
            case .auto: return "auto (start them with what this app has: Herdr tabs, Claude app sessions or subagents)"
            case .subagents: return "subagents"
            case .herdr: return "herdr (each in its own Herdr tab)"
            case .sessions: return "sessions (each in its own Claude app session)"
            }
        }
        /// The same for one worker, after its model. Nil leaves it to the lead.
        var toldForOne: String? {
            switch self {
            case .auto: return nil
            case .subagents: return "in subagents (inside your own session)"
            case .herdr: return "in herdr (its own Herdr terminal)"
            case .sessions: return "in sessions (its own Claude app session)"
            }
        }
    }

    static let workerRange = 1...5

    var isOn = false
    /// The most workers at once.
    var workers = 3
    /// Where workers open, unless their role has a place of its own.
    var host = Host.auto
    /// The Playbook skill that says how to lead, or nil for Graphitree's short instructions.
    var leadSkill: String?
    /// What each role runs on. A role nobody set isn't here, and nothing fills it in: that would
    /// switch the models of someone who never chose any.
    private(set) var roles: [WorkflowRole: WorkflowRunsOn] = [:]

    func runsOn(_ role: WorkflowRole) -> WorkflowRunsOn { roles[role] ?? WorkflowRunsOn() }

    mutating func set(_ role: WorkflowRole, to runsOn: WorkflowRunsOn) {
        roles[role] = runsOn == WorkflowRunsOn() ? nil : runsOn
    }

    /// Where a role's workers open. A Claude session and the Claude app run only Claude, and a GPT
    /// session only GPT, so a worker on another AI than the lead's opens in Herdr whatever is set.
    func host(of role: WorkflowRole) -> Host {
        let set = runsOn(role).host ?? host
        guard role != .lead else { return set }
        return isOnAnotherAI(role) || (set == .sessions && ai(of: role) != .claude) ? .herdr : set
    }

    /// The AI a role runs on: its model's, or the lead's. A lead that isn't set counts as Claude.
    func ai(of role: WorkflowRole) -> WorkflowAI { (runsOn(role).model ?? runsOn(.lead).model)?.ai ?? .claude }

    /// Whether a worker's AI is another than the lead's, so only Herdr can run it.
    func isOnAnotherAI(_ role: WorkflowRole) -> Bool { ai(of: role) != ai(of: .lead) }

    /// Sets a role's model, and brings down any effort the model it now runs on doesn't have.
    mutating func setModel(_ model: WorkflowModel?, for role: WorkflowRole, choices: WorkflowChoices) {
        roles[role, default: WorkflowRunsOn()].model = model
        for (role, runsOn) in roles {
            var runsOn = runsOn
            let efforts = choices.efforts(for: role, in: self)
            if let effort = runsOn.effort, !efforts.contains(effort) { runsOn.effort = efforts.last { $0 < effort } }
            set(role, to: runsOn)
        }
    }

    /// Fills in Graphitree's suggested models and efforts, for the person to take or leave. Where
    /// workers open is the person's own pick, so it stays, a role's own place too. Only Designers move,
    /// to the Claude app, where pictures show, when it's on this Mac.
    mutating func useSuggested(claudeApp: Bool = true) {
        let suggested: [(WorkflowRole, WorkflowModel, WorkflowRunsOn.Effort)] = [
            (.lead, .opus, .high), (.scout, .opus, .high), (.builder, .sonnet, .medium), (.designer, .sonnet, .high), (.reviewer, .opus, .xhigh),
        ]
        for (role, model, effort) in suggested {
            let place = role == .designer && claudeApp ? .sessions : runsOn(role).host
            set(role, to: WorkflowRunsOn(model: model, effort: effort, host: place))
        }
    }

    func isSuggested(claudeApp: Bool = true) -> Bool {
        var suggested = self
        suggested.useSuggested(claudeApp: claudeApp)
        return suggested == self
    }
}

/// Who does what in a team. The names are saved, and are what the lead calls its workers.
enum WorkflowRole: String, Codable, CodingKey, CodingKeyRepresentable, CaseIterable, Identifiable, Sendable {
    case lead, scout, builder, designer, reviewer

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// Where a kind of work gets on the line, such as a bug report at Build.
struct WorkflowEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID().uuidString
    /// What arrives, such as "Bug report".
    var name: String
    /// The station it gets on at, or nil for any station.
    var station: String?
    /// What to watch for when work comes in this way.
    var watch = ""
}

/// A path back along the line, such as Review back to Build when there are findings to fix.
struct WorkflowReturn: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID().uuidString
    var from: String
    var to: String
    var label = ""
}

/// Which stations a task of one size goes through, such as Quick: Orient, Build, Prove.
struct WorkflowRoute: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID().uuidString
    var name: String
    /// When a task is this size.
    var when = ""
    /// Station ids, in the line's order.
    var stations: [String] = []
}

struct Workflow: Codable, Equatable, Sendable {
    var version = 1
    var stations: [WorkflowStation] = []
    var entries: [WorkflowEntry] = []
    var returns: [WorkflowReturn] = []
    var routes: [WorkflowRoute] = []
    /// Playbook skills for all work, at no station of their own, such as house rules.
    var always: [String] = []
    var team = WorkflowTeam()

    /// The stations a team may split, in line order.
    var splitStations: [WorkflowStation] { stations.filter { $0.split != .never } }

    /// The roles this team can have: no Builder where nothing may split by lane, and no Scout or
    /// Reviewer where nothing may split for reading.
    var teamRoles: [WorkflowRole] {
        let splits = Set(stations.map(\.split))
        return WorkflowRole.allCases.filter { role in
            switch role {
            case .lead: return true
            case .scout, .reviewer: return splits.contains(.read)
            case .builder, .designer: return splits.contains(.lanes)
            }
        }
    }

    func station(_ id: String?) -> WorkflowStation? {
        guard let id else { return nil }
        return stations.first { $0.id == id }
    }

    func index(of id: String) -> Int? {
        stations.firstIndex { $0.id == id }
    }

    /// The station's name, or "Any station" for nil, or the id when it's gone.
    func name(of id: String?) -> String {
        guard let id else { return "Any station" }
        return station(id)?.name ?? id
    }

    func entries(at id: String) -> [WorkflowEntry] {
        entries.filter { $0.station == id }
    }

    // MARK: Editing

    /// An id for a new station named `name`: its name in lowercase with hyphens, made unique.
    func newStationID(for name: String) -> String {
        let words = name.lowercased().split { !$0.isLetter && !$0.isNumber }
        let base = words.isEmpty ? "station" : words.joined(separator: "-")
        let taken = Set(stations.map(\.id))
        var id = base
        var count = 2
        while taken.contains(id) {
            id = "\(base)-\(count)"
            count += 1
        }
        return id
    }

    /// Adds a station named `name` at `index`, returning its id.
    @discardableResult
    mutating func insertStation(named name: String, at index: Int) -> String {
        let id = newStationID(for: name)
        stations.insert(WorkflowStation(id: id, name: name), at: max(0, min(index, stations.count)))
        return id
    }

    /// Moves a station one place left (-1) or right (+1). Routes follow the line's new order.
    mutating func moveStation(_ id: String, by offset: Int) {
        guard let from = index(of: id) else { return }
        let to = from + offset
        guard stations.indices.contains(to) else { return }
        stations.swapAt(from, to)
        self = cleaned().workflow
    }

    /// What goes with a station when it's removed: the ways in at it and the paths back that
    /// start or end there.
    func attached(to id: String) -> (entries: [WorkflowEntry], returns: [WorkflowReturn]) {
        (entries.filter { $0.station == id }, returns.filter { $0.from == id || $0.to == id })
    }

    /// Removes a station, the ways in at it and the paths back to or from it, and takes it out of
    /// every route.
    mutating func removeStation(_ id: String) {
        stations.removeAll { $0.id == id }
        self = cleaned().workflow
    }

    /// The workflow with anything that names a missing station taken out, and what was taken out,
    /// in words. Run after every edit and on every model reply:
    /// - a way in at a missing station goes;
    /// - a path back from or to a missing station, or from a station to itself, goes;
    /// - a route keeps only stations on the line, once each and in the line's order;
    /// - an entry, route or path back with no name or label is kept, since the person may be typing.
    func cleaned() -> (workflow: Workflow, removed: [String]) {
        var result = self
        var removed: [String] = []
        let known = Set(stations.map(\.id))
        result.entries = entries.filter { entry in
            guard let station = entry.station, !known.contains(station) else { return true }
            removed.append("Way in \"\(entry.name)\": its station \(station) isn't on the line")
            return false
        }
        result.returns = returns.filter { path in
            if !known.contains(path.from) || !known.contains(path.to) {
                let missing = known.contains(path.from) ? path.to : path.from
                removed.append("Path back \"\(path.label)\": station \(missing) isn't on the line")
                return false
            }
            if path.from == path.to {
                removed.append("Path back \"\(path.label)\": it starts and ends at the same station")
                return false
            }
            return true
        }
        let order = Dictionary(uniqueKeysWithValues: stations.enumerated().map { ($0.element.id, $0.offset) })
        for index in result.routes.indices {
            let route = result.routes[index]
            let unknown = route.stations.filter { !known.contains($0) }
            for station in Set(unknown).sorted() {
                removed.append("Route \"\(route.name)\": station \(station) isn't on the line")
            }
            var seen: Set<String> = []
            result.routes[index].stations = route.stations
                .filter { known.contains($0) && seen.insert($0).inserted }
                .sorted { order[$0]! < order[$1]! }
        }
        return (result, removed)
    }

    /// Fresh ids for steps, ways in, paths back and routes that share one, as a hand-edited file
    /// could. Lists in SwiftUI need each id once.
    func withUniqueIDs() -> Workflow {
        var result = self
        var seen: Set<String> = []
        func fresh(_ id: inout String) {
            if id.isEmpty || !seen.insert(id).inserted {
                id = UUID().uuidString
                seen.insert(id)
            }
        }
        for station in result.stations.indices {
            for step in result.stations[station].steps.indices { fresh(&result.stations[station].steps[step].id) }
        }
        for index in result.entries.indices { fresh(&result.entries[index].id) }
        for index in result.returns.indices { fresh(&result.returns[index].id) }
        for index in result.routes.indices { fresh(&result.routes[index].id) }
        // Stations keep their ids, since everything else points at them; a repeated one is renamed.
        var stationIDs: Set<String> = []
        for index in result.stations.indices {
            var id = result.stations[index].id.trimmingCharacters(in: .whitespacesAndNewlines)
            if id.isEmpty || stationIDs.contains(id) {
                var partial = result
                partial.stations = Array(result.stations[..<index])
                id = partial.newStationID(for: result.stations[index].name)
            }
            result.stations[index].id = id
            stationIDs.insert(id)
        }
        return result
    }
}

// MARK: - Reading forgivingly

// A missing field takes its default, and an item that can't be read is skipped, so a file from
// another version, or one edited by hand, still loads.

extension KeyedDecodingContainer {
    fileprivate func workflowValue<T: Decodable>(_ key: Key, or fallback: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? fallback
    }

    /// A list of names, trimmed, without blanks or repeats.
    fileprivate func workflowNames(_ key: Key) -> [String] {
        var names: [String] = []
        for name in workflowValue(key, or: [String]()) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !names.contains(trimmed) { names.append(trimmed) }
        }
        return names
    }

    /// The items of a list that can be read, skipping the rest.
    fileprivate func readableItems<T: Decodable>(_ key: Key, as: T.Type) -> [T] {
        guard var list = try? nestedUnkeyedContainer(forKey: key) else { return [] }
        var items: [T] = []
        while !list.isAtEnd {
            if let item = try? list.decode(T.self) {
                items.append(item)
            } else if (try? list.decode(WorkflowSkipped.self)) == nil {
                break
            }
        }
        return items
    }
}

private struct WorkflowSkipped: Decodable {
    init(from decoder: Decoder) throws {}
}

extension WorkflowStep {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.workflowValue(.id, or: UUID().uuidString)
        name = values.workflowValue(.name, or: "")
        what = values.workflowValue(.what, or: "")
    }
}

extension WorkflowStation {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.workflowValue(.id, or: "")
        name = values.workflowValue(.name, or: "")
        job = values.workflowValue(.job, or: "")
        gate = values.workflowValue(.gate, or: "")
        steps = values.readableItems(.steps, as: WorkflowStep.self)
        skills = values.workflowNames(.skills)
        split = values.workflowValue(.split, or: WorkflowSplit.standard(for: id))
    }
}

extension WorkflowTeam {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isOn = values.workflowValue(.isOn, or: false)
        workers = min(max(values.workflowValue(.workers, or: 3), Self.workerRange.lowerBound), Self.workerRange.upperBound)
        host = values.workflowValue(.host, or: .auto)
        // One at a time, so a role that can't be read doesn't take the others with it.
        if let saved = try? values.nestedContainer(keyedBy: WorkflowRole.self, forKey: .roles) {
            for role in WorkflowRole.allCases {
                var runsOn = saved.workflowValue(role, or: WorkflowRunsOn())
                // The person opens the lead, so a place for it says nothing.
                if role == .lead { runsOn.host = nil }
                set(role, to: runsOn)
            }
        } else if host == .herdr || host == .sessions {
            // Up to 0.13.1 the place was only for workers that build, and the others stayed with the lead.
            for role in [WorkflowRole.scout, .reviewer] { set(role, to: WorkflowRunsOn(host: .subagents)) }
        }
        let skill: String? = values.workflowValue(.leadSkill, or: nil)
        leadSkill = (skill?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) ? nil : skill
    }
}

extension WorkflowEntry {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.workflowValue(.id, or: UUID().uuidString)
        name = values.workflowValue(.name, or: "")
        let station: String? = values.workflowValue(.station, or: nil)
        self.station = (station?.isEmpty ?? true) ? nil : station
        watch = values.workflowValue(.watch, or: "")
    }
}

extension WorkflowReturn {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.workflowValue(.id, or: UUID().uuidString)
        from = values.workflowValue(.from, or: "")
        to = values.workflowValue(.to, or: "")
        label = values.workflowValue(.label, or: "")
    }
}

extension WorkflowRoute {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = values.workflowValue(.id, or: UUID().uuidString)
        name = values.workflowValue(.name, or: "")
        when = values.workflowValue(.when, or: "")
        stations = values.workflowValue(.stations, or: [])
    }
}

extension Workflow {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = values.workflowValue(.version, or: 1)
        stations = values.readableItems(.stations, as: WorkflowStation.self)
        entries = values.readableItems(.entries, as: WorkflowEntry.self)
        returns = values.readableItems(.returns, as: WorkflowReturn.self)
        routes = values.readableItems(.routes, as: WorkflowRoute.self)
        always = values.workflowNames(.always)
        team = values.workflowValue(.team, or: WorkflowTeam())
        self = withUniqueIDs()
    }
}

// MARK: - The default line

extension Workflow {
    /// Graphitree's default: nine stations from orienting to learning after it ships, with no
    /// skills or tools in it. Its ids are fixed, so it compares equal to itself across launches.
    static let standard: Workflow = {
        func step(_ station: String, _ number: Int, _ name: String, _ what: String) -> WorkflowStep {
            WorkflowStep(id: "\(station)-\(number)", name: name, what: what)
        }
        let stations = [
            WorkflowStation(id: "orient", name: "Orient", job: "Know the project before touching it.",
                            gate: "you know how to build, test and run it, and how big the task is."),
            WorkflowStation(id: "shape", name: "Shape", job: "Decide what to build before building it.",
                            gate: "the design's open questions are answered and you say go. \"Not yet\" waits for answers; \"Stop\" ends the line here.",
                            steps: [
                                step("shape", 1, "Problem statement", "Say the problem and why. Look in the project first, and ask only what it can't answer."),
                                step("shape", 2, "Ideas and requirements", "Bring your ideas, drawings and screenshots, or ask for two to four options with a pick and the requirements each would set."),
                                step("shape", 3, "Draw the flow", "A flow with branches or hand-offs gets drawn, and edits to the drawing are decisions."),
                                step("shape", 4, "Spec and data model", "The design: the main points first, details after, the data model, and open questions to answer."),
                            ], split: .read),
            WorkflowStation(id: "plan", name: "Plan", job: "Turn the approved design into slices.",
                            gate: "you approve the phases.",
                            steps: [
                                step("plan", 1, "Start from the approved design", "It has a go, or every open question has an answer. If not, name what's missing and wait. A call that's costly to change gets its own question."),
                                step("plan", 2, "Check the scope", "One plan per part that works on its own, saved where the project keeps its plans."),
                                step("plan", 3, "Map the files", "Which files are made or changed, and what each is for, following the project's patterns."),
                                step("plan", 4, "Slice into tasks", "Thin slices through every layer, each with its own test, its interfaces and what blocks it."),
                                step("plan", 5, "Group into phases", "Each phase ends where the result can be checked. Production, secrets, payments and approvals stay with a person."),
                                step("plan", 6, "Self-review", "Against the design: every requirement has a task, names match, and the likely failures are tested."),
                            ]),
            WorkflowStation(id: "build", name: "Build", job: "One slice at a time, test first.",
                            gate: "the slice's test and the whole suite pass.", split: .lanes),
            WorkflowStation(id: "prove", name: "Prove", job: "Evidence, not a feeling.",
                            gate: "every check passes and each claim has fresh output."),
            WorkflowStation(id: "review", name: "Review", job: "Fresh eyes, against the spec.",
                            gate: "the verdict is \"Ship\".", split: .read),
            WorkflowStation(id: "integrate", name: "Integrate", job: "Only this change, with its evidence.",
                            gate: "the change is merged."),
            WorkflowStation(id: "ship", name: "Ship", job: "A person runs production; the agent prepares it.",
                            gate: "the smoke check passes and the watch window ends."),
            WorkflowStation(id: "after", name: "After it ships", job: "Make the next task easier.",
                            gate: "the lesson sits where the next task reads it. Then back to Orient."),
        ]
        let entries = [
            WorkflowEntry(id: "entry-new-project", name: "New project", station: "orient",
                          watch: "Write the project's agent instructions before the first feature, so every later session reads the same rules and commands."),
            WorkflowEntry(id: "entry-new-to-you", name: "Project new to you", station: "orient",
                          watch: "Find how to build, test and run it before changing anything."),
            WorkflowEntry(id: "entry-problem-or-idea", name: "A problem or an idea", station: "shape",
                          watch: "Nothing is built before you say go. A clear, small request skips Shape; a one-step one skips Plan."),
            WorkflowEntry(id: "entry-change-shipped", name: "Change to shipped work", station: "shape",
                          watch: "Say what it does now and what it will do. A wide change goes expand, migrate, contract. A stored format changes with a migration and a test that reads the old one."),
            WorkflowEntry(id: "entry-quick-fix", name: "Quick fix", station: "build",
                          watch: "Only clear, small and reversible. If it grows, it goes back to Shape."),
            WorkflowEntry(id: "entry-bug-report", name: "Bug report", station: "build",
                          watch: "One command that fails on the reported symptom before any theory. After three failed fixes, stop and rethink."),
            WorkflowEntry(id: "entry-production", name: "Problem in production", station: "build",
                          watch: "A person runs anything against production; the agent prepares one command per step. Rule out what's local to one machine or account first."),
            WorkflowEntry(id: "entry-review-comments", name: "Review comments", station: "review",
                          watch: "Check each point against the code before changing anything. Push back with reasons, and end with what's fixed, open and rejected."),
            WorkflowEntry(id: "entry-choice", name: "A choice with consequences", station: nil,
                          watch: "Two or three real options and a pick; you choose. A record only when it's hard to reverse. Then back where you were."),
            WorkflowEntry(id: "entry-repeat-mistake", name: "A mistake that repeats", station: "after",
                          watch: "The smallest fix that stops it: a check for a mechanical mistake, a rule for a judgement call."),
        ]
        let returns = [
            WorkflowReturn(id: "return-check-fails", from: "prove", to: "build", label: "a check fails"),
            WorkflowReturn(id: "return-findings", from: "review", to: "build", label: "findings to fix"),
            WorkflowReturn(id: "return-rollback", from: "ship", to: "build", label: "rollback, then a fix"),
            WorkflowReturn(id: "return-lessons", from: "after", to: "orient", label: "lessons feed the next task"),
        ]
        let routes = [
            WorkflowRoute(id: "route-quick", name: "Quick", when: "Clear, small and reversible", stations: ["orient", "build", "prove"]),
            WorkflowRoute(id: "route-change", name: "A change", when: "One or two pieces in one part of the code, a clear outcome",
                          stations: ["orient", "shape", "build", "prove", "review", "integrate"]),
            WorkflowRoute(id: "route-change-pieces", name: "A change in pieces",
                          when: "Three or more pieces that could each be built on their own, even in one part of the code. A design already agreed skips Shape, never Plan: the plan is where the split is worked out",
                          stations: ["orient", "shape", "plan", "build", "prove", "review", "integrate"]),
            WorkflowRoute(id: "route-project", name: "A project", when: "Several parts, or more than one session", stations: stations.map(\.id)),
        ]
        return Workflow(stations: stations, entries: entries, returns: returns, routes: routes)
    }()
}

// MARK: - What changed

enum WorkflowDiff {
    /// A role that changed, such as "Designer: Sonnet, high effort, opens in a Herdr terminal". It may
    /// only have moved, as when a lead on another AI sends it to Herdr, so its place is said whenever
    /// the line about where workers open doesn't say it.
    private static func roleChange(_ role: WorkflowRole, from old: Workflow, to new: Workflow) -> String? {
        let (was, now) = (old.team.runsOn(role), new.team.runsOn(role))
        let (from, place) = (old.team.host(of: role), new.team.host(of: role))
        let followed = was.host == nil && now.host == nil && from == old.team.host && place == new.team.host
        let hasMoved = from != place && !followed && new.teamRoles.contains(role)
        guard was != now || hasMoved else { return nil }
        let saysPlace = role != .lead && (now.host != nil || was.host != nil || place != new.team.host || hasMoved)
        var parts = [now.model?.title, now.effort.map { "\($0.title.lowercased()) effort" }].compactMap { $0 }
        if parts.isEmpty, was.model != nil || was.effort != nil || !saysPlace { parts.append(role == .lead ? "not set" : "same as the lead") }
        if saysPlace { parts.append(place.opens) }
        return "\(role.title): \(parts.joined(separator: ", "))"
    }

    /// What changed from `old` to `new`, one short line each, for the review of waiting changes and
    /// the preview of a model's reply or an import. Two that don't read the same always give a line.
    static func changes(from old: Workflow, to new: Workflow) -> [String] {
        var lines: [String] = []
        let oldIDs = Set(old.stations.map(\.id))
        let newIDs = Set(new.stations.map(\.id))

        for (index, station) in new.stations.enumerated() where !oldIDs.contains(station.id) {
            let place = index == 0 ? "at the start" : "after \(new.stations[index - 1].name)"
            lines.append("Added station \(station.name), \(place)")
        }
        for station in old.stations where !newIDs.contains(station.id) {
            lines.append("Removed station \(station.name)")
        }
        // Order among the stations both have.
        let oldOrder = old.stations.map(\.id).filter(newIDs.contains)
        let newOrder = new.stations.map(\.id).filter(oldIDs.contains)
        if oldOrder != newOrder {
            lines.append("New order: " + new.stations.map(\.name).joined(separator: ", "))
        }
        for station in new.stations {
            // A new one is held against an empty one, so what's in it is said too.
            let before = old.station(station.id) ?? WorkflowStation(id: station.id, name: station.name)
            if before.name != station.name { lines.append("Renamed \(before.name) to \(station.name)") }
            if before.job != station.job { lines.append("\(station.name)'s job: \(station.job.isEmpty ? "removed" : station.job)") }
            if before.gate != station.gate { lines.append("\(station.name) leaves when \(station.gate.isEmpty ? "(no gate)" : station.gate)") }
            if let steps = stepChanges(before.steps, station.steps) { lines.append("\(station.name): \(steps)") }
            let added = station.skills.filter { !before.skills.contains($0) }
            let dropped = before.skills.filter { !station.skills.contains($0) }
            if !added.isEmpty || !dropped.isEmpty {
                var parts: [String] = []
                if !added.isEmpty { parts.append("uses \(added.joined(separator: ", "))") }
                if !dropped.isEmpty { parts.append("no longer uses \(dropped.joined(separator: ", "))") }
                lines.append("\(station.name) " + parts.joined(separator: " and "))
            }
            if isMoved(before.skills, station.skills) || (added.isEmpty && dropped.isEmpty && before.skills != station.skills) {
                lines.append("\(station.name)'s skills in a new order: \(station.skills.joined(separator: ", "))")
            }
            if before.split != station.split { lines.append("\(station.name) in a team: \(station.split.title.lowercased())") }
        }
        let allWork = new.always.filter { !old.always.contains($0) }
        let noLonger = old.always.filter { !new.always.contains($0) }
        if !allWork.isEmpty { lines.append("For all work: \(allWork.joined(separator: ", "))") }
        if !noLonger.isEmpty { lines.append("No longer for all work: \(noLonger.joined(separator: ", "))") }
        if isMoved(old.always, new.always) || (allWork.isEmpty && noLonger.isEmpty && old.always != new.always) {
            lines.append("Skills for all work in a new order: \(new.always.joined(separator: ", "))")
        }
        if old.team.isOn != new.team.isOn { lines.append(new.team.isOn ? "Runs as a team" : "Runs as one session") }
        if old.team.workers != new.team.workers { lines.append("Most workers at once: \(new.team.workers)") }
        if old.team.host != new.team.host { lines.append("Where workers open: \(new.team.host.title)") }
        lines += WorkflowRole.allCases.compactMap { roleChange($0, from: old, to: new) }
        if old.team.leadSkill != new.team.leadSkill {
            // The short instructions keep every worker inside, wherever it's set to open.
            let isAway = new.teamRoles.contains { $0 != .lead && [.herdr, .sessions].contains(new.team.host(of: $0)) }
            let moves = !isAway || (old.team.leadSkill != nil && new.team.leadSkill != nil) ? ""
                : new.team.leadSkill == nil ? ", so every worker runs inside the lead's session" : ", so workers open where they're set"
            lines.append("How to lead: " + (new.team.leadSkill ?? "Graphitree's short instructions") + moves)
        }

        /// What the lines above can't say about a list: a new order, or a change in one of two with
        /// the same key.
        func rest<Item>(_ list: String, _ before: [Item], _ after: [Item], key: (Item) -> String, said: (Item) -> [String]) {
            guard before.map(said) != after.map(said) else { return }
            if hasTwins(before.map(key)) || hasTwins(after.map(key)) {
                lines.append(isSameSet(before.map(said), after.map(said)) ? "\(list) are in a new order" : "\(list) changed")
            } else if isMoved(before.map(key), after.map(key)) {
                lines.append("\(list) are in a new order")
            }
        }

        func entryKey(_ entry: WorkflowEntry) -> String { PlaybookLibrary.key(entry.name) }
        let oldEntries = Dictionary(old.entries.map { (entryKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        let newEntries = Dictionary(new.entries.map { (entryKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        for entry in new.entries {
            guard let before = oldEntries[entryKey(entry)] else {
                lines.append("Added way in \"\(entry.name)\" at \(new.name(of: entry.station))" + (entry.watch.isEmpty ? "" : ": \(entry.watch)"))
                continue
            }
            if before.name != entry.name { lines.append("Renamed way in \"\(before.name)\" to \"\(entry.name)\"") }
            if before.station != entry.station { lines.append("Way in \"\(entry.name)\" now gets on at \(new.name(of: entry.station))") }
            if before.watch != entry.watch { lines.append("Way in \"\(entry.name)\": new note on what to watch for") }
        }
        for entry in old.entries where newEntries[entryKey(entry)] == nil {
            lines.append("Removed way in \"\(entry.name)\"")
        }
        func said(_ entry: WorkflowEntry) -> [String] { [entry.name, entry.station ?? "", entry.watch] }
        rest("Ways in", old.entries, new.entries, key: entryKey, said: said)

        func returnKey(_ path: WorkflowReturn) -> String { path.from + ">" + path.to }
        let oldReturns = Dictionary(old.returns.map { (returnKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        let newReturns = Dictionary(new.returns.map { (returnKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        for path in new.returns {
            let span = "\(new.name(of: path.from)) back to \(new.name(of: path.to))"
            if let before = oldReturns[returnKey(path)] {
                if before.label != path.label { lines.append("Path back \(span) is now \"\(path.label)\"") }
            } else {
                lines.append("Added path back \(span), \"\(path.label)\"")
            }
        }
        for path in old.returns where newReturns[returnKey(path)] == nil {
            lines.append("Removed path back \(old.name(of: path.from)) to \(old.name(of: path.to)), \"\(path.label)\"")
        }
        func said(_ path: WorkflowReturn) -> [String] { [path.from, path.to, path.label] }
        rest("Paths back", old.returns, new.returns, key: returnKey, said: said)

        func routeKey(_ route: WorkflowRoute) -> String { PlaybookLibrary.key(route.name) }
        let oldRoutes = Dictionary(old.routes.map { (routeKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        let newRoutes = Dictionary(new.routes.map { (routeKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        for route in new.routes {
            let path = route.stations.map { new.name(of: $0) }.joined(separator: ", ")
            if let before = oldRoutes[routeKey(route)] {
                if before.name != route.name { lines.append("Renamed route \"\(before.name)\" to \"\(route.name)\"") }
                if before.stations != route.stations { lines.append("Route \"\(route.name)\": \(path)") }
                if before.when != route.when { lines.append("Route \"\(route.name)\" is for: \(route.when)") }
            } else {
                lines.append("Added route \"\(route.name)\"" + (route.when.isEmpty ? "" : " (\(route.when))") + ": \(path)")
            }
        }
        for route in old.routes where newRoutes[routeKey(route)] == nil {
            lines.append("Removed route \"\(route.name)\"")
        }
        func said(_ route: WorkflowRoute) -> [String] { [route.name, route.when] + route.stations }
        rest("Routes", old.routes, new.routes, key: routeKey, said: said)
        return lines
    }

    /// Whether the ones both lists have are in another order.
    private static func isMoved(_ old: [String], _ new: [String]) -> Bool {
        let before = Set(old), after = Set(new)
        return old.filter(after.contains) != new.filter(before.contains)
    }

    private static func hasTwins(_ keys: [String]) -> Bool { Set(keys).count < keys.count }

    private static func isSameSet(_ old: [[String]], _ new: [[String]]) -> Bool {
        old.sorted { $0.lexicographicallyPrecedes($1) } == new.sorted { $0.lexicographicallyPrecedes($1) }
    }

    /// "added step Sleep on it, removed steps One, Two", or nil when the steps are the same.
    private static func stepChanges(_ old: [WorkflowStep], _ new: [WorkflowStep]) -> String? {
        func key(_ step: WorkflowStep) -> String { PlaybookLibrary.key(step.name) }
        func said(_ step: WorkflowStep) -> [String] { [step.name, step.what] }
        guard old.map(said) != new.map(said) else { return nil }
        let oldByName = Dictionary(old.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
        let newKeys = Set(new.map(key))
        let added = new.filter { oldByName[key($0)] == nil }
        let removed = old.filter { !newKeys.contains(key($0)) }
        let changed = new.filter { step in oldByName[key(step)].map { said($0) != said(step) } ?? false }
        func part(_ verb: String, _ steps: [WorkflowStep]) -> String? {
            guard !steps.isEmpty else { return nil }
            return "\(verb) step\(steps.count == 1 ? "" : "s") " + steps.map { $0.name.isEmpty ? "(no name)" : $0.name }.joined(separator: ", ")
        }
        var parts = [part("added", added), part("removed", removed), part("changed", changed)].compactMap { $0 }
        if hasTwins(old.map(key)) || hasTwins(new.map(key)) {
            // Two with one name: the parts above may miss what changed in the second.
            parts.append(isSameSet(old.map(said), new.map(said)) ? "steps reordered" : "steps changed")
        } else if isMoved(old.map(key), new.map(key)) {
            parts.append("steps reordered")
        }
        return parts.joined(separator: ", ")
    }
}
