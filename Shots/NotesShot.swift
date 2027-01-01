import SwiftUI

// The Notes page with made-up notes. No file is read: `shop`, `till` and `menu` only exist here.

/// `notes`, with `-notesState full|empty|problem`, and `-notesRules kept|added|notTold|nowhere|elsewhere`
/// for your own rules. The view's own launch options pick what's open.
@MainActor
func notesShot() -> some View {
    let now = Date.now
    func ago(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }
    func waiting(_ count: Int, isHere: Bool = true) -> [ClaudeNotes.Folder] {
        [ClaudeNotes.Folder(name: "-made-up", folder: URL(fileURLWithPath: "/made/up"), place: .general, isHere: isHere, path: "work-old-shop", files: (1...count).map { "\($0).md" })]
    }
    func row(_ title: String, _ state: NotesRow.State, _ count: Int, _ days: Double, sources: Int = 0) -> NotesRow {
        NotesRow(id: title, title: title, state: state, count: count, changed: ago(days), sources: sources > 0 ? waiting(sources) : [])
    }
    func note(_ name: String, _ about: String, _ kind: String = "project", savedBy: String? = nil) -> Note {
        Note(name: name, about: about, kind: kind, text: "", savedBy: savedBy, file: URL(fileURLWithPath: "/made/up/\(name).md"), changed: now)
    }

    var shop = row("work/shop", .kept("shop"), 44, 0)
    (shop.indexLines, shop.new, shop.hasOldCopies) = (51, 1, true)
    (shop.due, shop.canCleanUp) = (.changed(23, isFirst: false), true)
    var rows = [
        row("work/menu", .withClaude("work/menu"), 43, 3, sources: 43),
        shop,
        row("personal/till", .kept("till"), 12, 1),
        row("General", .withClaude(""), 47, 9, sources: 47),
        row("work/stock", .unclaimed("stock", suggestion: "personal/stock"), 6, 2),
        row("work-old-shop", .moved(suggestion: "work/shop"), 5, 40, sources: 5),
        row("menubar", .moved(suggestion: ""), 14, 400, sources: 14),
        row("~/Downloads/try-out", .outside, 2, 60, sources: 2),
        row("work", .outside, 1, 90, sources: 1),
    ]
    rows[rows.count - 5].holders = ["personal/stock"]
    let notes = [
        note("invoice-rounding", "Round once, on the total, never on each line.", savedBy: "Codex"),
        note("explain-in-plain-words", "Explain changes in plain words, with what you didn't check.", "feedback"),
        note("stale-pwa-bundle-crash", "Mobile crashes after a deploy: the service worker keeps the old bundle, so bump its cache name with every release and reload once."),
        note("ask-before-migrations", "Ask before running a database migration.", "feedback"),
        note("test-database", "The checks start their own database on port 54330.", "reference"),
    ]
    var status = NotesView.Status(
        rows: [], notes: { $0 == "shop" ? notes : [] }, projects: ["personal/stock", "personal/till", "work/menu", "work/shop"], brokenLines: [], strays: [],
        unavailable: nil, problems: [], isWorking: false,
        parts: [("always", "Always do"), ("never", "Never do"), ("design", "Design taste"), ("workflow", "Working with AI"), ("other", "Anything else")],
        isInPlaybook: { $0.name == "ask-before-migrations" })

    switch UserDefaults.standard.string(forKey: "notesState") {
    case "empty": break
    case "problem":
        (rows[1].indexLines, rows[1].isIndexNearLimit, rows[1].unlisted, rows[1].new) = (171, true, 2, 0)
        rows[1].sources = waiting(3, isHere: false)
        rows[0].problem = "git tracks ~/Code/work/menu/.claude/settings.local.json, so it wasn't changed."
        if let kept = rows.lastIndex(where: { if case .kept = $0.state { true } else { false } }) {
            rows[kept].holders = ["personal/till-copy"]
        }
        let stock = rows.firstIndex { $0.title == "work/stock" }!
        rows[stock] = row("work/stock", .unclaimed("stock", suggestion: ""), 6, 2)
        (rows[stock].holders, rows[stock].isHolderUnlisted) = (["archive/2023/stock"], true)
        status.rows = rows
        status.brokenLines = ["work/shop", "personal/till"]
        status.strays = ["kiln"]
        status.problems = ["The copy of ~/.claude/projects/-made-up/memory/deploy.md isn't the same as the file, so nothing was moved."]
        status.isWorking = UserDefaults.standard.bool(forKey: "notesWorking")
    case "unavailable":
        status.rows = rows.filter { if case .kept = $0.state { false } else { true } }
        status.unavailable = "Notes can't be kept here until Graphitree's files have moved out of graphify's folder."
    default: status.rows = rows
    }
    let other = "/made/up/Code/graphitree-data/rules/me.md"
    let rules: [String: OwnRules.State] = ["kept": .kept(more: 0), "added": .kept(more: 2), "notTold": .notTold(beside: 0), "nowhere": .leadsNowhere(other, isHere: true), "elsewhere": .elsewhere(other)]
    if status.unavailable == nil, !status.rows.isEmpty { status.ownRules = rules[UserDefaults.standard.string(forKey: "notesRules") ?? ""] ?? .withClaude(lines: 24) }
    let nothing = NotesView.Actions(move: { _, _ in }, moveAll: {}, give: { _, _ in }, takeLine: { _, _ in }, putBack: { _ in }, removeOldCopies: { _ in }, delete: { _, _ in }, open: { _ in },
                                    showInFinder: { _ in }, fixLines: {}, addMissingLines: { _ in }, cleanUp: { _, _ in }, addToPlaybook: { _, _ in nil }, opened: { _ in },
                                    moveOwnRules: {}, putBackOwnRules: {})
    return NotesView(status: status, actions: nothing).background(Palette.panel)
}

/// `notescleanup`, with `-cleanUpGeneral YES` for the general notes and `-cleanUpPrompt YES` for the prompt.
/// No session is started: no button is pressed.
@MainActor
func notesCleanUpShot() -> some View {
    let isGeneral = UserDefaults.standard.bool(forKey: "cleanUpGeneral"), data = URL(fileURLWithPath: "/Users/ann/Code/graphitree-data")
    return NotesCleanUpSheet(item: .init(place: "shop", project: isGeneral ? nil : "work/shop", count: 44, due: isGeneral ? .no : .changed(23, isFirst: false), path: "/Users/ann/Code/work/shop",
                                         folder: NotesPlaces.folder(isGeneral ? "general" : "shop", in: data), command: "graphitree"), mark: {}, close: {})
}
