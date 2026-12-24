import SwiftUI

enum AskState: Equatable {
    case running
    case ready(Answers.Search)
    case failed(String)
}

/// One question to the map.
struct AskSession: Equatable {
    let id = UUID()
    let question: String
    /// The one project it's asked in, or nil for all of them.
    var project: String?
    var answer: AskState = .running
    /// Whether the projects are still being brought up to date, which can change the answer.
    var isCatchingUp = true
}

/// The right-hand panel for an answer: what a search finds, and which of it is noise.
struct AnswerPanel: View {
    @Binding var session: AskSession
    let open: (String) -> Void
    let askEverywhere: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("What a search finds").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                Text(session.question)
                    .font(.headline)
                    .lineLimit(3)
                    .textSelection(.enabled)
                if let project = session.project {
                    HStack(spacing: 8) {
                        Text("Only in \(project)").font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Button("All Projects", action: askEverywhere)
                            .buttonStyle(SoftButtonStyle())
                            .help("Ask the same in every project")
                    }
                }
                summary
            }
            .padding(14)
            Rectangle().fill(Palette.hairline).frame(height: 1)
            results
        }
    }

    @ViewBuilder
    private var summary: some View {
        switch session.answer {
        case .running:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Searching…").foregroundStyle(.secondary)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .ready(let outcome):
            VStack(alignment: .leading, spacing: 6) {
                Text(countLine(outcome)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(outcome.notes, id: \.self) { note in
                    Label(note, systemImage: "clock").font(.caption).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
                }
                noiseChips(outcome)
                if session.isCatchingUp {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Checking for newer code…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func countLine(_ outcome: Answers.Search) -> String {
        let count = outcome.items.count
        return count == 0 ? "Nothing has a name like that." : "Found by name, best first: \(count.formatted())"
    }

    private func noiseChips(_ outcome: Answers.Search) -> some View {
        let generated = outcome.items.filter(\.isGenerated).count
        return HStack(spacing: 6) {
            if generated > 0 { Tag(text: "\(generated) generated", colour: Palette.gold) }
            if generated == 0, !outcome.items.isEmpty {
                Tag(text: "No noise found", colour: Palette.jade)
            }
        }
    }

    @ViewBuilder
    private var results: some View {
        if case .ready(let outcome) = session.answer, !outcome.items.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(outcome.items) { item in
                        row(item)
                    }
                }
                .padding(8)
            }
            .scrollBounceBehavior(.basedOnSize)
        } else {
            Spacer(minLength: 0)
        }
    }

    private func row(_ item: AnswerItem) -> some View {
        Button {
            open(item.id)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.label)
                        .font(.system(.callout, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.path + (item.location.isEmpty ? "" : " " + item.location))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if item.isGenerated { Tag(text: "Generated", colour: Palette.gold) }
            }
            .opacity(item.isGenerated ? 0.75 : 1)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Show it on the map")
    }
}

private struct Tag: View {
    let text: String
    let colour: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(colour)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(colour.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
            .fixedSize()
    }
}
