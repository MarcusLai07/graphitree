import Foundation

/// One note, as Claude Code writes it: a few fields between two `---` lines, then the text. The
/// format is Claude's and can change, so only the name, the description and the kind are read, and
/// everything else stays in the file.
struct Note: Equatable, Sendable {
    var name: String
    /// What it's about, in a line.
    var about: String
    /// `project`, `feedback`, `reference` or `user`, or nothing.
    var kind: String
    var text: String
    /// The tool that saved it with `graphitree notes save`. Claude's own notes don't say.
    var savedBy: String?
    let file: URL
    let changed: Date
    /// The file from the folder the notes are in, when it's in a folder of its own there.
    var inside: String?
    /// What its line in the index leads to.
    var path: String { inside ?? file.lastPathComponent }

    /// About the owner or how they like things done, rather than about the project.
    var isAboutYou: Bool { kind == "user" || kind == "feedback" }

    /// Never fails: what can't be made sense of is still listed, by its file's name.
    static func read(_ file: URL, path: String? = nil) -> Note {
        let whole = String(decoding: FileManager.default.contents(atPath: file.path) ?? Data(), as: UTF8.self)
        let (fields, text) = parts(of: whole)
        func field(_ name: String) -> String? { fields[name].flatMap { $0.isEmpty ? nil : $0 } }
        return Note(
            name: field("name") ?? file.deletingPathExtension().lastPathComponent,
            about: field("description") ?? "",
            kind: field("type") ?? "",
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            savedBy: field("savedBy"),
            file: file,
            changed: (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date ?? .distantPast,
            inside: path
        )
    }

    /// Every note in a folder, the one that changed last first.
    static func all(in folder: URL) -> [Note] {
        ClaudeNotes.files(in: folder).filter(isNote).map { read(folder.appendingPathComponent($0), path: $0) }.sorted { ($1.changed, $0.name) < ($0.changed, $1.name) }
    }

    static func isNote(_ file: String) -> Bool { file.hasSuffix(".md") && file != NotesIndex.fileName }

    /// The fields and the text after them. An indented field, such as `type` under `metadata`, counts
    /// like any other, and the first of a name wins.
    private static func parts(of whole: String) -> (fields: [String: String], text: String) {
        let lines = whole.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        func isEdge(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces) == "---" }
        guard let first = lines.first, isEdge(first), let end = lines.dropFirst().firstIndex(where: isEdge) else { return ([:], whole) }
        var fields: [String: String] = [:], folded: String?
        for line in lines[1..<end] {
            // `description: >` goes on over the indented lines under it.
            if let name = folded {
                if line.first?.isWhitespace == true || line.isEmpty {
                    fields[name] = [fields[name] ?? "", line.trimmingCharacters(in: .whitespaces)].filter { !$0.isEmpty }.joined(separator: " ")
                    continue
                }
                folded = nil
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard fields[name] == nil else { continue }
            if [">", ">-", "|", "|-"].contains(value) {
                folded = name
            } else {
                fields[name] = unquoted(value)
            }
        }
        return (fields, lines[(end + 1)...].joined(separator: "\n"))
    }

    private static func unquoted(_ value: String) -> String {
        guard value.count > 1, let quote = value.first, quote == value.last, quote == "\"" || quote == "'" else { return value }
        let inside = String(value.dropFirst().dropLast())
        return quote == "'" ? inside.replacingOccurrences(of: "''", with: "'")
            : inside.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
    }
}

/// `MEMORY.md`: a line for each note, which Claude loads when a session starts. It can have headings
/// and lines of its own too, and those are kept as they are.
struct NotesIndex: Equatable, Sendable {
    static let fileName = "MEMORY.md"
    /// Claude loads the first 200 lines or 25 KB. This is a little before that.
    static let nearLines = 160, nearBytes = 20_000

    var lines: [String]

    init(text: String) {
        lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
    }

    static func read(in folder: URL) -> NotesIndex {
        NotesIndex(text: String(decoding: FileManager.default.contents(atPath: folder.appendingPathComponent(fileName).path) ?? Data(), as: UTF8.self))
    }

