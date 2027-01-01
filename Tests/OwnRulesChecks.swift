import Foundation

// Checks for your own rules: moving what's yours in `.claude/CLAUDE.md` into Graphitree, and putting it
// back. Everything is in a made-up home. Called from main.swift.

/// A made-up home with a `.claude/CLAUDE.md`, and a mover whose Trash is a folder to look in.
private final class MadeUpRules {
    let made: MadeUpNotes
    let bin: URL
    private let manager = FileManager.default

    init() throws {
        made = try MadeUpNotes()
        bin = made.base.appendingPathComponent("trash", isDirectory: true)
        try manager.createDirectory(at: bin, withIntermediateDirectories: true)
    }

    var data: URL { made.data }
    var claude: URL { URL(fileURLWithPath: made.home + "/.claude/CLAUDE.md") }
    var me: URL { OwnRules.url(made.data) }
    var pointer: String { OwnRules.pointer(to: made.data) }

    var mover: NotesMover { mover(for: made.data) }

    func mover(for data: URL) -> NotesMover {
        let bin = bin
        return NotesMover(data: data, root: made.root, home: made.home, copies: made.copies, locks: made.base.appendingPathComponent("locks"), trash: {
            try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent(UUID().uuidString + "-" + $0.lastPathComponent))
        }, now: { Date(timeIntervalSince1970: 1_800_000_000) })
    }

    func write(_ text: String, to url: URL? = nil) throws { try made.write(text, to: url ?? claude) }
    func text(_ url: URL? = nil) -> String? { made.text(url ?? claude) }
    func state() throws -> OwnRules.State { try OwnRules.state(data: made.data, home: made.home) }
    var trashed: [String] { ((try? manager.contentsOfDirectory(atPath: bin.path)) ?? []).map { String($0.dropFirst(37)) }.sorted() }
    /// Every file in the home folder and Graphitree's, to tell whether anything changed.
    var files: [String: String] { everything(in: made.base.appendingPathComponent("home")) }
}

private let block = "<!-- graphitree:rules:start -->\n## How I work\n\nNever:\n- Open a window\n<!-- graphitree:rules:end -->"
private let knows = "<!-- graphitree:knowledge-base:start -->\n## Code knowledge base\nRead the guide.\n<!-- graphitree:knowledge-base:end -->"
private let mine = "# Mine\n\nKeep reports short.\n"

