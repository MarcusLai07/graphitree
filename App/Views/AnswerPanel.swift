import SwiftUI

struct AskOutcome: Equatable, Sendable {
    let items: [AnswerItem]
}

enum AskState: Equatable {
    case running
    case ready(AskOutcome)
    case failed(String)
}

/// One question to the map.
struct AskSession: Equatable {
    let id = UUID()
    let question: String
    var answer: AskState = .running
}

/// The right-hand panel for an answer: what a search finds, and which of it is noise.
struct AnswerPanel: View {
    @Binding var session: AskSession
    let open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text("What a search finds").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                Text(session.question)
                    .font(.headline)
                    .lineLimit(3)
                    .textSelection(.enabled)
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
                noiseChips(outcome)
            }
        }
    }

    private func countLine(_ outcome: AskOutcome) -> String {
        let count = outcome.items.count
        return count == 0 ? "Nothing has a name like that." : "Found by name, best first: \(count.formatted())"
    }

    private func noiseChips(_ outcome: AskOutcome) -> some View {
        let generated = outcome.items.filter(\.isGenerated).count
        let missing = outcome.items.filter { $0.isMissingFile && !$0.isGenerated }.count
        let hidden = outcome.items.filter(\.isHidden).count
        return HStack(spacing: 6) {
            if generated > 0 { Tag(text: "\(generated) generated", colour: Palette.gold) }
            if missing > 0 { Tag(text: "\(missing) from missing files", colour: Palette.gold) }
            if hidden > 0 { Tag(text: "\(hidden) hidden by your rules", colour: .secondary) }
            if generated + missing + hidden == 0, !outcome.items.isEmpty {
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
            if let nodeID = item.nodeID { open(nodeID) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.label)
                        .font(.system(.callout, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(item.path.isEmpty ? "No source file" : item.path + (item.location.isEmpty ? "" : " " + item.location))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if item.isGenerated {
                    Tag(text: "Generated", colour: Palette.gold)
                } else if item.isMissingFile {
                    Tag(text: "Missing", colour: Palette.gold)
                }
                if item.isHidden { Tag(text: "Hidden", colour: .secondary) }
            }
            .opacity(item.isNoise || item.isHidden ? 0.75 : 1)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.nodeID == nil)
        .help(item.nodeID == nil
            ? "It's not on the map."
            : "Show it on the map")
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
