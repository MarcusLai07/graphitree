import Darwin
import Foundation

// Moving and renaming folders on disk. Graphitree checks first (what stops the move, and what else
// it touches), moves the folder, then fixes what pointed at the old path: the arrangement, what's
// left out, cleanup decisions, worktree links and, when asked, its remote. Each move is logged with
// what it fixed, so undo puts all of it back.

// MARK: - The log

/// One move, so it can be undone.
struct FolderMove: Codable, Hashable, Sendable {
    /// Both relative to the root.
    let from: String
    let to: String
    let at: Date
    /// What else the move changed. Moves logged before Phase 3 have none.
    var fixups: MoveFixups? = nil
}

/// What a move changed besides the folder, for the result and for undo. What was added after 0.11 is
/// optional, because older moves don't have it.
struct MoveFixups: Codable, Hashable, Sendable {
    /// The label taken away when a main folder moved into a group. Undo puts it back.
    var removedLabel: FolderLabel?
    /// The graph that folder was saved in. Undo puts it back there.
    var graph: String?
    /// An area made in Arrange to keep the project where it was, when its label went away.
    var madeArea: String?
    /// The place saved for it before the move and after. Undo gives it the first back, unless you've put
    /// it somewhere else or left it out since.
    var place: PlaceChange?

    struct PlaceChange: Codable, Hashable, Sendable {
        var before: Placement?
        /// As Arrange opens it after the move.
        var after: Placement?
        var isLeftOut: Bool
    }

    /// The remote before and after Graphitree pointed it at another account.
    var remoteBefore: String?
    var remoteAfter: String?
    /// Linked worktrees whose links were repaired, absolute.
    var worktrees: [String] = []
    var leftOutPaths: Int?
    var decisions: Int?
    var arrangement = false
    var folderStack = false
    /// Repos inside that follow the workflow, whose record followed.
    var servedRepos: Int?
    /// Projects inside whose notes are kept in Graphitree, and whose record followed.
    var notes: Int?
    /// What couldn't be fixed, in words.
    var problems: [String] = []

    /// One line per thing fixed, for the result.
    var summary: [String] {
        var lines: [String] = []
        if arrangement { lines.append("the arrangement") }
        if let leftOutPaths { lines.append(counted(leftOutPaths, "left-out path")) }
        if let decisions { lines.append(counted(decisions, "cleanup decision")) }
        if !worktrees.isEmpty { lines.append(worktrees.count == 1 ? "a worktree link" : "\(worktrees.count) worktree links") }
        if folderStack { lines.append("its stack in the playbook") }
        if let servedRepos, servedRepos > 0 { lines.append(servedRepos == 1 ? "its place in Workflow › Repos" : "\(servedRepos) places in Workflow › Repos") }
        if let notes { lines.append(notes == 1 ? "its notes" : "\(notes) projects' notes") }
        if remoteAfter != nil { lines.append("its remote") }
        return lines
    }
}

/// A move or a rename: the folder, the folder it goes into, and its name there.
struct MoveRequest: Hashable, Sendable {
    /// Relative to the root, such as `personal/odyssey`.
    var item: String
    /// Relative to the root; empty for the root itself.
    var newParent: String
    var newName: String

    init(item: String, newParent: String, newName: String? = nil) {
        self.item = item
        self.newParent = newParent
        self.newName = newName ?? (item as NSString).lastPathComponent
    }

    static func rename(_ item: String, to name: String) -> MoveRequest {
        MoveRequest(item: item, newParent: parent(of: item), newName: name)
    }

    static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<slash])
    }

    var name: String { (item as NSString).lastPathComponent }
    var oldParent: String { Self.parent(of: item) }
    var target: String { newParent.isEmpty ? newName : newParent + "/" + newName }
    var isRename: Bool { newParent == oldParent }
    var changesNothing: Bool { target == item }
}

/// What Graphitree found before a move: what stops it, what it also updates, what changes for git,
/// and what's up to the person.
struct MoveCheck: Sendable {
    /// Pointing the remote at the account the new folder's git rule goes with.
    struct RemoteChoice: Hashable, Sendable {
        let current: String
        let suggested: String
        let currentOwner: String
        let newLogin: String
    }

    let request: MoveRequest
    var blockers: [String] = []
    /// What Graphitree also updates.
    var updates: [String] = []
    /// What changes for commits and pushes.
    var rules: [String] = []
    var remoteChoice: RemoteChoice?
    /// What the person has to do.
    var yours: [String] = []

    var canMove: Bool { blockers.isEmpty && !request.changesNothing }
}

enum FolderMoves {
    static let fileName = "folder-moves.json"

    static func load(from outDirectory: URL) -> [FolderMove] {
        (try? read(Data(contentsOf: outDirectory.appendingPathComponent(fileName)))) ?? []
    }

