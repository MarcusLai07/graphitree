import Foundation

// Changing the workflow by prompt. The person types what they want; the model that builds their
// graph (the same one the Playbook chat uses) answers with a short reply and the whole workflow as
// it would be. Graphitree shows what changed, and nothing is saved until the person applies it.
// Each request starts from the workflow as it is now: there's no chat history to carry.

struct WorkflowProposal: Equatable, Sendable {
    var reply: String
    /// The workflow as the model would have it, cleaned. Nil when the model changed nothing.
    var workflow: Workflow?
    /// What changed, one line each.
    var changes: [String] = []
    /// What Graphitree took out of the reply because it named a station that isn't on the line.
    var removed: [String] = []
}

enum WorkflowChat {
    // MARK: What the model is told

    static func instructions(_ workflow: Workflow, asksForJSON: Bool) -> String {
        var lines: [String] = []
        lines.append("You edit a developer's workflow in Graphitree, a Mac app. The workflow is how their work moves from an idea to production, drawn as one line of stations. The owner asks for a change; you answer with a short reply and the complete workflow after the change.")
        lines.append("")
        lines.append("Fields:")
        lines.append("- stations, in the line's order. id is short and readable: lowercase letters, digits and hyphens. Keep every existing station's id, even when you rename it. A new station gets a new id made from its name. name is one to three words. job is one line on what the station is for. gate says when work leaves the station and reads after \"Leaves when\", such as \"the slice's test and the whole suite pass.\" steps is optional: the steps inside the station in order, each with a name and a line on what happens.")
        lines.append("- entries are the ways work gets on the line. name is what arrives, such as \"Bug report\". station is the id of the station it gets on at, or \"\" for any station. watch is what to watch for when work comes in this way.")
        lines.append("- returns are the paths back along the line. from and to are station ids; label says when work goes back, such as \"a check fails\".")
        lines.append("- routes say which stations a task of one size goes through. name, when (when a task is this size), and stations: ids in the line's order.")
        lines.append("")
        lines.append("Rules:")
        lines.append("- Change only what the owner asks for, plus what the change needs. Keep everything else exactly as it is, word for word.")
        lines.append("- When a station is removed, its ways in and paths back go too, and it leaves every route, unless the owner says where they move.")
        lines.append("- A new station that a route should include goes into that route.")
        lines.append("- Keep the text generic: no skill, tool, product or project names unless the owner writes them.")
        lines.append("- Write the way the existing text is written: plain, short sentences.")
        lines.append("- If the request is unclear, or would leave no stations, return the workflow unchanged and ask your question in the reply.")
        lines.append("- reply is one or two sentences: what you changed, or your question.")
        if asksForJSON {
            lines.append("- Answer with one JSON object and nothing else: {\"reply\": string, \"workflow\": {\"stations\": [{\"id\", \"name\", \"job\", \"gate\", \"steps\": [{\"name\", \"what\"}]}], \"entries\": [{\"name\", \"station\", \"watch\"}], \"returns\": [{\"from\", \"to\", \"label\"}], \"routes\": [{\"name\", \"when\", \"stations\": [string]}]}}.")
        }
        lines.append("")
        lines.append("The workflow now:")
        lines.append(modelJSON(workflow))
        return lines.joined(separator: "\n")
    }

    /// The workflow as the model sees it: station ids, and no ids for anything else.
    static func modelJSON(_ workflow: Workflow) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: modelJSONObject(workflow), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func modelJSONObject(_ workflow: Workflow) -> [String: Any] {
        [
            "stations": workflow.stations.map { station -> [String: Any] in
                [
                    "id": station.id, "name": station.name, "job": station.job, "gate": station.gate,
                    "steps": station.steps.map { ["name": $0.name, "what": $0.what] },
                ]
            },
            "entries": workflow.entries.map { ["name": $0.name, "station": $0.station ?? "", "watch": $0.watch] },
            "returns": workflow.returns.map { ["from": $0.from, "to": $0.to, "label": $0.label] },
            "routes": workflow.routes.map { ["name": $0.name, "when": $0.when, "stations": $0.stations] as [String: Any] },
        ]
    }

