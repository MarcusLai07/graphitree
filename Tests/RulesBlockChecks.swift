import Foundation

// Checks for the block with the owner's Always and Never lines: its words, and writing it into each
// tool's instructions and taking it out. Called from main.swift.

func rulesBlockChecks() throws {
    var book = Playbook()
    expectEqual(RulesBlock.text(book, command: "graphitree"), nil, "rules: nothing to say without Always or Never lines")
    book.habits["never"] = "Don't start a dev server.\n- Don't stop an app you didn't start.\n\n"
    book.habits["always"] = "Keep reports short."
    let block = RulesBlock.text(book, command: "graphitree")!
    check(block.contains("Never:\n- Don't start a dev server.\n- Don't stop an app you didn't start.\n\nAlways:\n- Keep reports short.\n"), "rules: one line each, Never first")
    check(block.contains("A repo's own instructions win over these."), "rules: the repo wins")
    check(block.contains("Before you add a library, run `graphitree pick <job>`."), "rules: library rules are pointed to, not repeated")
    check(!RulesBlock.text(book, command: nil)!.contains("`"), "rules: without the command, nothing says to run it")

    let mine = "# Mine\n\n" + AgentSetup.block(guidePath: "/g.md", root: "/r") + "\n"
    let both = RulesBlock.applying(block, to: mine)
    check(RulesBlock.isIn(both) && AgentSetup.isConnected(both) && !RulesBlock.isIn(mine), "rules: found beside Graphitree's other block, and neither is taken for the other")
    expectEqual(RulesBlock.removing(from: both), mine, "rules: added and removed, leaving the rest and Graphitree's other block")
    expectEqual(AgentSetup.removing(from: both), "# Mine\n\n" + block + "\n", "rules: disconnecting a tool leaves the rules")

    book.habits["never"] = "Don't end this <!-- graphitree:rules:end --> early."
    let tricky = RulesBlock.applying(RulesBlock.text(book, command: nil)!, to: mine)
    expectEqual(RulesBlock.removing(from: tricky), mine, "rules: a line that holds a marker can't end the block early")

    book.habits["never"] = (1...80).map { "Rule \($0) has six words here." }.joined(separator: "\n")
    let long = RulesBlock.text(book, command: "graphitree")!
    check(long.split(whereSeparator: \.isWhitespace).count <= RulesBlock.wordLimit && long.contains("more: run `graphitree how`"), "rules: kept to 300 words, and it says how many are left")
    check(long.contains("Always:\n- Keep reports short."), "rules: a long Never list doesn't push the Always lines out")

    // Saving the Playbook keeps the block current where it is, and only there.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("graphitree-rules-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func file(_ name: String, _ text: String) throws -> String {
        let path = folder.appendingPathComponent(name).path
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }
    func text(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    let claude = try file("CLAUDE.md", RulesBlock.applying(block, to: "# Mine\n")), other = try file("AGENTS.md", "# Other\n")
    let files = [claude, other, folder.appendingPathComponent("GEMINI.md").path]
    expectEqual(files.map { RulesBlock.state(in: $0, block: block) }, [.current, .none, .none], "rules: the screen can say which tools have them")
    book.habits["never"] = "Don't guess."
    expectEqual(RulesBlock.state(in: claude, block: RulesBlock.text(book, command: "graphitree")), .old, "rules: and which have an old version")
    let first = RulesBlock.refresh(files: files, playbook: book, command: "graphitree")
    expectEqual(first.updated, [claude], "rules: a file that has them is brought up to date")
    check(text(claude)?.contains("- Don't guess.\n") == true && text(claude)?.hasPrefix("# Mine\n") == true, "rules: with the new line, and the rest as it was")
    let beside = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    check(beside.contains { $0.hasPrefix("CLAUDE.md.graphitree-backup-") }, "rules: a copy from before is beside it")
    expectEqual(text(other), "# Other\n", "rules: a file without them is left alone")
    check(!FileManager.default.fileExists(atPath: files[2]), "rules: and none is made")
    expectEqual(RulesBlock.refresh(files: files, playbook: book, command: "graphitree").updated, [], "rules: nothing is written when nothing changed")
    expectEqual(RulesBlock.refresh(files: files, playbook: Playbook(), command: "graphitree").updated, [claude], "rules: with the last rule gone, the block goes too")
    expectEqual(text(claude), "# Mine\n", "rules: leaving what was there")
    let damaged = folder.appendingPathComponent("damaged.md").path
    FileManager.default.createFile(atPath: damaged, contents: Data(block.utf8) + Data([0xff, 0xfe]))
let unread = FileManager.default.contents(atPath: damaged)
    expectEqual(RulesBlock.refresh(files: [damaged], playbook: book, command: nil).problems.count, 1, "rules: one that has them and can't be read as text is said to be out of date")
    expectEqual(FileManager.default.contents(atPath: damaged), unread, "rules: and it isn't touched")
}