    private static func read(_ data: Data) throws -> [FolderMove] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([FolderMove].self, from: data)
    }

    private static func save(_ moves: [FolderMove], to outDirectory: URL) throws {
        try DataFolder.stopIfUnreadable(fileName, in: outDirectory, read: read)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: outDirectory, withIntermediateDirectories: true)
        try encoder.encode(moves).write(to: outDirectory.appendingPathComponent(fileName), options: .atomic)
    }

    // MARK: Checking

    /// Names Graphitree won't give a folder.
    static func nameProblem(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Type a name." }
        if trimmed != name { return "Names can't start or end with a space." }
        if name.contains("/") || name.contains(":") { return "Names can't contain / or :." }
        if name.hasPrefix(".") { return "A name starting with a dot hides the folder." }
        if FolderScan.isReserved(name) { return "Graphitree never lists a folder called \(name), so pick another name." }
        return nil
    }

    /// What stops a move before anything is read: the name, the destination, the folder itself.
    static func blockers(_ request: MoveRequest, root: String, labels: [FolderLabel] = []) -> [String] {
        let fileManager = FileManager.default
        let source = absolute(request.item, root: root)
        let parent = absolute(request.newParent, root: root)
        var found: [String] = []
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source, isDirectory: &isDirectory) else { return ["\(request.item) isn't there any more."] }
        if let problem = nameProblem(request.newName) { found.append(problem) }
        if request.newParent == request.item || request.newParent.hasPrefix(request.item + "/") {
            found.append("A folder can't go inside itself.")
        }
        if labels.contains(where: { $0.path == request.item && $0.holdsProjects }) {
            found.append("\(request.item)/ holds projects. Graphitree moves one project at a time.")
        }
        guard fileManager.fileExists(atPath: parent, isDirectory: &isDirectory), isDirectory.boolValue else {
            return found + ["\(request.newParent.isEmpty ? "The root" : request.newParent + "/") isn't there."]
        }
        // APFS usually ignores case, so `Foo` and `foo` are the same name, except for the folder itself.
        let existing = (try? fileManager.contentsOfDirectory(atPath: parent)) ?? []
        if existing.contains(where: { $0.lowercased() == request.newName.lowercased() && !(request.isRename && $0 == request.name) }) {
            found.append("Something called \(request.newName) is already in \(request.newParent.isEmpty ? "the root" : request.newParent + "/").")
        }
        if let from = volume(of: source), let to = volume(of: parent), !from.isEqual(to) {
            found.append("It's on another disk from \(request.newParent)/, so moving it would copy everything. Move it in Finder instead.")
        }
        if fileManager.fileExists(atPath: (FolderScan.gitDirectories(repo: source).git as NSString).appendingPathComponent("index.lock")) {
            found.append("git is in the middle of something in it (index.lock). Try again when it finishes.")
        }
        return found
    }

    /// Everything the sheet shows before a move. Runs git and lsof, so call it off the main thread.
    /// `busy` says why nothing can move now; `accounts` gives the logins for the remote check.
    static func check(_ request: MoveRequest, root: String, outDirectory: URL, arrangement: Arrangement?, rules: GitRules, accounts: GitAccounts?, busy: String?, playbook: Playbook? = nil) -> MoveCheck {
        var check = MoveCheck(request: request)
        check.blockers = blockers(request, root: root, labels: arrangement?.labels ?? [])
        if let busy { check.blockers.append(busy) }
        let source = absolute(request.item, root: root)
        guard FileManager.default.fileExists(atPath: source) else { return check }
        let destination = absolute(request.target, root: root)
        let oldMain = String(request.item.split(separator: "/").first ?? "")
        let newMain = String(request.target.split(separator: "/").first ?? "")

        // What Graphitree updates.
        if let arrangement {
            let isMain = !request.item.contains("/")
            let toMain = !request.target.contains("/")
            let placement = arrangement.placement(of: request.item)
            let carried = arrangement.carried(from: request.item, to: request.target).arrangement
            let after = carried.placement(of: request.target)
            switch (placement, after) {
            case (.area(let id), .area(let next)):
                let name = arrangement.area(id)?.name ?? "its area"
                if isMain, !toMain, arrangement.isInNoGraph(request.item), let area = carried.area(next), let graph = carried.graph(ofArea: next) {
                    check.updates.append("The arrangement: it joins \(area.name), in the \(graph.name) graph.")
                } else {
                    check.updates.append("The arrangement: it stays in \(name).")
                }
            case (.leftOut, .leftOut):
                check.updates.append("The arrangement: it stays left out.")
            case (.area, .leftOut):
                let reason = carried.leftOutReason(request.target) ?? "Left out"
                check.updates.append("The arrangement: \(newMain)/ is left out as a whole (\(reason)), so it leaves the index there.")
            case (.leftOut, .area):
                check.updates.append("The arrangement: it joins the index in \(newMain)/.")
                // Its own graph can have nothing left to show it in.
                if arrangement.placement[request.item] == nil, carried.placement[request.target]?.areaID == oldMain, let graph = arrangement.saved.first(where: { $0.id == arrangement.savedGraph(of: oldMain) }) {
                    check.updates.append("What you decided about it stays in the \(graph.name) graph's backup.")
                }
            }
            if isMain, let label = arrangement.labels.first(where: { $0.path == request.item }) {
                if toMain {
                    check.updates.append("Its label, renamed to \(request.newName).")
                } else {
                    check.updates.append("Its label (\(label.purpose.title)) goes away: inside \(request.newParent)/ it's one of that folder's projects. Undo brings the label back.")
                }
            } else if toMain {
                check.updates.append("A label for it, so it stays a project of its own at the top level.")
            }
            if isMain, toMain, playbook?.folderStacks?[request.item] != nil {
                check.updates.append("Its own stack in the playbook, kept under the new name.")
            }
        }
        let served = WorkflowServing.servedInside(source, outDirectory: outDirectory).count
        if served > 0 {
            let leavesFolder = request.item.split(separator: "/").first != request.target.split(separator: "/").first
            check.updates.append((served == 1 ? "Its place in Workflow › Repos, so its links keep up." : "The \(served) repos inside it that follow the workflow, so their links keep up.")
                                 + (leavesFolder ? " Skills meant for one kind of repo stay away until you press Update for it there." : ""))
        }
        let paths = LeftOut.load(from: outDirectory).lines.filter { !$0.pattern.isEmpty && renamed($0.project, from: request.item, to: request.target) != nil }.count
        if paths > 0 { check.updates.append("\(counted(paths, "path")) you left out of it.") }
        let decisions = movedDecisions((try? CurationLog(url: decisionsURL(outDirectory)))?.entries ?? [], from: request.item, to: request.target).count
        if decisions > 0 { check.updates.append("\(counted(decisions, "cleanup decision")) about it.") }
        let links = worktreeLinks(of: source)
        if let main = links.main {
            check.updates.append("Its worktree link to \(relative(main, root: root)), with git worktree repair.")
        } else if !links.linked.isEmpty {
            let names = links.linked.map { relative($0, root: root) }
            check.updates.append("Its worktree link\(names.count == 1 ? "" : "s") to \(names.joined(separator: ", ")), with git worktree repair.")
        }

        // What changes for git.
        let ruleBefore = rules.rule(for: source)
        let ruleAfter = rules.rule(for: destination)
        if ruleBefore?.folder != ruleAfter?.folder {
            let before = rules.identity(for: source)
            let after = rules.identity(for: destination)
            let whereNow = request.oldParent.isEmpty ? "the root" : request.oldParent + "/"
            let whereNext = request.newParent.isEmpty ? "the root" : request.newParent + "/"
            let viaRule = ruleAfter == nil ? ", your global identity, since no git rule covers \(whereNext)" : ""
            if before == after {
                check.rules.append("Commits keep signing as \(after?.display ?? "your global identity")\(viaRule).")
            } else {
                check.rules.append("Commits sign as \(before?.display ?? "your global identity") in \(whereNow). In \(whereNext) they'll sign as \(after?.display ?? "no one: git has no identity set there")\(viaRule).")
            }
            if let accounts, let remote = originURL(repo: source), let owner = GitAccounts.owner(ofRemote: remote) {
                let oldLogin = accounts.login(for: source)
                let newLogin = accounts.login(for: destination)
                if let newLogin, let oldLogin, newLogin != oldLogin, owner.caseInsensitiveCompare(oldLogin) == .orderedSame {
                    // Remotes of repos under the same git rule as the destination show how its account is reached.
                    let territory = (arrangement?.projects ?? []).filter { project in
                        project.path != request.item && rules.rule(for: absolute(project.path, root: root))?.folder == ruleAfter?.folder
                    }.compactMap(\.remote)
                    let suggested = suggestedRemote(remote, login: newLogin, others: territory)
                    check.rules.append("Its remote still pushes to \(owner)/\(repoName(ofRemote: remote)).")
                    check.remoteChoice = MoveCheck.RemoteChoice(current: remote, suggested: suggested, currentOwner: owner, newLogin: newLogin)
                }
            }
        }

        // What's up to the person.
        let open = processes(inside: source)
        if !open.isEmpty {
            check.yours.append("Open in it now: \(open.joined(separator: ", ")). They'll need reopening in the new place.")
        }
        check.yours.append("Editor windows, terminals and dev servers open in the old path need reopening.")
        for environment in pythonEnvironments(in: source, oldPath: source) {
            check.yours.append("Its Python environment \(environment)/ has the old path written into its scripts. Make it again after the move.")
        }
        if request.isRename, let compose = composeFileWithoutName(in: source) {
            check.yours.append("docker compose names containers and volumes after the folder, and \(compose) doesn't set a name, so it won't find the old ones. Add name: \(request.name.lowercased()) to keep them.")
        }
        if FileManager.default.fileExists(atPath: (source as NSString).appendingPathComponent(".envrc")) {
            check.yours.append("direnv asks you to approve its .envrc again in the new place (direnv allow).")
        }
        if let sessions = claudeProjectFolder(for: source) {
            let what = NotesPlaces.load(from: outDirectory).folder(of: request.item) == nil ? "sessions and memory" : "sessions"
            check.yours.append("Claude Code keeps its \(what) for it in \(AgentGuide.abbreviate(sessions)), named after the old path. Sessions in the new place start without them; Graphitree leaves that folder alone.")
        }
        if oldMain != newMain, RepoPointer.existingBlock(in: (try? String(contentsOfFile: RepoPointer.targetFile(repo: source), encoding: .utf8)) ?? "") != nil {
            check.yours.append("Its \((RepoPointer.targetFile(repo: source) as NSString).lastPathComponent) has Graphitree's pointer, written for \(oldMain)/. Update it from Pointers after the move; it's committed with the repo.")
        }
        return check
    }

    // MARK: Moving

    /// Moves or renames a folder under the root, then fixes what pointed at the old path. Never
    /// replaces anything. `arrangement` is the saved one; nil leaves `folders.json` alone.
    @discardableResult
    static func perform(_ request: MoveRequest, root: String, outDirectory: URL, arrangement: Arrangement?, remote newRemote: String? = nil, notes: NotesMover? = nil, now: Date = .now) throws -> FolderMove {
        let found = blockers(request, root: root, labels: arrangement?.labels ?? [])
        guard found.isEmpty else { throw PlaybookError(message: found.joined(separator: " ")) }
        guard !request.changesNothing else { throw PlaybookError(message: "That's where it already is.") }
        let fixups = try relocate(from: request.item, to: request.target, root: root, outDirectory: outDirectory, arrangement: arrangement, remote: newRemote, restoring: nil, notes: notes, now: now)
        let move = FolderMove(from: request.item, to: request.target, at: now, fixups: fixups)
        try save(load(from: outDirectory) + [move], to: outDirectory)
        return move
    }

    /// Moves a top-level item into a folder under the root. Tidy-up tips use it for loose files.
    @discardableResult
    static func move(_ item: String, into folder: String, root: String, log outDirectory: URL, arrangement: Arrangement? = nil, now: Date = .now) throws -> FolderMove {
        let source = absolute(item, root: root)
        guard FileManager.default.fileExists(atPath: source) else { throw PlaybookError(message: "\(item) isn't there any more.") }
        let target = folder + "/" + (item as NSString).lastPathComponent
        guard !FileManager.default.fileExists(atPath: absolute(target, root: root)) else {
            throw PlaybookError(message: "\(target) already exists, so \(item) wasn't moved.")
        }
        try FileManager.default.createDirectory(atPath: absolute(folder, root: root), withIntermediateDirectories: true)
        return try perform(MoveRequest(item: item, newParent: folder), root: root, outDirectory: outDirectory, arrangement: arrangement, now: now)
    }

    /// Moves several, one at a time, stopping at the first problem. Each starts from what was saved with
    /// the one before.
    static func move(_ items: [String], into folder: String, root: String, log outDirectory: URL, arrangement: Arrangement) throws {
        var current = arrangement
        for item in items {
            try move(item, into: folder, root: root, log: outDirectory, arrangement: current)
            let next = current.carried(from: item, to: folder + "/" + (item as NSString).lastPathComponent).arrangement
            current = Arrangement(map: FolderFile.load(from: outDirectory) ?? next.folderMap, labels: next.labels, graphs: GraphPlans.load(from: outDirectory), projects: next.projects, leftOut: LeftOut.load(from: outDirectory))
        }
    }

    /// Puts the last move back, if nothing has taken its old place, and undoes its fix-ups.
    @discardableResult
    static func undoLast(root: String, log outDirectory: URL, arrangement: Arrangement? = nil, notes: NotesMover? = nil, now: Date = .now) throws -> FolderMove? {
        var moves = load(from: outDirectory)
        guard let last = moves.popLast() else { return nil }
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: absolute(last.to, root: root)) else { throw PlaybookError(message: "\(last.to) isn't there any more, so it can't be moved back.") }
        guard !fileManager.fileExists(atPath: absolute(last.from, root: root)) else { throw PlaybookError(message: "Something new is at \(last.from), so \(last.to) wasn't moved back.") }
        guard fileManager.fileExists(atPath: absolute(MoveRequest.parent(of: last.from), root: root)) else {
            throw PlaybookError(message: "\(MoveRequest.parent(of: last.from))/ isn't there any more, so \(last.to) can't go back into it.")
        }
        // The remote goes back only if nobody changed it since.
        var remote: String?
        if let before = last.fixups?.remoteBefore, let after = last.fixups?.remoteAfter, originURL(repo: absolute(last.to, root: root)) == after {
            remote = before
        }
        _ = try relocate(from: last.to, to: last.from, root: root, outDirectory: outDirectory, arrangement: last.fixups == nil ? nil : arrangement, remote: remote, restoring: last.fixups, notes: notes, now: now)
        try save(moves, to: outDirectory)
        return last
    }

    /// The move itself and every fix-up. Fix-ups that fail are noted, not thrown: the folder has
    /// already moved by then, and the note says what to do by hand.
    private static func relocate(from old: String, to new: String, root: String, outDirectory: URL, arrangement: Arrangement?, remote newRemote: String?, restoring: MoveFixups?, notes: NotesMover?, now: Date) throws -> MoveFixups {
        // Read before anything moves, so that a file that can't be read stops it.
        let leftOut = try LeftOut.now(for: GraphSource(outDirectory: outDirectory))
        try FolderFile.stopIfUnreadable(in: outDirectory)
        try GraphPlans.stopIfUnreadable(in: outDirectory)
        try WorkflowServing.stopIfUnreadable(in: outDirectory)
        try NotesPlaces.stopIfUnreadable(in: outDirectory)
        try DataFolder.stopIfUnreadable(fileName, in: outDirectory, read: read)
        var log = try CurationLog(url: decisionsURL(outDirectory))
        let source = absolute(old, root: root)
        let destination = absolute(new, root: root)
        let links = worktreeLinks(of: source)
        let realSource = realPath(source)
        var fixups = MoveFixups()

        // While Claude's folder for the old place is still this project's.
        _ = notes?.bringLateNotes()
        guard Darwin.rename(source, destination) == 0 else {
            let reason = String(cString: strerror(errno))
            throw PlaybookError(message: "Couldn't move \(old): \(reason).")
        }
        FolderScan.forgetDetectedGroups(root: root)
        // First, because a refresh that has just ended can look for the project these wait for.
        DataMove.follow(from: old, to: new, in: outDirectory)

        // Worktree links, in both directions.
        let git = PlaybookBackup.git()
        if links.main != nil {
            if let result = try? ProcessRunner.run(git, ["-C", destination, "worktree", "repair"], timeout: 30), result.status == 0 {
                fixups.worktrees = [destination]
            } else {
                fixups.problems.append("Its link to its main repo couldn't be repaired. Run git worktree repair inside it.")
            }
        } else if !links.linked.isEmpty {
            let realDestination = realPath(destination)
            let paths = links.linked.map { path in
                path == realSource || path.hasPrefix(realSource + "/") ? realDestination + path.dropFirst(realSource.count) : path
            }.filter { FileManager.default.fileExists(atPath: $0) }
            if let result = try? ProcessRunner.run(git, ["-C", destination, "worktree", "repair"] + paths, timeout: 30), result.status == 0 {
                fixups.worktrees = paths
            } else {
                fixups.problems.append("Its worktree links couldn't be repaired. Run git worktree repair inside it.")
            }
        }

        if let newRemote {
            let before = originURL(repo: destination)
            if let result = try? ProcessRunner.run(git, ["-C", destination, "remote", "set-url", "origin", newRemote], timeout: 15), result.status == 0 {
                fixups.remoteBefore = before
                fixups.remoteAfter = newRemote
            } else {
                fixups.problems.append("Its remote couldn't be changed. It still pushes to \(before ?? "where it did").")
            }
        }

        // The arrangement: labels, areas, placements and graphs follow the folder.
        let followed = leftOut.moving(old, to: new)
        var list = followed.list
        if let arrangement {
            let savedMap = FolderFile.load(from: outDirectory)
            let carried = arrangement.carried(from: old, to: new, restoring: restoring)
            do {
                let map = carried.arrangement.folderMap.keeping(savedMap, notIn: arrangement.labels)
                // A main folder's area is called after it, so it has the new name before and after.
                func named(_ folder: String) -> String { folder == old && !new.contains("/") ? new : folder }
                // A new main folder is in the graph the project was in, or the one it was in before the move
                // that's undone, and not the one it's shown in.
                var unplaced = Set<String>(), own: String?
                if old.contains("/"), !new.contains("/") {
                    unplaced.insert(new)
                    own = restoring?.removedLabel == nil ? arrangement.ownGraph(of: old) : carried.arrangement.savedGraph(of: new)
                }
                if carried.removedLabel != nil, arrangement.isInNoGraph(old), let area = carried.madeArea { unplaced.insert(area) }
                try GraphPlans.change(in: outDirectory) { saved in
                    var saved = saved
                    if let index = saved?.firstIndex(where: { $0.id == own }), saved?[index].areaIDs.contains(new) == false { saved?[index].areaIDs.append(new) }
                    return carried.arrangement.graphsToSave(from: arrangement, saved: saved, labels: savedMap?.folders ?? arrangement.labels, unplaced: unplaced, renamed: named)
                }
                try FolderFile.save(map, to: outDirectory)
                fixups.arrangement = true
                fixups.removedLabel = carried.removedLabel
                fixups.graph = carried.removedLabel == nil ? nil : arrangement.savedGraph(of: old)
                fixups.madeArea = carried.madeArea
            } catch {
                fixups.problems.append("The arrangement couldn't be saved: \(error.localizedDescription)")
            }
            // A line can be left there by a project that had this place before.
            let whole = LeftOut.whole(new)
            if list.names(new), carried.arrangement.leftOutChanges.remove.contains(whole) { list.lines.removeAll { $0 == whole } }
            // The list alone can leave it out, and Arrange opens it with a place then.
            let place = carried.arrangement.placement[new], isLeftOut = list.names(new)
            let opened = carried.arrangement.project(new).flatMap { isLeftOut && new.contains("/") ? Arrangement.leftOut($0, from: place) : nil }
            if fixups.arrangement { fixups.place = .init(before: arrangement.placement[old], after: opened ?? place, isLeftOut: isLeftOut) }
        }
        if list != leftOut {
            do {
                try list.save(to: outDirectory)
                if followed.count > 0 { fixups.leftOutPaths = followed.count }
            } catch {
                fixups.problems.append("What's left out of it couldn't be changed: \(error.localizedDescription)")
            }
        }
        let moved = movedDecisions(log.entries, from: old, to: new)
        if !moved.isEmpty {
            do {
                try log.append(log.replacements(moved, at: now))
                fixups.decisions = moved.count
            } catch {
                fixups.problems.append("The cleanup decisions about it couldn't be changed, so what you hid there shows again: \(error.localizedDescription)")
            }
        }

        // Repos inside that follow the workflow keep their place in Workflow › Repos.
        do {
            let followed = try WorkflowServing.followMove(from: source, to: destination, root: root, outDirectory: outDirectory)
            if followed > 0 { fixups.servedRepos = followed }
        } catch {
            fixups.problems.append("Workflow still lists its served repos under the old path: \(error.localizedDescription) Stop Serving there and serve them again.")
        }

        do {
            let followed = try notes?.followMove(from: old, to: new) ?? NotesPlaces.followMove(from: old, to: new, root: root, in: outDirectory)
            if followed > 0 { fixups.notes = followed }
        } catch {
            fixups.problems.append("Notes still lists its notes under the old path: \(error.localizedDescription)")
        }

        // A main folder's own stack answers follow its new name.
        if !old.contains("/"), !new.contains("/") {
            var playbook = PlaybookFile.load(from: outDirectory)
            if let own = playbook.folderStacks?[old], playbook.folderStacks?[new] == nil {
                playbook.folderStacks?[old] = nil
                playbook.folderStacks?[new] = own
                do {
                    try PlaybookFile.save(playbook, to: outDirectory)
                    fixups.folderStack = true
                } catch {
                    fixups.problems.append("Its stack in the playbook still uses the old name: \(error.localizedDescription)")
                }
            }
        }
        return fixups
    }

    // MARK: New folders

    /// Makes an empty folder at the top of the root to move projects into.
    static func newFolder(_ name: String, root: String) throws {
        if let problem = nameProblem(name) { throw PlaybookError(message: problem) }
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        guard !existing.contains(where: { $0.lowercased() == name.lowercased() }) else {
            throw PlaybookError(message: "There's already something called \(name).")
        }
        try FileManager.default.createDirectory(atPath: absolute(name, root: root), withIntermediateDirectories: false)
        FolderScan.forgetDetectedGroups(root: root)
    }

    /// The same with a label that says what it's for.
    static func newFolder(_ name: String, purpose: FolderPurpose, root: String, outDirectory: URL) throws {
        let leftOut = (try? LeftOut.now(for: GraphSource(outDirectory: outDirectory))) ?? LeftOut(lines: [])
        let there = Set((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []), here = there.filter { !leftOut.names($0) }
        try FolderFile.stopIfUnreadable(in: outDirectory)
        try GraphPlans.stopIfUnreadable(in: outDirectory)
        var map = FolderFile.load(from: outDirectory) ?? FolderMap()
        let graphs = GraphPlans.load(from: outDirectory) ?? []
        // What's decided about one that's gone would be about this one, and can be another account's.
        if !there.contains(name), graphs.count > 1, map.label(name) != nil || graphs.contains(where: { $0.areaIDs.contains(name) }) {
            throw PlaybookError(message: "There was a folder called \(name) before, and Graphitree still has what you decided about it. If this is that one, make it in Finder and it has all that again. If it isn't, use another name.")
        }
        try newFolder(name, root: root)
        map.folders.removeAll { $0.path == name }
        map.folders.append(FolderLabel(path: name, purpose: purpose, holdsProjects: true).apart(from: map, here: here))
        // With a label that puts it with folders of one graph, it's in that graph.
        if graphs.count > 1 { try GraphPlans.save(GraphPlans.byName(graphs, map.folders, only: name), to: outDirectory) }
        try FolderFile.save(map, to: outDirectory)
    }

    /// The lines that give a new folder the same commit identity as an existing rule, for the
    /// person to add to `~/.gitconfig`. Graphitree doesn't edit it.
    static func includeIfLines(folder: String, root: String, like rule: GitRule, home: String = NSHomeDirectory()) -> String {
        func tilde(_ path: String) -> String { path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path }
        return "[includeIf \"gitdir:\(tilde(absolute(folder, root: root)))/\"]\n\tpath = \(tilde(rule.configFile))"
    }

    // MARK: The pieces

    static func absolute(_ path: String, root: String) -> String {
        path.isEmpty ? root : (root as NSString).appendingPathComponent(path)
    }

    static func relative(_ path: String, root: String) -> String {
        for base in [root, realPath(root)] where path.hasPrefix(base + "/") { return String(path.dropFirst(base.count + 1)) }
        return AgentGuide.abbreviate(path)
    }

    private static func decisionsURL(_ outDirectory: URL) -> URL { outDirectory.appendingPathComponent(BackupContents.rulesName) }

    static func realPath(_ path: String) -> String {
        guard let resolved = Darwin.realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func volume(of path: String) -> NSObject? {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }

    /// A repo's worktree links: its main repo when it's a linked worktree, or the linked worktrees
    /// of a main repo, as absolute real paths.
    static func worktreeLinks(of repo: String) -> (main: String?, linked: [String]) {
        let dirs = FolderScan.gitDirectories(repo: repo)
        if dirs.git != dirs.common { return ((dirs.common as NSString).deletingLastPathComponent, []) }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dirs.git, isDirectory: &isDirectory), isDirectory.boolValue,
              FileManager.default.fileExists(atPath: (dirs.git as NSString).appendingPathComponent("worktrees")),
              let result = try? ProcessRunner.run(PlaybookBackup.git(), ["-C", repo, "worktree", "list", "--porcelain"], timeout: 15), result.status == 0 else { return (nil, []) }
        let paths = result.output.split(separator: "\n").filter { $0.hasPrefix("worktree ") }.map { String($0.dropFirst("worktree ".count)) }
        let me = realPath(repo)
        return (nil, paths.filter { $0 != me })
    }

    static func originURL(repo: String) -> String? {
        let config = (FolderScan.gitDirectories(repo: repo).common as NSString).appendingPathComponent("config")
        return FolderScan.originURL(inConfig: (try? String(contentsOfFile: config, encoding: .utf8)) ?? "")
    }

    static func repoName(ofRemote remote: String) -> String {
        var name = (remote as NSString).lastPathComponent
        if let colon = name.lastIndex(of: ":") { name = String(name[name.index(after: colon)...]) }
        return name.hasSuffix(".git") ? String(name.dropLast(4)) : name
    }

    /// The same repo under another login, written the way remotes in the new folder are. An https
    /// remote stays https. An SSH remote takes the host alias most used by `others` (the remotes
    /// of repos under the destination's git rule), preferring those the login owns, since the
    /// alias picks the SSH key and so the account.
    static func suggestedRemote(_ remote: String, login: String, others: [String]) -> String {
        let name = repoName(ofRemote: remote)
        guard remote.hasPrefix("git@") || remote.hasPrefix("ssh://") else { return "https://github.com/\(login)/\(name).git" }
        func host(_ other: String) -> String? {
            guard other.hasPrefix("git@"), let colon = other.firstIndex(of: ":") else { return nil }
            return String(other[other.index(other.startIndex, offsetBy: 4)..<colon])
        }
        func mostUsed(_ remotes: [String]) -> String? {
            Dictionary(grouping: remotes.compactMap(host), by: { $0 }).max { $0.value.count != $1.value.count ? $0.value.count < $1.value.count : $0.key > $1.key }?.key
        }
        let owned = others.filter { GitAccounts.owner(ofRemote: $0)?.caseInsensitiveCompare(login) == .orderedSame }
        let chosen = mostUsed(owned) ?? mostUsed(others) ?? "github.com"
        return "git@\(chosen):\(login)/\(name).git"
    }

    /// Programs whose working folder is inside `path`, such as `zsh (2), node`, from lsof.
    static func processes(inside path: String) -> [String] {
        guard let result = try? ProcessRunner.run("/usr/sbin/lsof", ["-d", "cwd", "-F", "pcn"], timeout: 15) else { return [] }
        let real = realPath(path)
        let me = ProcessInfo.processInfo.processIdentifier
        var pid: Int32 = 0
        var command = ""
        var counts: [String: Int] = [:]
        for line in result.output.split(separator: "\n") {
            guard let kind = line.first else { continue }
            let value = String(line.dropFirst())
            switch kind {
            case "p": pid = Int32(value) ?? 0
            case "c": command = value
            case "n":
                guard pid != me, command != "lsof", value == real || value.hasPrefix(real + "/") || value == path || value.hasPrefix(path + "/") else { continue }
                counts[command, default: 0] += 1
            default: break
            }
        }
        return counts.sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }.map { $0.value > 1 ? "\($0.key) (\($0.value))" : $0.key }
    }

    /// Claude Code's folder for a project's sessions and memory, when there is one: the path with
    /// every character but letters and digits as `-`.
    static func claudeProjectFolder(for path: String, home: String = NSHomeDirectory()) -> String? {
        let folder = ClaudeNotes.projectsFolder(home: home).appendingPathComponent(ClaudeNotes.folderName(for: path)).path
        return FileManager.default.fileExists(atPath: folder) ? folder : nil
    }

    /// Python environments directly inside a folder whose scripts name its current path.
    static func pythonEnvironments(in folder: String, oldPath: String) -> [String] {
        let fileManager = FileManager.default
        return ((try? fileManager.contentsOfDirectory(atPath: folder)) ?? []).sorted().filter { name in
            let environment = (folder as NSString).appendingPathComponent(name)
            guard fileManager.fileExists(atPath: (environment as NSString).appendingPathComponent("pyvenv.cfg")) else { return false }
            let activate = (try? String(contentsOfFile: (environment as NSString).appendingPathComponent("bin/activate"), encoding: .utf8)) ?? ""
            return activate.contains(oldPath) || activate.contains(realPath(oldPath))
        }
    }

    /// A compose file at the top of a folder that doesn't set the project's name.
    static func composeFileWithoutName(in folder: String) -> String? {
        let env = (try? String(contentsOfFile: (folder as NSString).appendingPathComponent(".env"), encoding: .utf8)) ?? ""
        guard !env.contains("COMPOSE_PROJECT_NAME") else { return nil }
        for name in ["compose.yaml", "compose.yml", "docker-compose.yml", "docker-compose.yaml"] {
            guard let text = try? String(contentsOfFile: (folder as NSString).appendingPathComponent(name), encoding: .utf8) else { continue }
            let setsName = text.split(separator: "\n").contains { $0.hasPrefix("name:") }
            return setsName ? nil : name
        }
        return nil
    }

    // MARK: What was decided about it

    /// A path, or an item's id, in a folder that moved, or nil for one that's somewhere else. An
    /// item's id starts with its project, then `|`.
    static func renamed(_ name: String, from old: String, to new: String) -> String? {
        guard name.hasPrefix(old) else { return nil }
        let rest = name.dropFirst(old.count)
        return rest.isEmpty || rest.hasPrefix("/") || rest.hasPrefix("|") ? new + rest : nil
    }

    /// The cleanup decisions in force that name a folder that moved, with each as it should now be.
    static func movedDecisions(_ entries: [CurationEntry], from old: String, to new: String) -> [(old: CurationEntry, new: CurationEntry)] {
        func renamed(_ name: String?) -> String? { name.map { Self.renamed($0, from: old, to: new) ?? $0 } }
        return RuleSet(entries: entries).active.compactMap { entry in
            var moved = entry
            moved.glob = renamed(entry.glob)
            moved.node = renamed(entry.node)
            moved.source = renamed(entry.source)
            moved.target = renamed(entry.target)
            // A finding is its kind, then the path or the item.
            if let finding = entry.finding, let colon = finding.firstIndex(of: ":") {
                moved.finding = finding[...colon] + (renamed(String(finding[finding.index(after: colon)...])) ?? "")
            }
            return moved == entry ? nil : (entry, moved)
        }
    }
}

