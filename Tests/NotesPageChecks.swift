import Foundation

// Checks for what the Notes page lists, and its words. Called from main.swift.

func notesPageChecks() throws {
    let made = try MadeUpNotes()
    let shop = try made.project("work/shop"), till = try made.project("personal/till")
    try made.keep(["deploy.md": "On Fridays.", "stock.md": "Count twice."], for: shop)
    try FileManager.default.createDirectory(atPath: shop + "/docs", withIntermediateDirectories: true)
    try made.keep(["old.md": "Moved with it."], for: made.root + "/work/shop/docs")
    try made.keep(["fonts.md": "Use embedded ones."], for: made.home)
    try made.keep(["a.md": "One."], for: made.root)
    try made.keep(["b.md": "Two."], for: made.root + "/old/till")
    try made.keep(["c.md": "Three."], for: made.home + "/elsewhere")
    var places = NotesPlaces()
    func rows() -> [NotesRow] { NotesPage.rows(places: places, folders: made.folders(), data: made.data) }

    let before = rows()
    expectEqual(before.map(\.title), ["work/shop", "General", "old-till", "~/elsewhere"], "notes page: projects first, then general, then old places, then the ones that stay")
    expectEqual(before.map(\.count), [3, 2, 1, 1], "notes page: a project's folders count as one, and so do the general ones")
    expectEqual(before.map(\.state), [.withClaude("work/shop"), .withClaude(""), .moved(suggestion: "personal/till"), .outside], "notes page: each says where its notes are")
    check(before.allSatisfy { $0.changed != nil }, "notes page: and when they last changed")

    // One that's kept, with a note the owner hasn't seen.
    let kept = NotesPlaces.folder("till", in: made.data)
    try made.write("---\nname: rounding\ndescription: Round once\ntype: project\n---\nText", to: kept.appendingPathComponent("rounding.md"))
    try made.write("- [rounding](rounding.md) — Round once\n", to: kept.appendingPathComponent("MEMORY.md"))
    places.places["till"] = .init(project: "personal/till", cameFrom: [ClaudeNotes.folderName(for: made.root + "/old/till")], seenAt: .now.addingTimeInterval(-60))
    let after = rows()
    expectEqual(after.map(\.title), ["personal/till", "work/shop", "General", "~/elsewhere"], "notes page: notes that moved aren't listed where they came from")
    check(after[0].state == .kept("till") && after[0].count == 1 && after[0].indexLines == 1 && after[0].new == 1 && after[0].sources.isEmpty, "notes page: a kept one says how long its index is and what's new")
    check(after[0].hasOldCopies && after[0].unlisted == 0, "notes page: and that the old copies are still with Claude")
    try made.write("Text", to: kept.appendingPathComponent("unlisted.md"))
    expectEqual(rows()[0].unlisted, 1, "notes page: a note the index doesn't list is counted")
    try made.keep(["late.md": "From a folder of its own."], for: till)
    expectEqual(rows()[0].sources.map(\.notes), [["late.md"]], "notes page: notes still with Claude for a kept project can join it")
}