    var text: String { lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n" }
    var isNearLimit: Bool { lines.count >= Self.nearLines || text.utf8.count >= Self.nearBytes }

    /// The files the lines lead to, in order.
    var notes: [String] { lines.compactMap(Self.note) }

    /// The file a line leads to: `deploy.md` for `- [Deploy](deploy.md) — on Fridays`.
    static func note(on line: String) -> String? {
        guard line.trimmingCharacters(in: .whitespaces).first.map({ "-*".contains($0) }) == true,
              let open = line.range(of: "]("), let close = line.range(of: ")", range: open.upperBound..<line.endIndex) else { return nil }
        let file = line[open.upperBound..<close.lowerBound]
        return file.hasSuffix(".md") && !file.contains("://") ? String(file.hasPrefix("./") ? file.dropFirst(2) : file) : nil
    }

    /// Adds a line for a note that has none.
    mutating func add(_ note: Note) {
        let file = note.path
        guard !notes.contains(file) else { return }
        func plain(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        // A bracket in the name would end the link early.
        let name = plain(note.name).replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        lines.append("- [\(name)](\(file))" + (note.about.isEmpty ? "" : " — " + plain(note.about)))
    }

    mutating func remove(_ file: String) { lines.removeAll { Self.note(on: $0) == file } }

    /// Adds another index's lines, for notes that join these. `renamed` is by the name each file had.
    /// Any other line stays under its headings, because those can be what it means, and isn't added
    /// again when it's there.
    mutating func join(_ other: NotesIndex, renamed: [String: String]) {
        for part in other.parts {
            var own: [String] = [], inCode = false
            for line in other.lines[part.lines] {
                if Self.isFence(line) { inCode.toggle() }
                if !inCode, let file = Self.note(on: line) {
                    let now = renamed[file] ?? file
                    if !notes.contains(now) { lines.append(line.replacingOccurrences(of: "](\(file))", with: "](\(now))").replacingOccurrences(of: "](./\(file))", with: "](\(now))")) }
                } else {
                    own.append(line)
                }
            }
            add(own, under: part.headings)
        }
    }

    private static func isFence(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespaces).hasPrefix("```") }

    /// The lines that aren't under a heading, then each heading's, with the ones it's under itself. A
    /// title over the whole list isn't one of those. A `#` in code is no heading.
    private var parts: [(headings: [String], lines: Range<Int>)] {
        func level(_ heading: String) -> Int { heading.prefix { $0 == "#" }.count }
        var parts: [(headings: [String], lines: Range<Int>)] = [([], 0..<0)], inCode = false
        for (index, line) in lines.enumerated() {
            if Self.isFence(line) { inCode.toggle() }
            if !inCode, line.hasPrefix("#") {
                parts.append((parts.last!.headings.filter { (2..<level(line)).contains(level($0)) } + [line], index + 1..<index + 1))
            } else {
                parts[parts.count - 1].lines = parts.last!.lines.lowerBound..<index + 1
            }
        }
        return parts
    }

    private mutating func add(_ new: [String], under headings: [String]) {
        let said = new.filter { !$0.isEmpty }, parts = parts
        guard !said.isEmpty else { return }
        // Code, or a list with a line twice, only makes sense whole.
        let isWhole = said.contains(where: Self.isFence) || Set(said).count < said.count
        let whole = Array(new.drop(while: \.isEmpty).reversed().drop(while: \.isEmpty).reversed())
        if let part = parts.first(where: { $0.headings == headings }) {
            let here = Array(lines[part.lines]), isHere = here.filter { !$0.isEmpty && Self.note(on: $0) == nil }.contains(said)
            let missing = isWhole ? (isHere ? [] : whole) : said.filter { !here.contains($0) }
            lines.insert(contentsOf: missing, at: part.lines.lowerBound + (here.lastIndex { !$0.isEmpty }.map { $0 + 1 } ?? 0))
        } else {
            // After everything under the lowest of its headings that's here.
            let known = headings.indices.reversed().first { count in parts.contains { $0.headings.starts(with: headings.prefix(count)) } } ?? 0
            let end = parts.last { $0.headings.starts(with: headings.prefix(known)) }!.lines.upperBound
            lines.insert(contentsOf: (end == 0 || lines[end - 1].isEmpty ? [] : [""]) + headings.dropFirst(known) + (isWhole ? whole : said), at: end)
        }
    }
}
