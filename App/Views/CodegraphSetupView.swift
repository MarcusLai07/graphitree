import SwiftUI

/// The install screen: what codegraph is, and getting it.
struct CodegraphSetupView: View {
    let state: AppModel.CodegraphState
    let install: () -> Void
    let notNow: () -> Void

    var body: some View {
        FirstRunPage(
            title: "Get codegraph",
            detail: "codegraph reads your code into an index on this Mac, which Graphitree shows and your AI tools ask. It's free and open source, by Colby Mchenry. Graphitree downloads version \(CodegraphSetup.version) (60 MB) from GitHub, checks it, and keeps it in its own folder."
        ) {
            switch state {
            case .installing(let step):
                FirstRunCard(symbol: "shippingbox", title: Self.title(of: step), detail: "It carries on if you leave this screen.") {
                    ProgressView().controlSize(.small).padding(.top, 6)
                }
            case .failed(let problem):
                FirstRunCard(symbol: "exclamationmark.triangle", title: "codegraph didn't install", detail: problem, isProblem: true) {
                    installButton("Try Again")
                }
            case .missing, .ready:
                installButton("Install")
            }
            NotNowRow(notNow: notNow)
        }
    }

    private func installButton(_ title: String) -> some View {
        Button(title, action: install)
            .buttonStyle(GoldButtonStyle())
            .keyboardShortcut(.defaultAction)
    }

    private static func title(of step: CodegraphSetup.Step) -> String {
        switch step {
        case .downloading: "Downloading codegraph"
        case .checking: "Checking the download"
        case .unpacking: "Unpacking codegraph"
        }
    }
}
