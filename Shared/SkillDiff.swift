import Foundation

/// What changed in the Playbook's skills, for the review of waiting changes.
enum SkillDiff {
    /// One skill that was added, removed or changed.
    struct Change: Equatable, Identifiable, Sendable {
        let id: UUID
        /// In words, such as "write-spec: new text".
        let line: String
        /// What the skill's files said and say now. Both nil when they say the same.
        var before: String?
        var after: String?
    }

    /// In the order the skills are in, then the removed ones. Two that differ always give a line.
    static func changes(from old: [PlaybookSkill], to new: [PlaybookSkill]) -> [Change] {
        let known = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }), kept = Set(new.map(\.id))
        let changed = new.compactMap { skill -> Change? in
            guard let before = known[skill.id] else {
                return Change(id: skill.id, line: "Added skill \(name(skill))" + (skill.drafted ? ", a draft" : ""), before: "", after: text(of: skill))
            }
            guard before != skill else { return nil }
            let words = words(from: before, to: skill), renamed = before.name == skill.name ? nil : "Renamed skill \(name(before)) to \(name(skill))"
            var change = Change(id: skill.id, line: words.isEmpty ? renamed ?? "\(name(skill)): changed" : (renamed ?? name(skill)) + ": " + words.joined(separator: ", "))
            let (was, now) = (text(of: before), text(of: skill))
            if was != now { (change.before, change.after) = (was, now) }
            return change
        }
        return changed + old.filter { !kept.contains($0.id) }.map { Change(id: $0.id, line: "Removed skill \(name($0))", before: text(of: $0), after: "") }
    }

    private static func words(from old: PlaybookSkill, to new: PlaybookSkill) -> [String] {
        var words: [String] = []
        if old.description != new.description { words.append("new description") }
        if old.body != new.body { words.append("new text") }
        let files = Set(old.files).symmetricDifference(new.files).map(\.path)
        if !files.isEmpty { words.append("changed files " + Set(files).sorted().joined(separator: ", ")) }
        if old.reach != new.reach || (new.reach == .repos && old.repos != new.repos) {
            switch new.reach {
            case .everywhere: words.append("goes to every repo")
            case .personal: words.append("goes to personal repos only")
            case .repos: words.append(new.repos.isEmpty ? "goes to no repo" : "goes to \(new.repos.joined(separator: ", ")) only")
            }
        }
        if old.claudeOnly != new.claudeOnly { words.append(new.claudeOnly ? "for Claude Code only" : "for every tool") }
        if old.drafted != new.drafted { words.append(new.drafted ? "a draft again, so no repo gets it" : "marked as checked") }
        return words
    }

    enum LineKind: Sendable { case same, added, removed }

    struct Line: Equatable, Sendable {
        let kind: LineKind
        let text: String
    }

    /// Both texts as one, line by line. What was taken away comes before what's in its place.
    static func lines(from old: String, to new: String) -> [Line] {
        let before = old.isEmpty ? [] : old.components(separatedBy: "\n"), after = new.isEmpty ? [] : new.components(separatedBy: "\n")
        var removed = Set<Int>(), added = Set<Int>()
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var lines: [Line] = [], (a, b) = (0, 0)
        while a < before.count || b < after.count {
            if removed.contains(a) {
                lines.append(Line(kind: .removed, text: before[a]))
                a += 1
            } else if added.contains(b) {
                lines.append(Line(kind: .added, text: after[b]))
                b += 1
            } else {
                lines.append(Line(kind: .same, text: after[b]))
                (a, b) = (a + 1, b + 1)
            }
        }
        return lines
    }

    /// A run of lines to show, or one that's the same and far from any change, to fold away.
    struct Part: Equatable, Identifiable, Sendable {
        let id: Int
        var lines: [Line]
        let isHidden: Bool
    }

    /// The lines of both texts, with what's the same folded away except for three lines beside each change.
    static func parts(from old: String, to new: String) -> [Part] {
        let lines = lines(from: old, to: new), near = 3
        var shows = Array(repeating: false, count: lines.count)
        for (index, line) in lines.enumerated() where line.kind != .same {
            for at in max(0, index - near)...min(lines.count - 1, index + near) { shows[at] = true }
        }
        var parts: [Part] = []
        var start = 0
        while start < lines.count {
            let end = shows[start...].firstIndex { $0 != shows[start] } ?? lines.count
            // Folding a line or two away would save nothing.
            let isHidden = !shows[start] && end - start > 2
            if !isHidden, let last = parts.indices.last, !parts[last].isHidden { parts[last].lines += lines[start..<end] }
            else { parts.append(Part(id: start, lines: Array(lines[start..<end]), isHidden: isHidden)) }
            start = end
        }
        return parts
    }

    private static func name(_ skill: PlaybookSkill) -> String { skill.name.isEmpty ? "(no name)" : skill.name }

    /// All that a repo gets of a skill: SKILL.md, then each other file under its path.
    static func text(of skill: PlaybookSkill) -> String {
        ([skill.skillText] + skill.files.map { "--- \($0.path) ---\n\($0.text)" }).joined(separator: "\n")
    }
}
