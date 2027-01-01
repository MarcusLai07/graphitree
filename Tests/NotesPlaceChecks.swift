import Foundation

/// A made-up home with a projects folder, a Graphitree folder in it, and notes as Claude keeps them.
/// The notes checks share it.
final class MadeUpNotes {
    let base: URL, home: String, root: String, data: URL, copies: URL
    private let manager = FileManager.default

    init() throws {
        // macOS says /var for /private/var, and Claude names its folders by the true path.
        base = URL(fileURLWithPath: manager.temporaryDirectory.resolvingSymlinksInPath().path.replacingOccurrences(of: "/private/", with: "/", options: .anchored))
            .appendingPathComponent("graphitree-notes-\(UUID().uuidString)", isDirectory: true)
        home = base.appendingPathComponent("home").path
        root = home + "/Code"
        copies = base.appendingPathComponent("Settings Copies", isDirectory: true)
        try manager.createDirectory(atPath: root, withIntermediateDirectories: true)
        data = try DataFolder.create(in: URL(fileURLWithPath: root, isDirectory: true))
    }

    deinit { try? manager.removeItem(at: base) }

    /// A git repo, or a plain folder.
    @discardableResult
    func project(_ project: String, isRepo: Bool = true) throws -> String {
        let path = root + "/" + project
        try manager.createDirectory(atPath: path, withIntermediateDirectories: true)
        if isRepo { try git(path, "init", "-q", "-b", "main") }
        return path
    }