func ownRulesChecks() throws {
    let rules = try MadeUpRules()
    let whole = mine + "\n" + block + "\n"
    try check(rules.state() == OwnRules.State.none, "rules: with no file there are none")
    try rules.mover.moveOwnRules()
    check(rules.text() == nil && rules.text(rules.me) == nil, "rules: and Move makes nothing")

    // MARK: Moving, and back

    try rules.write(whole)
    expectEqual(try rules.state(), .withClaude(lines: 2), "rules: yours are counted, and Graphitree's aren't")
    try rules.mover.moveOwnRules()
    expectEqual(rules.text(rules.me), mine, "rules: yours are in Graphitree, word for word")
    expectEqual(rules.text(), rules.pointer + "\n\n" + block + "\n", "rules: one line stays, and Graphitree's own block")
    expectEqual(try rules.state(), .kept(more: 0), "rules: and they're said to be kept")
    check(rules.pointer == "@" + rules.me.path, "rules: the line is the file's full path")
    expectEqual(rules.text(URL(fileURLWithPath: rules.claude.path + ".graphitree-backup-" + ISO8601DateFormatter.string(from: Date(timeIntervalSince1970: 1_800_000_000), timeZone: .current, formatOptions: [.withFullDate]))), whole, "rules: the file as it was is copied aside")
    check(FileManager.default.fileExists(atPath: NotesPlaces.url(rules.data).path), "rules: and Graphitree says it has no notes, so a backup of the rules alone works")
    let after = rules.files
    try rules.mover.moveOwnRules()
    expectEqual(rules.text(rules.me), mine, "rules: a second time changes nothing")
    expectEqual(rules.files, after, "rules: nothing at all")
    try rules.mover.putBackOwnRules()
    expectEqual(rules.text(), whole, "rules: Put Back leaves the file as it was")
    check(rules.text(rules.me) == nil && rules.trashed.contains("me.md"), "rules: and theirs goes to the Trash")
    check(!FileManager.default.fileExists(atPath: OwnRules.folder(rules.data).path), "rules: with the emptied folder, because one without your rules in it means they're lost")
    try rules.mover.putBackOwnRules()
    expectEqual(rules.text(), whole, "rules: Put Back twice changes nothing")

    // MARK: Both of Graphitree's blocks, before, between and after

    for layout in [block + "\n\n" + knows + "\n\n" + mine, block + "\n\n" + mine + "\n" + knows + "\n", "Top.\n\n" + block + "\n\nMiddle.\n\n" + knows + "\n\nEnd."] {
        try rules.write(layout)
        try rules.mover.moveOwnRules()
        let left = rules.text() ?? ""
        check(left.contains(rules.pointer) && left.contains(block) && left.contains(knows) && !left.contains("Keep reports") && !left.contains("Middle."), "rules: yours leave from wherever they are: \(left)")
        try rules.mover.putBackOwnRules()
        expectEqual(rules.text(), layout, "rules: and go back to where they were")
    }

    // Graphitree's block changes meanwhile, as when the Playbook does.
    try rules.write(whole)
    try rules.mover.moveOwnRules()
    let newer = block.replacingOccurrences(of: "Open a window", with: "Push to main")
    try rules.write(RulesBlock.applying(newer, to: rules.text()!))
    try rules.mover.putBackOwnRules()
    expectEqual(rules.text(), mine + "\n" + newer + "\n", "rules: a block that changed meanwhile stays as it is now")

    // One is added that wasn't there.
    try rules.write(mine)
    try rules.mover.moveOwnRules()
    try rules.write(RulesBlock.applying(block, to: rules.text()!))
    try rules.mover.putBackOwnRules()
    expectEqual(rules.text(), whole, "rules: one added meanwhile stays, after yours")

    // MARK: What's added beside the line, and what's changed in Graphitree

    try rules.write(whole)
    try rules.mover.moveOwnRules()
    try rules.write(rules.pointer + "\nAsk first.\n\n" + block + "\n")
    expectEqual(try rules.state(), .kept(more: 1), "rules: a line written under the pointer is noticed")
    try rules.mover.moveOwnRules()
    expectEqual(rules.text(rules.me), mine + "\nAsk first.\n", "rules: and moving adds it to the end")
    expectEqual(rules.text(), rules.pointer + "\n\n" + block + "\n", "rules: with the one line left")
    try rules.mover.putBackOwnRules()
    expectEqual(rules.text(), mine + "\nAsk first.\n\n" + block + "\n", "rules: and both go back")

    try rules.write(whole)
    try rules.mover.moveOwnRules()
    try rules.write(rules.pointer + "\n\n" + block + "\n\nAfter the block.\n")
    try rules.mover.putBackOwnRules()
    expectEqual(rules.text(), mine + "\n" + block + "\n\nAfter the block.\n", "rules: what was added elsewhere stays too")

    try rules.write(whole)
    try rules.mover.moveOwnRules()
    try rules.write("Changed in Graphitree.\n", to: rules.me)
    try rules.mover.putBackOwnRules()
    expectEqual(rules.text(), "Changed in Graphitree.\n\n" + block + "\n", "rules: what you changed in Graphitree is what comes back")

    // The line is taken out by hand: that's as after a restore.
    try rules.write(whole)
    try rules.mover.moveOwnRules()
    try rules.write("Other words.\n")
    expectEqual(try rules.state(), .notTold(beside: 1), "rules: with no line to them, Claude isn't told")
    try rules.mover.moveOwnRules()
    expectEqual(rules.text(rules.me), mine + "\nOther words.\n", "rules: moving keeps both")
    expectEqual(rules.text(), rules.pointer + "\n", "rules: and adds the line")
    try rules.mover.putBackOwnRules()
    expectEqual(rules.text(), mine + "\nOther words.\n", "rules: all of it comes back")
    try rules.write(mine, to: rules.me)
    try rules.write(block + "\n")
    try rules.mover.putBackOwnRules()
    expectEqual(rules.text(), block + "\n\n" + mine, "rules: Put Back without a line adds them at the end")
    try rules.write(mine, to: rules.me)
    try FileManager.default.removeItem(at: rules.claude)
    try rules.mover.moveOwnRules()
    expectEqual(rules.text(), rules.pointer + "\n", "rules: with no file at all, the line makes one")

    // MARK: What the page says

    try FileManager.default.removeItem(at: rules.me)
    try rules.write(whole)
    expectEqual(NotesLook.read(rules.mover).ownRules, .withClaude(lines: 2), "rules: the Notes page reads them")
    let states: [OwnRules.State] = [.none, .withClaude(lines: 1), .kept(more: 0), .kept(more: 2), .notTold(beside: 0), .leadsNowhere("/a/graphitree-data/rules/me.md", isHere: true), .leadsNowhere("/a/graphitree-data/rules/me.md", isHere: false), .elsewhere("/a/graphitree-data/rules/me.md")]
    check(Set(states.map(\.sentence)).count == states.count, "rules: each state has its own sentence")
    expectEqual(states.map { "\($0.canMove) \($0.canPutBack)" }, ["false false", "true false", "false true", "true true", "true true", "true false", "false false", "false false"], "rules: and its buttons, and none that can only fail")
    expectEqual(states.map { $0.warning != nil }, [false, false, false, false, true, true, true, false], "rules: ones that Claude doesn't read are said at the top")
    check(states[6].sentence.contains("Get the file back") && !states[5].sentence.contains("Get the file back"), "rules: with what to do where no button can help")
    expectEqual(states.filter(\.canMove).map { $0.askMove.contains("A backup that has General ticked takes") }, [true, true, true, false], "rules: the question says that a backup takes along what joins them")
    check(states[7].sentence.contains("/a/graphitree-data") && !states[7].sentence.contains("me.md"), "rules: kept in another folder, it says which")

    check(OwnRules.State.notTold(beside: 2).warning == nil && OwnRules.State.notTold(beside: 2).sentence.contains("2 lines"), "rules: with some still in Claude's file it reads those, so the top says nothing and the row does")

    try ownRulesTwiceChecks()
    try ownRulesImportChecks()
    try ownRulesPlaceChecks()
    try ownRulesFailureChecks()
    try ownRulesRandomChecks()
}