// MARK: - The arrangement after a move

extension Arrangement {
    /// With separate graphs, a main folder that's in none of them is only shown in the first. It isn't put
    /// in that one by a move, so it takes what its new folder gives it.
    func isInNoGraph(_ folder: String) -> Bool {
        saved.count > 1 && savedGraph(of: folder) == nil && placement[folder] == nil && !placement(of: folder).isLeftOut
    }

    /// Whether a project's place is in an area that isn't shown, because its folder is away or switched off.
    private func isPlacedAway(_ project: String) -> Bool { placement[project]?.areaID.map { area($0) == nil } ?? false }

    /// Whether an area is one that was made, or has a folder that's saved in a graph.
    private func isSaved(_ id: String) -> Bool { area(id).map { $0.isMade || $0.labelPaths.contains { savedGraph(of: $0) != nil } } ?? true }

    /// The arrangement after a folder moved on disk from `old` to `new`. Every project keeps its
    /// area or stays left out, and every graph keeps its areas. A main folder moved into a group
    /// loses its label; if that leaves its area with no label, the area becomes one made in Arrange.
    /// `restoring` is the move being undone: its label comes back, and the area made for it merges
    /// back into the label's area.
    func carried(from old: String, to new: String, restoring: MoveFixups? = nil) -> (arrangement: Arrangement, removedLabel: FolderLabel?, madeArea: String?) {
        func rebase(_ path: String) -> String { FolderMoves.renamed(path, from: old, to: new) ?? path }
        let oldIsMain = !old.contains("/")
        let newIsMain = !new.contains("/")
        var labels = self.labels
        var labelPaths = Dictionary(uniqueKeysWithValues: labels.map { ($0.path, $0.path) })
        var removedLabel: FolderLabel?
        if oldIsMain, let index = labels.firstIndex(where: { $0.path == old }) {
            if newIsMain {
                labels[index].path = new
                labelPaths[old] = new
            } else {
                removedLabel = labels.remove(at: index)
                labelPaths[old] = nil
            }
        }
        let before = placement(of: old)
        let isNobodys = removedLabel != nil && isInNoGraph(old)
        if newIsMain, !labels.contains(where: { $0.path == new }) {
            if var label = restoring?.removedLabel {
                label.path = new
                labels.append(label)
            } else {
                // A project leaving its group for the top level gets a label with its area's purpose.
                let purpose = before.areaID.flatMap(area)?.purpose ?? labels.first { $0.path == String(old.split(separator: "/").first ?? "") }?.purpose ?? .other
                labels.append(FolderLabel(path: new, purpose: purpose))
            }
        }

        var next = self
        next.labels = labels
        for index in next.saved.indices { next.saved[index].areaIDs = next.saved[index].areaIDs.map { labelPaths[$0] ?? $0 } }
        // Undo: back in the graph the area made for it is in by now, or the one it was in.
        let back = restoring?.removedLabel == nil ? nil : saved.first { graph in restoring?.madeArea.map(graph.areaIDs.contains) ?? false }?.id ?? restoring?.graph
        if next.savedGraph(of: new) == nil, let index = next.saved.firstIndex(where: { $0.id == back }) { next.saved[index].areaIDs.append(new) }
        next.projects = projects.map { project in
            ArrangeProject(path: rebase(project.path), nodes: project.nodes, remote: project.remote, hasOwnCommits: project.hasOwnCommits, worktreeOf: project.worktreeOf.map(rebase), isRepo: project.isRepo)
        }

        // An area from labels follows its labels. One left with none becomes an area made in Arrange.
        var areaMap: [String: String] = [:]
        var madeArea: String?
        let labelAreasAfter = next.labelAreas
        for info in labelAreas {
            // Folders that are in no graph can share it, and it isn't theirs.
            let graph = saved.count > 1 ? info.labelPaths.lazy.compactMap(savedGraph).first : nil
            let followed = Set(info.labelPaths.filter { graph == nil || savedGraph(of: $0) == graph }.compactMap { labelPaths[$0] })
            if let target = labelAreasAfter.first(where: { !followed.isDisjoint(with: $0.labelPaths) }) {
                areaMap[info.id] = target.id
            } else if projects(in: info.id).contains(where: { !(isNobodys && $0.path == old) && !isPlacedAway($0.path) }) || hasLeftOut(info.id) {
                let id = "area-" + Self.shortID()
                // One that's called after the folder isn't any more when that isn't in it.
                let isStranger = info.name.lowercased() == old.lowercased() && (isNobodys || before.areaID != info.id)
                next.arrangedAreas.append(ArrangedArea(id: id, name: isStranger ? next.unusedName(info.purpose.title) : info.name, purpose: info.purpose))
                areaMap[info.id] = id
                madeArea = id
            }
        }
        // Undo: the area made for the move merges back into the restored label's area.
        if let made = restoring?.madeArea, let label = restoring?.removedLabel,
           let target = labelAreasAfter.first(where: { $0.labelPaths.contains(new) || $0.labelPaths.contains(label.path) }),
           projects(in: made).allSatisfy({ $0.path == old }) || area(made)?.name.lowercased() == label.areaName.lowercased() {
            areaMap[made] = target.id
            next.arrangedAreas.removeAll { $0.id == made }
        }
        /// An area by its id or by one of its main folders. One that isn't here now keeps its name.
        func mapped(_ id: String) -> String { areaMap[id] ?? area(id).flatMap { areaMap[$0.id] } ?? labelPaths[id] ?? id }
        next.graphs = graphs.map { graph in
            var graph = graph
            var seen = Set<String>()
            // A folder that's in no graph can share an area with others now, and doesn't take them along.
            graph.areaIDs = graph.areaIDs.filter { id in !next.isSaved(mapped(id)) || isSaved(id) }.map(mapped).filter { seen.insert($0).inserted }
            // A main folder's tick for its notes goes with its name, and goes off when it's a main folder no more.
            graph.backup.notesFrom = graph.backup.notesFrom.compactMap { oldIsMain && $0 == old ? labelPaths[old] : $0 }
            return graph
        }

        // Placements: each project where it was. Saved only where that isn't where labels put it.
        let known = Set(projects.map(\.path))
        func mapped(_ value: Placement) -> Placement { (value.areaID ?? value.leftOutFrom).map { value.moved(to: labelPaths[$0] ?? mapped($0)) } ?? value }
        var placements = placement.filter { !known.contains($0.key) && $0.key != old }.mapValues(mapped)
        next.placement = [:]
        for project in projects {
            let path = rebase(project.path)
            if isNobodys, project.path == old { continue }
            // One that's where its folder's label puts it still is.
            if placement[project.path] == nil, project.path != old, labelPaths[project.mainFolder] != nil { continue }
            // Where it was counts too when it's only left out with its folder, or when its area isn't here now.
            var was = placement[project.path]?.areaID.map(Placement.area) ?? placement(of: project.path)
            // A main folder that's left out says whose it is by its label, which it's about to lose.
            if project.path == old, removedLabel?.isIncluded == false, project.worktreeOf == nil, let area = placement[old]?.areaID {
                was = .leftOut(reason: reasonToLeaveOut(old), from: area)
            } else if placement[project.path] == nil, was.isLeftOut, project.worktreeOf == nil, project.path == old, removedLabel != nil {
                // Only an area of its own graph: another can have one of that name.
                let graph = savedGraph(of: old)
                let own = saved.count > 1 ? labelAreas.filter { graph != nil && $0.labelPaths.contains { savedGraph(of: $0) == graph } } : labelAreas
                was = .leftOut(reason: reasonToLeaveOut(old), from: own.first { $0.name.lowercased() == removedLabel?.areaName.lowercased() }?.id ?? graph.map { _ in old })
            }
            // Left out only because its whole folder is: the person didn't choose that for this
            // project, so it takes whatever its new folder gives it.
            let oldMain = String(project.path.split(separator: "/").first ?? "")
            let main = String(path.split(separator: "/").first ?? "")
            if placement[project.path] == nil, project.path != oldMain, self.labels.first(where: { $0.path == oldMain })?.isIncluded == false {
                // What you decided about it stays with the graph that folder is in.
                if main != oldMain, let graph = savedGraph(of: oldMain), graph != savedGraph(of: main) { placements[path] = .area(oldMain) }
                continue
            }
            // One whose main folder is in no graph isn't put in the one of the others in its area.
            let isFree = saved.count > 1 && placement[project.path] == nil && !was.isLeftOut && savedGraph(of: oldMain) == nil
            let value = isFree ? .area(oldMain) : mapped(was)
            let fallback = next.defaultPlacement(of: path)
            if value.isLeftOut, fallback.isLeftOut, value.leftOutFrom == main || (value.leftOutFrom == nil && placement[project.path] == nil) { continue }
            if fallback != value || next.isPut(path, in: value) { placements[path] = value }
        }
        // Undo, unless it was put somewhere else or left out since. A main folder says the second by its label.
        if let place = restoring?.place, placement[old] == place.after, !oldIsMain || removedLabel?.isIncluded != place.isLeftOut { placements[new] = place.before }
        next.placement = placements
        let result = Arrangement(labels: next.labels, arrangedAreas: next.arrangedAreas, placement: next.placement, graphs: next.graphs, projects: next.projects, saved: next.saved)
        return (result, removedLabel, madeArea.flatMap { id in result.arrangedAreas.contains { $0.id == id } ? id : nil })
    }
}
