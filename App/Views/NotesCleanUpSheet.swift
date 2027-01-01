import SwiftUI

/// Going through a project's notes again, in a session of the person's AI tool: what the session does
/// with them, and the ways to start it. Graphitree changes no note here.
struct NotesCleanUpSheet: View {
    @Environment(AppModel.self) private var model
    let item: Item
    /// Sets the date of the clean-up without a session.
    let mark: () -> Void
    let close: () -> Void

    struct Item: Identifiable {
        /// The folder in `notes/`.
        let place: String
        /// Nil for the general notes.
        let project: String?
        let count: Int
        let due: CleanUpDue
        /// Where the session starts, by its full path, and where the notes are.
        let path: String, folder: URL
        let command: String?
        var id: String { place }

        var prompt: String { NotesCleanUp.prompt(project: project, folder: folder, command: command) }
    }

    @State private var showsPrompt = UserDefaults.standard.bool(forKey: "cleanUpPrompt")
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(NotesPage.cleanUpTitle(item.project)).font(.headline)
                Text(NotesPage.cleanUpIntro).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let why = item.due.words { Text(why).font(.callout).foregroundStyle(Palette.gold) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let failure { Text(failure).foregroundStyle(Palette.coral).fixedSize(horizontal: false, vertical: true) }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What the session does with you").font(.subheadline.weight(.semibold))
                        NumberedSteps(steps: NotesPage.cleanUpSteps(item.project, notes: item.count))
                    }
                    PromptText(prompt: item.prompt, isShown: $showsPrompt)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(Palette.hairline).frame(height: 1)
            ClaudeStartButtons(
                prompt: item.prompt, folder: item.path, place: item.project == nil ? "your projects folder" : "this project",
                sessionName: NotesCleanUp.sessionName(item.project), script: "graphitree-notes-clean-up",
                mark: ("Mark as Cleaned Up", "They need no session, or they were cleaned up already", { mark(); close() }),
                // One change to the notes at a time: a second one wouldn't be made.
                canMark: !model.notes.isWorking,
                cancel: close, started: close, failed: { failure = $0 }
            )
            .padding(14)
        }
        .frame(width: 660, height: 430)
        .background(Palette.panel)
    }
}