/// `@` lines resolve from the file they're in, so ones that name a file beside `CLAUDE.md` have to say so.
private func ownRulesImportChecks() throws {
    let rules = try MadeUpRules()
    try rules.write("Tools.", to: URL(fileURLWithPath: rules.made.home + "/.claude/tools.md"))
    try rules.write("More.", to: URL(fileURLWithPath: rules.made.home + "/.claude/more rules/a.md"))
    let text = "@tools.md\nAsk @someone, and see @./tools.md.\n@more\\ rules/a.md\n@missing.md and @~/elsewhere.md and @/etc/hosts\n`@tools.md`\n```\n@tools.md\n```\n"
    try rules.write(text)
    try rules.mover.moveOwnRules()
    expectEqual(rules.text(rules.me), "@~/.claude/tools.md\nAsk @someone, and see @~/.claude/tools.md.\n@~/.claude/more\\ rules/a.md\n@missing.md and @~/elsewhere.md and @/etc/hosts\n`@tools.md`\n```\n@tools.md\n```\n",
                "rules: a line that names a file beside CLAUDE.md still finds it, and no other line changes")
    try rules.mover.putBackOwnRules()
    expectEqual(rules.text(), text, "rules: and they're as they were once back")
}

private func ownRulesPlaceChecks() throws {
    // A space in Graphitree's folder.
    let rules = try MadeUpRules()
    let spaced = try DataFolder.create(in: rules.made.base.appendingPathComponent("home/My Code", isDirectory: true))
    check(OwnRules.pointer(to: spaced).contains("My\\ Code/graphitree-data/rules/me.md"), "rules: a space is written with a backslash before it: \(OwnRules.pointer(to: spaced))")
    try rules.write(mine)
    try rules.mover(for: spaced).moveOwnRules()
    expectEqual(try OwnRules.state(data: spaced, home: rules.made.home), .kept(more: 0), "rules: and the line is known again")

    // Kept in another folder than the one that's open.
    let before = rules.files
    expectEqual(try rules.state(), .elsewhere(OwnRules.url(spaced).path), "rules: kept in another folder, it says where")
    check((try? rules.mover.moveOwnRules()) == nil && (try? rules.mover.putBackOwnRules()) == nil, "rules: and nothing is moved from here")
    expectEqual(rules.files, before, "rules: not a file changed")

    // That folder's file goes, and it's in the open one instead, as after Graphitree's folder moved.
    try FileManager.default.removeItem(at: OwnRules.url(spaced))
    expectEqual(try rules.state(), .leadsNowhere(OwnRules.url(spaced).path, isHere: false), "rules: a line to a file that's gone is noticed")
    check((try? rules.mover.moveOwnRules()) == nil, "rules: with nothing to point it at, it's left alone")
    expectEqual(rules.text(), OwnRules.pointer(to: spaced) + "\n", "rules: as it was")
    try rules.write(mine, to: rules.me)
    try rules.mover.moveOwnRules()
    expectEqual(rules.text(), rules.pointer + "\n", "rules: once they're in the open folder, Move corrects the line")
    expectEqual(rules.text(rules.me), mine, "rules: and the file is as it was")

    // The whole folder moves with its record.
    let moved = try MadeUpRules()
    let old = try DataFolder.create(in: moved.made.base.appendingPathComponent("home/Old", isDirectory: true))
    let layout = "Top.\n\n" + block + "\n\nEnd.\n"
    try moved.write(layout)
    try moved.mover(for: old).moveOwnRules()
    try FileManager.default.moveItem(at: OwnRules.folder(old), to: OwnRules.folder(moved.data))
    try moved.mover.moveOwnRules()
    try moved.mover.putBackOwnRules()
    expectEqual(moved.text(), layout, "rules: after the folder moved, they still go back where they were")
}