    static var schemaObject: [String: Any] {
        func object(_ properties: [String: Any]) -> [String: Any] {
            ["type": "object", "additionalProperties": false, "properties": properties, "required": properties.keys.sorted()]
        }
        let text: [String: Any] = ["type": "string"]
        func list(_ items: [String: Any]) -> [String: Any] { ["type": "array", "items": items] }
        let step = object(["name": text, "what": text])
        let station = object(["id": text, "name": text, "job": text, "gate": text, "steps": list(step)])
        let entry = object(["name": text, "station": text, "watch": text])
        let path = object(["from": text, "to": text, "label": text])
        let route = object(["name": text, "when": text, "stations": list(text)])
        let workflow = object(["stations": list(station), "entries": list(entry), "returns": list(path), "routes": list(route)])
        return object(["reply": text, "workflow": workflow])
    }

    static var schema: String {
        let data = (try? JSONSerialization.data(withJSONObject: schemaObject, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Sending

    static func cliArguments(request: String, workflow: Workflow) -> [String] {
        cliArguments(request: request, system: instructions(workflow, asksForJSON: false), schema: schema)
    }

    static func cliArguments(request: String, system: String, schema: String) -> [String] {
        [
            "-p", request,
            "--system-prompt", system,
            "--output-format", "json",
            "--json-schema", schema,
            // What it's told is all it needs, so it gets no tools at all.
            "--tools", "",
            "--permission-mode", "dontAsk",
            "--setting-sources", "project",
            "--strict-mcp-config",
            "--no-session-persistence",
        ]
    }

    static func send(
        _ request: String,
        workflow: Workflow,
        engine: ChatEngine,
        onProcess: @escaping @Sendable (Process) -> Void = { _ in }
    ) async throws -> WorkflowProposal {
        let object = try await requestObject(
            request, system: { instructions(workflow, asksForJSON: $0) }, schema: schemaObject,
            keys: ["reply", "workflow"], engine: engine, onProcess: onProcess
        )
        return proposal(from: object, base: workflow)
    }

    /// Sends one request and returns the JSON object the model answered with. An answer in plain
    /// text comes back as `["reply": text]`. `system` is told whether it must ask for JSON itself,
    /// for servers that can't be given the schema.
    static func requestObject(
        _ request: String,
        system: @escaping @Sendable (Bool) -> String,
        schema schemaObject: [String: Any],
        keys: [String],
        engine: ChatEngine,
        onProcess: @escaping @Sendable (Process) -> Void = { _ in }
    ) async throws -> [String: Any] {
        switch engine.backend {
        case .claudeCode(let command):
            let data = (try? JSONSerialization.data(withJSONObject: schemaObject, options: [.sortedKeys])) ?? Data()
            let arguments = cliArguments(request: request, system: system(false), schema: String(decoding: data, as: UTF8.self))
            let output: String = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-workflow-\(UUID().uuidString)")
                        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                        defer { try? FileManager.default.removeItem(at: scratch) }
                        let result = try ProcessRunner.run(command, arguments, in: scratch, timeout: 300, onStart: onProcess)
                        if result.timedOut { throw PlaybookError(message: "Claude Code stopped before it answered.") }
                        if result.status != 0 && result.output.isEmpty {
                            let errors = result.errors.trimmingCharacters(in: .whitespacesAndNewlines)
                            throw PlaybookError(message: errors.isEmpty ? "Claude Code stopped with exit \(result.status)." : errors)
                        }
                        continuation.resume(returning: result.output)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            return try cliObject(output, keys: keys)
        case .anthropic(let key, let model):
            var headers = ["x-api-key": key, "anthropic-version": "2026-10-21"]
            for structured in [true, false] {
                headers["anthropic-beta"] = structured && PlaybookChat.fallbackModels.contains(model) ? "server-side-fallback-2026-07-01" : nil
                var body: [String: Any] = [
                    "model": model,
                    "max_tokens": 16_000,
                    "system": system(!structured),
                    "messages": [["role": "user", "content": request]],
                ]
                if structured {
                    body["output_config"] = ["format": ["type": "json_schema", "schema": schemaObject]]
                    if PlaybookChat.fallbackModels.contains(model) { body["fallbacks"] = "default" }
                }
                let (status, object) = try await PlaybookChat.post("https://api.anthropic.com/v1/messages", headers: headers, body: body)
                if status == 400 && structured { continue }
                guard (200..<300).contains(status) else { throw PlaybookError(message: PlaybookChat.apiError(object, status: status)) }
                if object["stop_reason"] as? String == "refusal" {
                    throw PlaybookError(message: "The model declined to answer that. Try asking another way.")
                }
                let text = (object["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
                return looseObject(text, keys: keys)
            }
            throw PlaybookError(message: "The Anthropic API didn't accept the request.")
        case .openAI(let url, let headers, let model):
            let messages: [[String: Any]] = [
                ["role": "system", "content": system(true)],
                ["role": "user", "content": request],
            ]
            let (status, object) = try await PlaybookChat.post(url, headers: headers, body: ["model": model, "messages": messages])
            guard (200..<300).contains(status) else { throw PlaybookError(message: PlaybookChat.apiError(object, status: status)) }
            let message = ((object["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]) ?? [:]
            return looseObject((message["content"] as? String) ?? "", keys: keys)
        }
    }

    // MARK: Reading the reply

    /// Claude Code's JSON result: `structured_output`, or JSON in `result` as a fallback.
    static func parseCLI(_ output: String, base: Workflow) throws -> WorkflowProposal {
        proposal(from: try cliObject(output, keys: ["reply", "workflow"]), base: base)
    }

    /// A reply that should be JSON but may come wrapped in a code fence or prose. Plain text still
    /// shows as the reply, with no change.
    static func parseLoose(_ text: String, base: Workflow) -> WorkflowProposal {
        proposal(from: looseObject(text, keys: ["reply", "workflow"]), base: base)
    }

    static func cliObject(_ output: String, keys: [String]) throws -> [String: Any] {
        guard let data = output.data(using: .utf8),
              let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlaybookError(message: "Claude Code's reply wasn't JSON.")
        }
        if envelope["is_error"] as? Bool == true {
            throw PlaybookError(message: (envelope["result"] as? String) ?? "Claude Code reported an error.")
        }
        if let object = envelope["structured_output"] as? [String: Any] { return object }
        return looseObject((envelope["result"] as? String) ?? "", keys: keys)
    }

    /// The JSON object in a reply that should be JSON, with one of `keys`. Otherwise the text as `reply`.
    static func looseObject(_ text: String, keys: [String]) -> [String: Any] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start < end,
           let data = String(trimmed[start...end]).data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], keys.contains(where: { object[$0] != nil }) {
            return object
        }
        return ["reply": trimmed]
    }

    /// The reply, and the workflow it carries cleaned up and compared with `base`.
    static func proposal(from object: [String: Any], base: Workflow) -> WorkflowProposal {
        let reply = ((object["reply"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = object["workflow"] as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: raw),
              var workflow = try? JSONDecoder().decode(Workflow.self, from: data) else {
            return WorkflowProposal(reply: reply)
        }
        workflow.stations = workflow.stations.map { station in
            var station = station
            station.name = station.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return station
        }.filter { !$0.name.isEmpty }
        guard !workflow.stations.isEmpty else {
            return WorkflowProposal(reply: reply.isEmpty ? "The answer had no stations in it, so nothing changed." : reply)
        }
        workflow = keepingIDs(of: base, in: workflow.withUniqueIDs())
        let (cleaned, removed) = workflow.cleaned()
        let changes = WorkflowDiff.changes(from: base, to: cleaned)
        guard !changes.isEmpty else {
            return WorkflowProposal(reply: reply.isEmpty ? "Nothing changed." : reply, removed: removed)
        }
        return WorkflowProposal(reply: reply, workflow: cleaned, changes: changes, removed: removed)
    }

    /// The model doesn't see the ids of steps, ways in, paths back and routes. Items that match
    /// one in `base` take its id back, so an applied change keeps what's open on screen.
    static func keepingIDs(of base: Workflow, in workflow: Workflow) -> Workflow {
        var result = workflow
        result.always = base.always
        result.team = base.team
        func key(_ text: String) -> String { PlaybookLibrary.key(text) }
        for index in result.stations.indices {
            guard let before = base.station(result.stations[index].id) else { continue }
            // The model never sees skills or how a team works, so a station keeps what it had.
            result.stations[index].skills = before.skills
            result.stations[index].split = before.split
            let steps = Dictionary(before.steps.map { (key($0.name), $0.id) }, uniquingKeysWith: { first, _ in first })
            for step in result.stations[index].steps.indices {
                if let id = steps[key(result.stations[index].steps[step].name)] { result.stations[index].steps[step].id = id }
            }
        }
        let entries = Dictionary(base.entries.map { (key($0.name), $0.id) }, uniquingKeysWith: { first, _ in first })
        for index in result.entries.indices {
            if let id = entries[key(result.entries[index].name)] { result.entries[index].id = id }
        }
        let returns = Dictionary(base.returns.map { ($0.from + ">" + $0.to, $0.id) }, uniquingKeysWith: { first, _ in first })
        for index in result.returns.indices {
            if let id = returns[result.returns[index].from + ">" + result.returns[index].to] { result.returns[index].id = id }
        }
        let routes = Dictionary(base.routes.map { (key($0.name), $0.id) }, uniquingKeysWith: { first, _ in first })
        for index in result.routes.indices {
            if let id = routes[key(result.routes[index].name)] { result.routes[index].id = id }
        }
        // Two items given the same id by name (a repeated name) get fresh ones again.
        return result.withUniqueIDs()
    }

    // MARK: Which station a repo's own skills cover

    /// `forPlaybook` is for skills the owner is adding to the Playbook, where the station is the one
    /// that uses the skill, rather than a repo's own skills, which cover a station.
    static func coverageInstructions(_ workflow: Workflow, skills: [WorkflowServing.OwnSkill], asksForJSON: Bool, forPlaybook: Bool = false) -> String {
        var lines: [String] = []
        if forPlaybook {
            lines.append("You match AI skills the owner is adding to their Playbook in Graphitree, a Mac app, to the stations of their workflow. A skill fits a station when it does that station's job: every repo that follows the workflow then gets it at that station. Most skills fit one station; many fit none, such as a skill for one library or one file format.")
        } else {
            lines.append("You match a code repo's own AI skills to the stations of the owner's workflow in Graphitree, a Mac app. A skill covers a station when it does that station's job, so the owner's own skill for that station isn't needed in this repo. Most skills cover one station; many cover none, such as a skill for one library or one file format.")
        }
        lines.append("")
        lines.append("Answer with covers: one item per skill, in the order given, with skill (its exact name) and station (a station id from the list, or \"\" when it covers none). Only say a skill covers a station when its description clearly does that station's job.")
        if asksForJSON { lines.append("Answer with one JSON object and nothing else: {\"covers\": [{\"skill\": string, \"station\": string}]}.") }
        lines.append("")
        lines.append("Stations:")
        for station in workflow.stations {
            lines.append("- \(station.id): \(station.name). \(station.job) Leaves when \(station.gate)")
        }
        lines.append("")
        lines.append(forPlaybook ? "The skills:" : "The repo's skills:")
        for skill in skills {
            lines.append("- \(skill.name): \(skill.description.isEmpty ? "(no description)" : skill.description)")
        }
        return lines.joined(separator: "\n")
    }

    static var coverageSchemaObject: [String: Any] {
        let item: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": ["skill": ["type": "string"], "station": ["type": "string"]],
            "required": ["skill", "station"],
        ]
        return ["type": "object", "additionalProperties": false, "properties": ["covers": ["type": "array", "items": item]], "required": ["covers"]]
    }

    /// The model's guess at which station each of the repo's skills covers, for the owner to check.
    static func suggestCoverage(
        _ skills: [WorkflowServing.OwnSkill],
        workflow: Workflow,
        forPlaybook: Bool = false,
        engine: ChatEngine,
        onProcess: @escaping @Sendable (Process) -> Void = { _ in }
    ) async throws -> [String: String] {
        guard !skills.isEmpty else { return [:] }
        let object = try await requestObject(
            "Which station does each skill cover?", system: { coverageInstructions(workflow, skills: skills, asksForJSON: $0, forPlaybook: forPlaybook) },
            schema: coverageSchemaObject, keys: ["covers"], engine: engine, onProcess: onProcess
        )
        return coverage(from: object, skills: skills, workflow: workflow)
    }

    /// Skill name to station id, for skills and stations that exist. A skill that covers none is left out.
    static func coverage(from object: [String: Any], skills: [WorkflowServing.OwnSkill], workflow: Workflow) -> [String: String] {
        let names = Set(skills.map(\.name))
        var result: [String: String] = [:]
        for item in (object["covers"] as? [[String: Any]]) ?? [] {
            guard let skill = item["skill"] as? String, names.contains(skill),
                  let station = item["station"] as? String, workflow.station(station) != nil else { continue }
            result[skill] = station
        }
        return result
    }
}
