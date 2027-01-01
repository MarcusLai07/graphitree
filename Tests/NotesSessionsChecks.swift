import Foundation

// Sessions that go on saving where they started, while the owner serves, puts back, renames, moves and
// cleans up at random. Every word they save has to be somewhere, and never with another repo's notes.
// Made-up repos and a made-up home. Called from main.swift.

func notesSessionsChecks() throws { try notesSessionsRandomChecks(seeds: 0..<100, steps: 26) }

private func notesSessionsRandomChecks(seeds: Range<UInt64>, steps: Int) throws {
    struct Session { let repo: String, folder: URL }
    let manager = FileManager.default
    var faults: [String] = [], done: [String: Int] = [:]
    for seed in seeds {
        var dice = Dice(state: seed &* 7919 &+ 5), story: [String] = [], saved = 0
        let move = try MadeUpMove(), made = move.made
        /// Where each repo is, every path one was at, those where one had notes here, and the ones it has left.
        var repos: [String: String] = [:], used: Set<String> = [], kept: Set<String> = [], left: Set<String> = []
        var sessions: [Session] = [], words: [String: String] = [:]
        func at(_ path: String) -> String { made.root + "/" + path }
        func add(_ repo: String, _ path: String) throws { try made.project(path); repos[repo] = path; used.insert(path) }
        // Two have the same name.
        try add("A", "work/shop"); try add("B", "work/menu"); try add("C", "home/shop")

        func save(_ session: Session) throws {
            saved += 1
            let word = "word\(saved)x", index = session.folder.appendingPathComponent(NotesIndex.fileName)
            words[word] = session.repo
            story.append("\(session.repo) saves \(word) in \(session.folder.path.split(separator: "/").suffix(2).joined(separator: "/"))")
            if dice.chance(15) { return try move.later((made.text(index) ?? "") + "Own words \(word).\n", index) }
            let there = ClaudeNotes.files(in: session.folder).filter(Note.isNote)
            let file = dice.chance(50) && !there.isEmpty ? dice.pick(there) : dice.pick(["deploy", "prices", "team", "Deploy", "sub/deploy"]) + ".md"
            let url = session.folder.appendingPathComponent(file), text = made.text(url)
            try move.later((text ?? "---\nname: x\ndescription: y\n---\n") + "\(word)\n", url)
            guard text == nil else { return }
            var list = NotesIndex.read(in: session.folder)
            list.add(Note.read(url, path: file))
            try move.later(list.text, index)
        }
        func leave(_ repo: String, to new: String, how: String, _ go: () throws -> Void) throws {
            let old = repos[repo]!
            if kept.contains(old) { left.insert(old) }
            try go()
            FolderScan.forgetDetectedGroups(root: made.root)
            repos[repo] = new; used.insert(new)
            story.append("\(repo) goes from \(old) to \(new) \(how)")
        }

        for _ in 0..<steps {
            move.time += 60
            let repo = dice.pick(repos.keys.sorted()), path = repos[repo]!, place = move.places.keys.sorted().randomElement(using: &dice), kind: String
            switch dice.next() % 22 {
            case 0, 1:
                kind = "start"
                sessions.append(.init(repo: repo, folder: NotesSetting.notesFolder(in: at(path)).map { URL(fileURLWithPath: $0) } ?? made.claude(FolderMoves.realPath(at(path)))))
                try save(sessions.last!)
            case 2, 3, 4, 5, 6:
                guard !sessions.isEmpty else { continue }
                kind = "save"
                try save(dice.pick(sessions))
            case 7, 8, 9:
                kind = "serve"
                let isDone = (try? move.mover.moveForServing(path)) != nil
                story.append("serve \(repo) at \(path)\(isDone ? "" : ", refused")")
            case 10:
                let rows = NotesLook.read(move.mover).rows.filter { if case .withClaude = $0.state { $0.problem == nil && $0.sources.allSatisfy(\.isHere) } else { false } }
                guard !rows.isEmpty else { continue }
                kind = "page"
                let row = dice.pick(rows)
                story.append("Move \(row.title) on the page")
                _ = try? move.mover.move(row.sources, to: NotesPage.project(of: row)!)
            case 11, 12:
                guard let place else { continue }
                kind = "put back"
                story.append("put back \(place) of \(move.places[place]!.project)")
                _ = try? move.mover.putBack(place)
            case 13, 14:
                kind = "late"
                story.append("late notes")
                let problems = move.mover.bringLateNotes().problems
                if !problems.isEmpty { faults.append("\(seed): \(problems), after \(story.joined(separator: ", "))") }
            case 15:
                guard let place else { continue }
                kind = "old copies"
                story.append("remove the old copies of \(place)")
                _ = try? move.mover.removeOldCopies(place)
            case 16, 17:
                guard let place, let note = ClaudeNotes.files(in: move.kept(place)).filter(Note.isNote).randomElement(using: &dice) else { continue }
                kind = "clean up"
                let folder = move.kept(place), history = folder.appendingPathComponent("history", isDirectory: true)
                try manager.createDirectory(at: history, withIntermediateDirectories: true)
                try manager.copyItem(at: folder.appendingPathComponent(note), to: history.appendingPathComponent("\(saved)-\(story.count).txt"))
                let isShorter = dice.chance(50)
                if isShorter { try move.later("---\nname: x\ndescription: short\n---\nShort.\n", folder.appendingPathComponent(note)) } else { try manager.removeItem(at: folder.appendingPathComponent(note)) }
                story.append("\(isShorter ? "shorten" : "retire") \(place)/\(note)")
                try move.mover.markCleaned(place)
            case 18, 19, 20:
                let main = dice.chance(60) ? ProjectPlaces.mainFolder(of: path) : dice.pick(["work", "home"]), new = main + "/" + dice.pick(["shop", "till", "store", "menu"])
                guard !manager.fileExists(atPath: at(new)), !used.contains(new) else { continue }
                try manager.createDirectory(atPath: at(main), withIntermediateDirectories: true)
                // Graphitree moves one to another folder, and Finder gives it any name.
                if (new as NSString).lastPathComponent == (path as NSString).lastPathComponent {
                    kind = "move"
                    try leave(repo, to: new, how: "in Graphitree") { _ = try FolderMoves.perform(MoveRequest(item: path, newParent: main), root: made.root, outDirectory: made.data, arrangement: nil) }
                } else {
                    kind = "rename"
                    try leave(repo, to: new, how: "in Finder") { try manager.moveItem(atPath: at(path), toPath: at(new)) }
                }
            default:
                // Where one was whose notes Graphitree had there. Of any other it can't know.
                guard let free = left.sorted().filter({ !manager.fileExists(atPath: at($0)) }).randomElement(using: &dice) else { continue }
                kind = "new repo"
                let new = "N\(repos.count)"
                try add(new, free)
                story.append("a new repo \(new) at \(free)")
            }
            done[kind, default: 0] += 1

            let notes = NotesPlaces.folder(in: made.data), now = NotesPlaces.current(in: made.data, root: made.root).places
            let all = [URL(fileURLWithPath: made.home + "/.claude/projects"), notes].flatMap { base in
                ClaudeNotes.files(in: base).map { (place: base == notes ? String($0.split(separator: "/")[0]) : nil, text: made.text(base.appendingPathComponent($0)) ?? "") }
            }
            let wrong = words.sorted { $0.key < $1.key }.compactMap { word, repo -> String? in
                let found = all.filter { $0.text.contains(word) }
                if found.isEmpty { return "\(word) of \(repo) is gone" }
                return found.compactMap(\.place).first { name in now[name].map { $0.was == nil && $0.project != repos[repo] && repos.values.contains($0.project) } ?? false }
                    .map { "\(word) of \(repo) is in \($0), which is \(now[$0]!.project)'s" }
            }
            kept.formUnion(now.values.map(\.project))
            if let first = wrong.first { faults.append("\(seed): \(first), after \(story.joined(separator: ", "))"); break }
        }
    }
    check(["start", "save", "serve", "page", "put back", "late", "old copies", "clean up", "move", "rename", "new repo"].allSatisfy { done[$0, default: 0] > 5 }, "sessions, at random: enough of everything happened: \(done.sorted { $0.key < $1.key })")
    check(faults.isEmpty, "sessions, at random: nothing saved is lost or with another repo's: \(faults.count) wrong, such as \(faults.min { $0.count < $1.count } ?? "")")
}