/// After a restore, the text can be in both places. One that has all of the other is kept, once.
private func ownRulesTwiceChecks() throws {
    let more = mine + "\nNew here.\n"
    for (what, claude, me, moved, back) in [("the same", mine, mine, mine, mine), ("more with Claude", more, mine, more, more), ("more in Graphitree", mine, more, more, more), ("other words", "Keep reports shorter.\n", mine, mine + "\nKeep reports shorter.\n", nil)] as [(String, String, String, String, String?)] {
        let rules = try MadeUpRules()
        try rules.write(claude)
        try rules.write(me, to: rules.me)
        try rules.mover.moveOwnRules()
        expectEqual(rules.text(rules.me), moved, "twice, \(what): Move keeps each line once")
        expectEqual(rules.text(), rules.pointer + "\n", "twice, \(what): and leaves the line")
        try rules.write(claude)
        try rules.write(me, to: rules.me)
        try rules.mover.putBackOwnRules()
        if let back { expectEqual(rules.text(), back, "twice, \(what): Put Back too") } else { check(rules.text()?.contains(claude) == true && rules.text()?.contains(me) == true, "twice, \(what): Put Back keeps both") }
    }
    let rules = try MadeUpRules()
    try rules.write("Use tabs.\n", to: rules.claude.deletingLastPathComponent().appendingPathComponent("tools.md"))
    try rules.write("Short.\n@tools.md\n")
    try rules.write("Short.\n@~/.claude/tools.md\n", to: rules.me)
    try rules.mover.moveOwnRules()
    expectEqual(rules.text(rules.me), "Short.\n@~/.claude/tools.md\n", "twice: a file named from another folder is the same one")

    // A file of yours beside them that they may name.
    let tools = OwnRules.folder(rules.data).appendingPathComponent("extra.md")
    try rules.write("Extra.\n", to: tools)
    try rules.write("x", to: OwnRules.folder(rules.data).appendingPathComponent(".DS_Store"))
    let before = rules.files
    do { try rules.mover.putBackOwnRules(); check(false, "beside: Put Back stops while another file is there") } catch {
        check(error.localizedDescription.contains("extra.md") && !error.localizedDescription.contains("DS_Store") && !error.localizedDescription.contains("moved.json"), "beside: Put Back stops while another file is there, and names it: \(error.localizedDescription)")
    }
    expectEqual(rules.files, before, "beside: with nothing changed")
    expectEqual(rules.mover.putBackEverything(), [], "beside: uninstalling puts them back all the same")
    check(rules.text()?.hasPrefix("Short.") == true && rules.text(tools) == "Extra.\n", "beside: and the file stays")

    // The next quiet backup has to see that they went, whatever was saved after them.
    let quiet = try MadeUpRules()
    try quiet.write(mine)
    try quiet.mover.moveOwnRules()
    try GraphPlans.save([GraphPlan(id: "one", name: "One", areaIDs: [], backup: BackupPlan(destination: .local, notesFrom: [NotesBackup.general]), isHome: true)], to: quiet.data)
    let last = QuietBackups.lastSaved(in: quiet.data)
    Thread.sleep(forTimeInterval: 0.02)
    try quiet.mover.putBackOwnRules()
    check(QuietBackups.lastSaved(in: quiet.data) > last, "quiet: Put Back makes the next backup due")

    // OpenCode reads Claude's file while it has none of its own.
    expectEqual(OwnRules.toKnow(home: quiet.made.home), nil, "OpenCode: with none there's nothing to know")
    let config = URL(fileURLWithPath: quiet.made.home + "/.config/opencode")
    try quiet.write("{}", to: config.appendingPathComponent("opencode.json"))
    check(OwnRules.toKnow(home: quiet.made.home)?.contains("OpenCode") == true, "OpenCode: the question says that it reads this file too")
    try quiet.write("Mine.", to: config.appendingPathComponent("AGENTS.md"))
    expectEqual(OwnRules.toKnow(home: quiet.made.home), nil, "OpenCode: not with rules of its own")

    // An empty folder of notes, as one that failed the first time left, isn't lost notes.
    let left = try MadeUpRules()
    try FileManager.default.createDirectory(at: NotesPlaces.folder(in: left.data), withIntermediateDirectories: true)
    try left.write(mine)
    try left.mover.moveOwnRules()
    check(NotesPlaces.isThere(in: left.data), "rules: an empty notes folder doesn't keep a backup of them from working")
}

