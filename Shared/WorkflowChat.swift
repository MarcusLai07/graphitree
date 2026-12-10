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
        [
            "-p", request,
            "--system-prompt", instructions(workflow, asksForJSON: false),
            "--output-format", "json",
            "--json-schema", schema,
            // The workflow is all it needs, so it gets no tools at all.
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
        switch engine.backend {
        case .claudeCode(let command):
            let arguments = cliArguments(request: request, workflow: workflow)
            return try await withCheckedThrowingContinuation { continuation in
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
                        continuation.resume(returning: try parseCLI(result.output, base: workflow))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        case .anthropic(let key, let model):
            var headers = ["x-api-key": key, "anthropic-version": "2026-10-21"]
            for structured in [true, false] {
                headers["anthropic-beta"] = structured && PlaybookChat.fallbackModels.contains(model) ? "server-side-fallback-2026-07-01" : nil
                var body: [String: Any] = [
                    "model": model,
                    "max_tokens": 16_000,
                    "system": instructions(workflow, asksForJSON: !structured),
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
                return parseLoose(text, base: workflow)
            }
            throw PlaybookError(message: "The Anthropic API didn't accept the request.")
        case .openAI(let url, let headers, let model):
            let messages: [[String: Any]] = [
                ["role": "system", "content": instructions(workflow, asksForJSON: true)],
                ["role": "user", "content": request],
            ]
            let (status, object) = try await PlaybookChat.post(url, headers: headers, body: ["model": model, "messages": messages])
            guard (200..<300).contains(status) else { throw PlaybookError(message: PlaybookChat.apiError(object, status: status)) }
            let message = ((object["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]) ?? [:]
            return parseLoose((message["content"] as? String) ?? "", base: workflow)
        }
    }

    // MARK: Reading the reply

    /// Claude Code's JSON result: `structured_output`, or JSON in `result` as a fallback.
    static func parseCLI(_ output: String, base: Workflow) throws -> WorkflowProposal {
        guard let data = output.data(using: .utf8),
              let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PlaybookError(message: "Claude Code's reply wasn't JSON.")
        }
        if envelope["is_error"] as? Bool == true {
            throw PlaybookError(message: (envelope["result"] as? String) ?? "Claude Code reported an error.")
        }
        if let object = envelope["structured_output"] as? [String: Any] {
            return proposal(from: object, base: base)
        }
        return parseLoose((envelope["result"] as? String) ?? "", base: base)
    }

    /// A reply that should be JSON but may come wrapped in a code fence or prose. Plain text still
    /// shows as the reply, with no change.
    static func parseLoose(_ text: String, base: Workflow) -> WorkflowProposal {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start < end,
           let data = String(trimmed[start...end]).data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["reply"] != nil || object["workflow"] != nil {
            return proposal(from: object, base: base)
        }
        return WorkflowProposal(reply: trimmed)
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
        func key(_ text: String) -> String { PlaybookLibrary.key(text) }
        for index in result.stations.indices {
            guard let before = base.station(result.stations[index].id) else { continue }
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
}
