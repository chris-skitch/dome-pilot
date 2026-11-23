import SwiftUI
import DomeProtocol

enum LibrarySection: String, CaseIterable, Identifiable {
    case actions, sounds, sequences

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .actions: "Actions"
        case .sounds: "Sounds"
        case .sequences: "Sequences"
        }
    }
}

/// The "Actions" tab: things your model can do, sounds it can make, and your own sequences.
struct LibraryScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            Group {
                if let connection = model.active {
                    LibraryContent(connection: connection)
                } else {
                    NoConnectionView()
                }
            }
            .background(Theme.background)
            .navigationTitle("Actions")
            .navigationBarTitleDisplayMode(.inline)
            .stopToolbar()
        }
        .errorBanner()
    }
}

private struct LibraryContent: View {
    @Environment(AppModel.self) private var model
    let connection: UnitConnection
    @State private var section: LibrarySection = .actions
    @State private var pending: PendingRun?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Show", selection: $section) {
                ForEach(LibrarySection.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, Theme.spacing)
            .padding(.vertical, 10)
            .accessibilityIdentifier("library.section")

            VStack(spacing: 10) {
                ConnectionNotice(connection: connection)
                RunningBanner(connection: connection)
            }
            .padding(.horizontal, Theme.spacing)
            .padding(.bottom, 6)

            switch section {
            case .actions: ActionsSection(connection: connection, request: request)
            case .sounds: SoundsSection(connection: connection)
            case .sequences: SequencesSection(connection: connection, request: request)
            }
        }
        .travelConfirmation(pending: $pending) { connection.begin($0) }
    }

    private func request(_ run: PendingRun) {
        LibraryHaptics.tap(model.settings.haptics)
        if model.needsTravelConfirmation(run) {
            pending = run
        } else {
            connection.begin(run)
        }
    }
}