private func ownRulesFailureChecks() throws {
    let rules = try MadeUpRules(), manager = FileManager.default
    func fails(_ what: String) {
        let before = rules.files
        check((try? rules.mover.moveOwnRules()) == nil, "rules: \(what) stops the move")
        expectEqual(rules.files, before, "rules: \(what) leaves every file as it was")
    }
    try rules.write(mine)
    let elsewhere = rules.made.base.appendingPathComponent("home/dotfiles", isDirectory: true)
    try manager.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try manager.createSymbolicLink(at: OwnRules.folder(rules.data), withDestinationURL: elsewhere)
    fails("a rules folder that's a link")
    try manager.removeItem(at: OwnRules.folder(rules.data))
    try Data([0xff, 0xfe, 0x00]).write(to: rules.claude)
    fails("a CLAUDE.md that isn't text")
    check((try? rules.state()) == nil, "rules: and its state can't be told")

    // The last step fails: CLAUDE.md can't be written.
    try rules.write(mine)
    try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: rules.claude.deletingLastPathComponent().path)
    fails("a CLAUDE.md that can't be written")
    try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rules.claude.deletingLastPathComponent().path)

    // A link into a folder of dotfiles stays a link.
    let real = elsewhere.appendingPathComponent("CLAUDE.md")
    try manager.removeItem(at: rules.claude)
    try rules.write(mine, to: real)
    try manager.createSymbolicLink(at: rules.claude, withDestinationURL: real)
    try rules.mover.moveOwnRules()
    check((try? manager.destinationOfSymbolicLink(atPath: rules.claude.path)) != nil && rules.text(real) == rules.pointer + "\n", "rules: a CLAUDE.md that's a link stays one, and the file it leads to is changed")
    try rules.mover.putBackOwnRules()
    check((try? manager.destinationOfSymbolicLink(atPath: rules.claude.path)) != nil && rules.text(real) == mine, "rules: and back")

    // With that folder in git, another Mac that uses it would get the line and not your rules.
    expectEqual(OwnRules.toKnow(home: rules.made.home), nil, "rules: a folder of dotfiles that isn't in git has nothing to say")
    try rules.write("Use tabs.\n", to: elsewhere.appendingPathComponent("tools.md"))
    try rules.write(mine + "\n@tools.md\n", to: real)
    try rules.made.git(elsewhere.path, "init", "-q", "-b", "main")
    expectEqual(OwnRules.toKnow(home: rules.made.home), nil, "rules: nor one where git doesn't have the file")
    try rules.made.git(elsewhere.path, "add", "CLAUDE.md")
    let said = OwnRules.toKnow(home: rules.made.home)
    check(said?.contains("dotfiles") == true && said?.contains("another Mac") == true, "rules: one that git has is said before the move: \(said ?? "nothing")")
    expectEqual(NotesLook.read(rules.mover).rulesToKnow, said, "rules: on the page")
    try rules.mover.moveOwnRules()
    check(rules.text(rules.me)?.contains("@" + FolderMoves.realPath(elsewhere.path) + "/tools.md") == true, "rules: an import beside the real file still leads there: \(rules.text(rules.me) ?? "")")
    try rules.mover.putBackOwnRules()
    expectEqual(rules.text(real), mine + "\n@tools.md\n", "rules: and it's back as it was")
    try rules.write(mine, to: real)

    // Uninstalling.
    try rules.mover.moveOwnRules()
    check(OwnRules.isToPutBack(data: rules.data, home: rules.made.home), "rules: an uninstall has them to put back")
    expectEqual(rules.mover.putBackEverything(), [], "rules: and does")
    check(rules.text() == mine && !OwnRules.isToPutBack(data: rules.data, home: rules.made.home), "rules: then there's nothing to put back")
    try rules.write(mine, to: rules.me)
    check(!OwnRules.isToPutBack(data: rules.data, home: rules.made.home), "rules: ones Claude was never told of stay in Graphitree")
}