    @discardableResult
    func git(_ path: String, _ arguments: String...) throws -> String {
        let who = ["-c", "user.name=Potter", "-c", "user.email=potter@example.com", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
        let result = try ProcessRunner.run("/usr/bin/git", ["-C", path] + who + arguments, timeout: 30)
        guard result.status == 0 else { throw PlaybookError(message: "git \(arguments.joined(separator: " ")): \(result.errors)") }
        return result.output
    }

    /// Where Claude keeps the notes of sessions that ran in a folder.
    func claude(_ path: String) -> URL {
        URL(fileURLWithPath: home).appendingPathComponent(".claude/projects/\(ClaudeNotes.folderName(for: path))/memory", isDirectory: true)
    }

    /// Notes as Claude writes them, with an index that has a line for each.
    func keep(_ notes: [String: String], for path: String) throws {
        var index = NotesIndex(text: "")
        for (file, text) in notes.sorted(by: { $0.key < $1.key }) {
            try write("---\nname: \((file as NSString).deletingPathExtension)\ndescription: \(text)\nmetadata:\n  type: project\n---\n\n\(text) In full.\n", to: claude(path).appendingPathComponent(file))
            index.add(Note.read(claude(path).appendingPathComponent(file)))
        }
        try write(index.text, to: claude(path).appendingPathComponent(NotesIndex.fileName))
    }

    func write(_ text: String, to url: URL) throws {
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    /// Every file under a folder with what's in it, to compare a folder before and after.
    func contents(_ folder: URL) -> [String: Data] {
        Dictionary(uniqueKeysWithValues: ClaudeNotes.files(in: folder).map { ($0, manager.contents(atPath: folder.appendingPathComponent($0).path) ?? Data()) })
    }

    func folders(moves: [FolderMove] = [], map: FolderMap? = nil) -> [ClaudeNotes.Folder] {
        ClaudeNotes.folders(root: root, home: home, map: map, moves: moves)
    }
}

/// A mover for a folder of Graphitree's, with a home folder made up beside it. The app's own one leads to
/// the settings of whoever runs the checks.
func madeUpMover(_ data: URL) -> NotesMover {
    let base = data.deletingLastPathComponent().appendingPathComponent(".made-up", isDirectory: true)
    try? FileManager.default.createDirectory(at: base.appendingPathComponent("home"), withIntermediateDirectories: true)
    return NotesMover(data: data, root: GraphSource(outDirectory: data).rootPath, home: base.appendingPathComponent("home").path,
                      copies: base.appendingPathComponent("copies"), locks: base.appendingPathComponent("locks"), trash: { try FileManager.default.removeItem(at: $0) }, now: { .now })
}

// Checks for finding Claude's notes and which project each belongs to, reading one, the index, and
// the record of what's kept where. Called from main.swift.

func notesPlacesChecks() throws {
    let made = try MadeUpNotes(), manager = FileManager.default

    // A note, as Claude writes it and as it might be.
    func note(_ text: String, _ file: String = "pdf-fonts.md") throws -> Note {
        let url = made.base.appendingPathComponent("loose/" + file)
        try made.write(text, to: url)
        return Note.read(url)
    }
    let nested = try note("---\nname: crash-after-deploy\ndescription: \"Mobile crashes: after a deploy\"\nmetadata:\n  node_type: memory\n  type: feedback\n---\n\nThe service worker is stale.\n")
    expectEqual(nested.name, "crash-after-deploy", "notes: a note has its name")
    expectEqual(nested.about, "Mobile crashes: after a deploy", "notes: and its line, without the quotes")
    expectEqual(nested.kind, "feedback", "notes: the kind is found under metadata")
    check(nested.isAboutYou && nested.savedBy == nil, "notes: a correction is about you, and Claude's own say nothing of who saved them")
    expectEqual(nested.text, "The service worker is stale.", "notes: and its text")
    expectEqual(try note("---\nname: x\ntype: user\ndescription: >-\n  Two lines\n  as one.\nsavedBy: Codex\n---\nText").about, "Two lines as one.", "notes: a folded description is one line")
    expectEqual(try note("---\nname: x\ntype: user\nsavedBy: Codex\n---\nText").savedBy, "Codex", "notes: another tool's note says which")
    let bare = try note("# Fonts\nUse the embedded ones.")
    expectEqual(bare.name, "pdf-fonts", "notes: a note with no frontmatter has its file's name")
    check(bare.kind.isEmpty && !bare.isAboutYou && bare.text.hasPrefix("# Fonts"), "notes: and all of its text")
    expectEqual(try note("---\nname: half\nno end").name, "pdf-fonts", "notes: frontmatter that never ends is text")
    let odd = made.base.appendingPathComponent("loose/odd.md")
    try Data([0x68, 0x69, 0xff, 0xfe]).write(to: odd)
    check(Note.read(odd).name == "odd" && Note.read(odd).text.hasPrefix("hi"), "notes: one that isn't quite text is still listed")

    // The index.
    var index = NotesIndex(text: "# Memory\n\n- [Fonts](pdf-fonts.md) — use the embedded ones\n- [Old](gone.md)\n")
    expectEqual(index.notes, ["pdf-fonts.md", "gone.md"], "notes: the index says which notes it lists")
    index.add(bare)
    expectEqual(index.notes.count, 2, "notes: one that's listed isn't added again")
    index.add(try note("---\nname: Rounding\ndescription: Round once\n---\nText", "rounding.md"))
    index.remove("gone.md")
    let listed = "# Memory\n\n- [Fonts](pdf-fonts.md) — use the embedded ones\n- [Rounding](rounding.md) — Round once\n"
    expectEqual(index.text, listed, "notes: adding and removing a line leaves the rest")
    index.join(NotesIndex(text: "# Memory\n- [Rounding](rounding.md) — another one\n- [Deploy](deploy.md) — on Fridays\nAlways ask first.\n"), renamed: ["rounding.md": "rounding-2.md"])
    expectEqual(index.text, listed + "- [Rounding](rounding-2.md) — another one\n- [Deploy](deploy.md) — on Fridays\nAlways ask first.\n", "notes: joining another index keeps all of both")
    check(!index.isNearLimit && NotesIndex(text: String(repeating: "- a line\n", count: 160)).isNearLimit && NotesIndex(text: String(repeating: "x", count: 20_000)).isNearLimit, "notes: a long index is near what Claude loads")

    // Which project each folder of Claude's notes belongs to.
    let shop = try made.project("work/shop"), storefront = try made.project("work/storefront"), menu = try made.project("menu")
    try manager.createDirectory(atPath: shop + "/docs", withIntermediateDirectories: true)
    try made.write("x", to: URL(fileURLWithPath: shop + "/a.txt"))
    try made.git(shop, "add", "-A")
    try made.git(shop, "commit", "-q", "-m", "first")
    try made.git(shop, "worktree", "add", "-q", made.root + "/work/shop-sale")
    try made.project("personal/till"); try made.project("work/till")
    let sample = ["deploy.md": "Deploy on Fridays."]
    for path in [shop, shop + "/docs", made.root + "/work/shop-sale", menu, made.home, made.root, made.root + "/work", made.root + "/old/storefront", made.root + "/till", made.root + "/gone", made.home + "/elsewhere"] {
        try made.keep(sample, for: path)
    }
    try manager.createDirectory(at: made.claude(storefront), withIntermediateDirectories: true)
    let found = made.folders()
    func place(_ path: String) -> ClaudeNotes.Place? { found.first { $0.name == ClaudeNotes.folderName(for: path) }?.place }
    expectEqual(place(shop), .project("work/shop"), "notes: a project's belong to it")
    expectEqual(place(shop + "/docs"), .project("work/shop"), "notes: a subfolder's belong to its project")
    expectEqual(place(made.root + "/work/shop-sale"), .project("work/shop"), "notes: a worktree's belong to its project")
    expectEqual(place(menu), .project("menu"), "notes: a main folder can be a project")
    expectEqual([place(made.home), place(made.root)], [.general, .general], "notes: the home folder's and the projects folder's are general")
    expectEqual(place(made.root + "/old/storefront"), .moved(from: "old-storefront", suggestion: "work/storefront"), "notes: a repo that moved is suggested")
    expectEqual(place(made.root + "/till"), .moved(from: "till", suggestion: ""), "notes: two repos of one name suggest neither")
    expectEqual(place(made.root + "/gone"), .moved(from: "gone", suggestion: ""), "notes: and one that has gone suggests nothing")
    expectEqual(place(made.home + "/elsewhere"), .outside("~/elsewhere"), "notes: one outside the projects folder stays where it is")
    expectEqual(place(made.root + "/work"), .outside("work"), "notes: and so do a folder of projects' own")
    expectEqual(place(storefront), nil, "notes: a project with no notes isn't listed")
    expectEqual(found.first { $0.place == .project("menu") }?.notes, ["deploy.md"], "notes: the index isn't a note")
    expectEqual(found.first { $0.place == .project("menu") }?.files, ["MEMORY.md", "deploy.md"], "notes: but it's one of the files")
    let moved = made.folders(moves: [FolderMove(from: "gone", to: "personal/till", at: .now)])
    expectEqual(moved.first { $0.name.hasSuffix("-gone") }?.place, .project("personal/till"), "notes: one Graphitree moved follows it")
    try made.write("Ask before a deploy.", to: made.claude(storefront).appendingPathComponent("MEMORY.md"))
    expectEqual(made.folders().first { $0.name == ClaudeNotes.folderName(for: storefront) }?.notes, [], "notes: an index with words of its own is listed without notes")

    // The record.
    var places = NotesPlaces()
    expectEqual(places.newFolder(for: "work/shop", root: made.root), "shop", "notes: a folder has its repo's name")
    places.places["shop"] = .init(project: "work/shop", cameFrom: ["-a": Date(timeIntervalSince1970: 1_700_000_000)], movedAt: Date(timeIntervalSince1970: 1_700_000_000), seenAt: Date(timeIntervalSince1970: 1_700_000_000))
    expectEqual(places.newFolder(for: "personal/Shop", root: made.root), "Shop-personal", "notes: a second one adds its main folder, however it's written")
    places.places["Shop-personal"] = .init(project: "personal/Shop")
    places.places["shop-home"] = .init(project: "home/other")
    expectEqual(places.newFolder(for: "home/shop", root: made.root), "shop-home-2", "notes: and a third a number")
    expectEqual(places.newFolder(for: "work/general", root: made.root), "general-work", "notes: a repo called general doesn't take the general notes' folder")
    expectEqual([places.newFolder(for: "work/places.json", root: made.root), places.newFolder(for: "work/shop.partial", root: made.root)], ["places.json-work", "shop.partial-work"], "notes: nor one of Graphitree's own names")
    expectEqual(places.folder(of: "work/shop"), "shop", "notes: a project's folder is found")
    expectEqual(places.folder(of: "shop"), nil, "notes: by its whole path")
    try places.save(to: made.data)
    expectEqual(NotesPlaces.load(from: made.data), places, "notes: the record is read back")
    let record = NotesPlaces.url(made.data)
    try made.write("{ half", to: record)
    check((try? places.save(to: made.data)) == nil && made.text(record) == "{ half", "notes: a damaged record is never saved over")
    check(DataFolder.ownFiles(in: made.data).contains(NotesPlaces.folderName), "notes: they're part of Graphitree's folder when it moves")

    // Notes never go into git, not even where graphify's folder is committed.
    let tracked = try MadeUpNotes()
    try tracked.git(tracked.root, "init", "-q", "-b", "main")
    try tracked.write("{}", to: URL(fileURLWithPath: tracked.root + "/graphify-out/graph.json"))
    try tracked.git(tracked.root, "add", "-A")
    try tracked.git(tracked.root, "commit", "-q", "-m", "first")
    try NotesPlaces.makeFolder(in: tracked.data)
    try tracked.write("secret", to: NotesPlaces.folder(in: tracked.data).appendingPathComponent("shop/deploy.md"))
    try tracked.write("mine", to: tracked.data.appendingPathComponent("PLAYBOOK.md"))
    let seen = try tracked.git(tracked.root, "status", "--porcelain", "-uall")
    expectEqual(seen, "?? graphitree-data/PLAYBOOK.md\n", "notes: git never sees them, though it sees the rest of the folder there")
}
