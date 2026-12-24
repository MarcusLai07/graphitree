import Foundation

/// The owner's Always and Never lines, in a block of their own in each AI tool's instructions. Those
/// are the only text a tool loads without being asked. It's apart from Graphitree's pointer to the
/// guide (`AgentSetup`), so a tool can have either without the other.
enum RulesBlock {
    static let startMarker = "<!-- graphitree:rules:start -->"
    static let endMarker = "<!-- graphitree:rules:end -->"
    /// Every session loads it, so it stays short.
    static let wordLimit = 300
    private static let marked = MarkedBlock(markers: [(startMarker, endMarker)])

    /// The block, or nil when there's nothing to say. `command` runs Graphitree from a shell.
    /// `usesNotes` is for a tool that has to be told about the notes. Claude Code loads them by itself.
    static func text(_ playbook: Playbook, command: String?, usesNotes: Bool = false) -> String? {
        let (never, always) = (lines("never", in: playbook), lines("always", in: playbook)), notes = usesNotes ? command : nil
        guard !never.isEmpty || !always.isEmpty || notes != nil else { return nil }
        let fitting = fitting(never: never, always: always, command: command, notes: notes)
        return block(never: fitting.never, always: fitting.always, left: never.count + always.count - fitting.never.count - fitting.always.count, command: command, notes: notes)
    }

    /// The block for each tool's file, less the ones with nothing to say. Once some notes are kept in
    /// Graphitree, every tool but Claude Code is told about them. Two tools can share one file through a link.
    static func texts(for files: [String], _ playbook: Playbook, command: String?, hasNotes: Bool, home: String) -> [String: String] {
        let claude = AICatalog.codingTools.first { $0.id == "claude-code" }?.instructionsFile(home: home)
        let told = Set(files.filter { $0 != claude }.map(FolderMoves.realPath))
        return Dictionary(files.compactMap { file in
            text(playbook, command: command, usesNotes: hasNotes && told.contains(FolderMoves.realPath(file))).map { (file, $0) }
        }) { first, _ in first }
    }

    private static func block(never: [String], always: [String], left: Int, command: String?, notes: String?) -> String {
        let hasRules = !never.isEmpty || !always.isEmpty
        var parts = ["## How I work" + (hasRules ? "\nFrom my Playbook in Graphitree. A repo's own instructions win over these." : "")]
        func add(_ title: String, _ lines: [String]) {
            if !lines.isEmpty { parts.append(title + ":\n" + lines.map { "- " + $0 }.joined(separator: "\n")) }
        }
        add("Never", never)
        add("Always", always)
        if left > 0 { parts.append("\(left) more: " + (command.map { "run `\($0) how`." } ?? "they're in the Playbook.")) }
        if let command { parts.append("Before you add a library, run `\(command) pick <job>`.") }
        if let notes {
            parts.append("When you start in a repo, run `\(notes) notes` and open what fits the task.\nWhen you learn something the code doesn't show, or I correct you, save it with `\(notes) notes save`.")
        }
        return startMarker + "\n" + parts.joined(separator: "\n\n") + "\n" + endMarker
    }

    /// The first of each that fit, taken in turns so that a long list doesn't push the other one out.
    private static func fitting(never: [String], always: [String], command: String?, notes: String?) -> (never: [String], always: [String]) {
        func words(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }
        // What's left once everything around the lines is there, with a dash before each line.
        var room = wordLimit - words(block(never: ["x"], always: ["x"], left: 1, command: command, notes: notes)) + 4
        func takes(_ line: String) -> Bool {
            guard room >= words(line) + 1 else { return false }
            room -= words(line) + 1
            return true
        }
        var counts = (never: 0, always: 0), isOpen = (never: true, always: true)
        while isOpen.never || isOpen.always {
            isOpen.always = isOpen.always && counts.always < always.count && takes(always[counts.always])
            if isOpen.always { counts.always += 1 }
            isOpen.never = isOpen.never && counts.never < never.count && takes(never[counts.never])
            if isOpen.never { counts.never += 1 }
        }
        return (Array(never.prefix(counts.never)), Array(always.prefix(counts.always)))
    }

    /// A part of How You Work as one rule on each line.
    private static func lines(_ part: String, in playbook: Playbook) -> [String] {
        (playbook.habits[part] ?? "").split(whereSeparator: \.isNewline).map { line in
            // A marker in a rule would end the block early, or start another.
            var line = line.replacingOccurrences(of: "<!--", with: "").replacingOccurrences(of: "-->", with: "").trimmingCharacters(in: .whitespaces)
            for bullet in ["- ", "* ", "• "] where line.hasPrefix(bullet) { line = String(line.dropFirst(bullet.count)).trimmingCharacters(in: .whitespaces) }
            return line
        }.filter { !$0.isEmpty }
    }

    // MARK: In a tool's instructions

    static func isIn(_ text: String) -> Bool { !marked.ranges(in: text).isEmpty }

    static func applying(_ block: String, to text: String) -> String { marked.applying(block, to: text) }

    static func removing(from text: String) -> String { marked.removing(from: text) }

    enum State { case none, current, old }

    /// Whether a tool's instructions have the block, and whether it still says what the Playbook does.
    static func state(in file: String, block: String?) -> State {
        guard let text = try? AgentSetup.text(at: file), let there = marked.existing(in: text) else { return .none }
        return there == block ? .current : .old
    }

    /// Brings the block up to date in the files that have it, by what each should have. Nothing is
    /// added to the others.
    static func refresh(files: [String], block: (String) -> String?) -> (updated: [String], problems: [String]) {
        var updated: [String] = [], problems: [String] = []
        for file in files {
            guard let data = FileManager.default.contents(atPath: file), data.range(of: Data(startMarker.utf8)) != nil else { continue }
            do {
                let old = try AgentSetup.text(at: file) ?? ""
                guard isIn(old) else { continue }
                let new = block(file).map { applying($0, to: old) } ?? removing(from: old)
                guard new != old else { continue }
                try AgentSetup.backUp(file)
                try AgentSetup.write(new, to: file)
                updated.append(file)
            } catch {
                problems.append("Your rules in \(AgentGuide.abbreviate(file)) are out of date: \(error.localizedDescription)")
            }
        }
        return (updated, problems)
    }
}