/// Whatever the file looks like, moving and putting back gives the same file.
private func ownRulesRandomChecks() throws {
    let rules = try MadeUpRules()
    try rules.write("Tools.", to: URL(fileURLWithPath: rules.made.home + "/.claude/tools.md"))
    let pieces = ["# Heading", "Keep it short.", "- a list", "  indented", "@tools.md", "@someone", "", "", "   ", "```", "tab\there", "Trailing.  "]
    var dice = Dice(state: 20_261_230), faults: [String] = [], moved = 0
    for number in 0..<400 {
        func words() -> String { (0..<Int.random(in: 0...6, using: &dice)).map { _ in pieces.randomElement(using: &dice)! }.joined(separator: "\n") }
        var parts = [words()]
        for one in [block, knows].shuffled(using: &dice) where dice.chance(60) { parts += [one, words()] }
        var text = parts.joined(separator: ["\n", "\n\n", ""].randomElement(using: &dice)!)
        if dice.chance(60), !text.hasSuffix("\n") { text += "\n" }
        if dice.chance(20) { text = text.replacingOccurrences(of: "\n", with: "\r\n") }
        try rules.write(text)
        do {
            let state = try rules.state()
            try rules.mover.moveOwnRules()
            if case .withClaude = state {
                moved += 1
                if try rules.state() != .kept(more: 0) { faults.append("\(number): not kept: \(text.debugDescription)") }
            }
            try rules.mover.putBackOwnRules()
        } catch { faults.append("\(number): \(error.localizedDescription)") }
        if rules.text() != text { faults.append("\(number): \(text.debugDescription) came back as \((rules.text() ?? "nothing").debugDescription)") }
        try? FileManager.default.removeItem(at: rules.me)
    }
    check(faults.isEmpty, "rules: 400 made-up files are the same after Move and Put Back: \(faults.prefix(3))")
    check(moved > 250, "rules: and most had something to move: \(moved)")
}
