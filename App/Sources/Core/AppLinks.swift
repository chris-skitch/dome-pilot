import SwiftUI

/// The app's pages on the web: guides, the privacy policy, the source code, and where to report a problem.
enum AppLinks {
    static let guides = URL(string: "https://chris-skitch.github.io/dome-pilot/")!
    static let gettingStarted = URL(string: "https://chris-skitch.github.io/dome-pilot/getting-started")!
    static let troubleshooting = URL(string: "https://chris-skitch.github.io/dome-pilot/troubleshooting")!
    static let privacy = URL(string: "https://chris-skitch.github.io/dome-pilot/privacy")!
    static let sourceCode = URL(string: "https://github.com/chris-skitch/dome-pilot")!
    static let reportProblem = URL(string: "https://github.com/chris-skitch/dome-pilot/issues/new/choose")!
}

/// A row that opens one of the app's web pages in the browser.
struct WebLinkRow: View {
    let title: LocalizedStringKey
    let symbol: String
    let url: URL
    let identifier: String

    var body: some View {
        Link(destination: url) {
            HStack {
                Label(title, systemImage: symbol)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityHint(Text("Opens in your browser"))
        .accessibilityIdentifier(identifier)
    }
}
