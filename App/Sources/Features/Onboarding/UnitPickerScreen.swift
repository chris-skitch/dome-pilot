import SwiftUI
import DomeProtocol

/// Shown when models are saved but none is connected: the saved models as big cards.
/// Connects to the last one by itself when it is nearby, and hosts the same setup steps
/// for "Add another model" and "Pair again".
struct UnitPickerScreen: View {
    @Environment(AppModel.self) private var model
    @State private var context = SetupContext(purpose: .addAnother)

    var body: some View {
        @Bindable var context = context
        NavigationStack(path: $context.path) {
            PickerHomeScreen()
                .navigationDestination(for: SetupStep.self) { SetupStepView(step: $0) }
        }
        .environment(context)
        .onAppear {
            context.attach(model)
            SetupPairingNeeds.shared.attach(model)
        }
        // The list of models scans for as long as it is shown. Back on the list, make sure
        // scanning is on, whatever order SwiftUI runs this and the list's own `.task` in
        // (beginning is idempotent; ending here could race the list's begin).
        .onChange(of: context.path.isEmpty) { _, empty in
            if empty { context.beginScanning() }
        }
        .onDisappear { context.endScanning() }
    }
}

/// The list of saved models.
struct PickerHomeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(SetupContext.self) private var context
    @Environment(\.scenePhase) private var scenePhase

    enum AutoConnect: Equatable {
        case idle
        case looking(SavedUnit)
        case connecting(SavedUnit)
    }

    @State private var autoConnect = AutoConnect.idle
    @State private var appeared = Date()
    @State private var lookedLongEnough = false
    @State private var access: SetupNetworkAccess = .allowed
    @State private var forgetting: SavedUnit?

    private var needs: SetupPairingNeeds { SetupPairingNeeds.shared }
    private var savedUnits: [SavedUnit] { model.units.filter { !$0.isDemo } }

    var body: some View {
        SetupScaffold {
            VStack(alignment: .leading, spacing: 6) {
                Text("Your models")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("picker.title")
                Text(savedUnits.count == 1 ? String(localized: "Tap your model to connect.")
                                           : String(localized: "Tap a model to connect."))
                    .foregroundStyle(.secondary)
            }
            if access == .denied {
                SetupCard {
                    Label {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Dome Pilot isn't allowed to look on your Wi-Fi").font(.headline)
                            Text("Turn on Local Network for Dome Pilot in Settings, then come back.")
                                .font(.subheadline).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Open Settings") { setupOpenAppSettings() }
                                .font(.headline)
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("picker.openSettings")
                        }
                    } icon: {
                        Image(systemName: "wifi.exclamationmark").foregroundStyle(Theme.amber)
                    }
                }
                .accessibilityIdentifier("picker.denied")
            } else if access == .noWiFi {
                SetupCard {
                    Label("This \(SetupDevice.name) isn't on Wi-Fi. Join your home Wi-Fi in Settings to find your models.",
                          systemImage: "wifi.slash")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("picker.noWiFi")
            }
            if autoConnect != .idle { autoConnectBanner }
            if savedUnits.isEmpty {
                emptyState
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 16, alignment: .top)],
                          alignment: .leading, spacing: 16) {
                    ForEach(Array(savedUnits.enumerated()), id: \.element.id) { index, unit in
                        PickerUnitCard(unit: unit, index: index, status: status(of: unit),
                                       needsPairing: needs.needsPairing(unit),
                                       connect: { connect(unit) },
                                       pairAgain: { pairAgain(unit) },
                                       homeWiFi: { homeWiFi(unit) },
                                       direct: { connectDirectly(unit) },
                                       forget: { forgetting = unit })
                    }
                }
            }
        } actions: {
            Button {
                cancelAutoConnect()
                context.purpose = .addAnother
                context.push(.finding)
            } label: {
                Label("Add another model", systemImage: "plus")
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("picker.addAnother")
            SetupLinkButton(String(localized: "Try the demo"), identifier: "picker.demo") {
                cancelAutoConnect()
                model.connectDemo()
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .alert(forgetting.map { String(localized: "Forget \($0.name)?") } ?? "",
                            isPresented: Binding(get: { forgetting != nil }, set: { if !$0 { forgetting = nil } }),
                            presenting: forgetting) { unit in
            Button("Forget \(unit.name)", role: .destructive) {
                cancelAutoConnect()
                needs.clear(unit.uuid)
                Task { await model.forget(unit) }
            }
            .accessibilityIdentifier("picker.forgetConfirm")
            Button("Keep it", role: .cancel) {}
        } message: { _ in
            Text("This \(SetupDevice.name) will stop remembering it. To use it again, you'll set it up again with its pair button.")
        }
        .task {
            context.beginScanning()
            appeared = Date()
            access = await SetupNetworkCheck.check(model: model)
            await runAutoConnect()
        }
        .task {
            try? await Task.sleep(for: .seconds(model.beaconAvailable ? 5 : 18))
            lookedLongEnough = true
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { access = await SetupNetworkCheck.check(model: model) }
            }
        }
    }

    // MARK: Status

    private func status(of unit: SavedUnit) -> PickerUnitCard.Status {
        // One state per card: while this model is being connected, that is all it says.
        if autoConnect == .connecting(unit) || model.active?.unit.uuid == unit.uuid { return .connecting }
        if let seen = model.discovered.first(where: { $0.uuid == unit.uuid }) {
            if needs.failedThisLaunch.contains(unit.uuid) { return .failedLastTime }
            return seen.directMode ? .readyDirect : .ready
        }
        return lookedLongEnough ? .notFound : .looking
    }

    // MARK: Auto-connect

    private var autoConnectBanner: some View {
        let (title, unitName): (String, String) = switch autoConnect {
        case .looking(let unit): (String(localized: "Looking for \(unit.name)…"), unit.name)
        case .connecting(let unit): (String(localized: "Connecting to \(unit.name)…"), unit.name)
        case .idle: ("", "")
        }
        return SetupCard {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.large)
                Text(title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("picker.autoConnect")
                Spacer(minLength: 8)
                Button("Cancel") { cancelAutoConnect() }
                    .font(.headline)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("picker.autoConnectCancel")
                    .accessibilityLabel(Text("Don't connect to \(unitName)"))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .strokeBorder(Theme.cobalt.opacity(0.5), lineWidth: 1.5))
    }

    /// Once per launch: if the last used model shows up within a few seconds, connect to it,
    /// after a short visible pause that can be cancelled.
    private func runAutoConnect() async {
        if model.environment.isSimulated, SetupTestHooks.noAutoConnect { return }
        guard !needs.autoConnectDone, let last = model.lastUsedUnit, !last.isDemo, !needs.needsPairing(last) else { return }
        needs.autoConnectDone = true
        autoConnect = .looking(last)
        let deadline = Date().addingTimeInterval(model.beaconAvailable ? 6 : 18)
        while Date() < deadline {
            guard autoConnect == .looking(last), !Task.isCancelled else { return }
            if model.discovered.contains(where: { $0.uuid == last.uuid }) {
                autoConnect = .connecting(last)
                try? await Task.sleep(for: .seconds(2))
                guard autoConnect == .connecting(last), !Task.isCancelled else { return }
                autoConnect = .idle
                model.connect(to: last)
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        if autoConnect == .looking(last) { autoConnect = .idle }
    }

    private func cancelAutoConnect() {
        autoConnect = .idle
    }

    // MARK: Actions

    private func connect(_ unit: SavedUnit) {
        // Already being connected: keep showing the progress, don't start again.
        if autoConnect == .connecting(unit) || model.active?.unit.uuid == unit.uuid { return }
        cancelAutoConnect()
        if needs.needsPairing(unit) {
            pairAgain(unit)
        } else {
            model.connect(to: unit)
        }
    }

    private func pairAgain(_ unit: SavedUnit) {
        cancelAutoConnect()
        context.purpose = .pairAgain(unit)
        context.push(.finding)
    }

    /// A saved model switched to direct mode (yellow light): join its own network and
    /// connect, without setting it up again. If the network can't be joined from here,
    /// the guided steps take over.
    private func connectDirectly(_ unit: SavedUnit) {
        cancelAutoConnect()
        autoConnect = .connecting(unit)
        let coordinator = context.coordinator
        Task {
            do {
                try await coordinator.joinDirectModeHotspot()
                guard autoConnect == .connecting(unit) else { return }
                autoConnect = .idle
                model.connect(to: unit, at: ProtocolConstants.directModeHost)
            } catch {
                guard autoConnect == .connecting(unit) else { return }
                autoConnect = .idle
                context.purpose = .pairAgain(unit)
                context.push(.directRoute)
            }
        }
    }

    private func homeWiFi(_ unit: SavedUnit) {
        cancelAutoConnect()
        context.purpose = .pairAgain(unit)
        context.push(.wifiSetup(.savedModel(name: unit.name, uuid: unit.uuid)))
    }

    private var emptyState: some View {
        SetupCard {
            Text("No models yet").font(.headline)
            Text("Tap \u{201C}Add another model\u{201D} to set one up, or try the demo.")
                .foregroundStyle(.secondary)
        }
        .accessibilityIdentifier("picker.empty")
    }
}

/// One saved model: name, whether it is nearby, when it was last used.
struct PickerUnitCard: View {
    enum Status { case looking, ready, readyDirect, notFound, connecting, failedLastTime }

    let unit: SavedUnit
    let index: Int
    let status: Status
    let needsPairing: Bool
    let connect: () -> Void
    let pairAgain: () -> Void
    let homeWiFi: () -> Void
    let direct: () -> Void
    let forget: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 8) {
                Button(action: connect) {
                    HStack(spacing: 16) {
                        SetupModelGlyph(light: light)
                            .frame(width: 60, height: 70)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(unit.name)
                                .font(.title2.bold())
                                .foregroundStyle(.primary)
                            HStack(spacing: 6) {
                                Circle().fill(statusColour).frame(width: 10, height: 10)
                                Text(statusText)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                            Text(lastUsedText)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(unit.name). \(statusText). \(lastUsedText)"))
                .accessibilityHint(needsPairing ? Text("Starts pairing again") : Text("Connects to your model"))
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("picker.card.\(index)")

                Menu {
                    if !needsPairing {
                        Button { pairAgain() } label: { Label("Pair again", systemImage: "link") }
                            .accessibilityIdentifier("picker.menuPairAgain")
                    }
                    Button { direct() } label: { Label("Connect directly", systemImage: "dot.radiowaves.left.and.right") }
                        .accessibilityIdentifier("picker.menuDirect")
                    Button { homeWiFi() } label: { Label("Put it on my home Wi-Fi", systemImage: "wifi") }
                        .accessibilityIdentifier("picker.menuHomeWiFi")
                    Button(role: .destructive) { forget() } label: { Label("Forget this model", systemImage: "trash") }
                        .accessibilityIdentifier("picker.forget")
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title2)
                        .frame(width: 44, height: 44)
                        .foregroundStyle(Theme.cobalt)
                }
                .accessibilityLabel(Text("More for \(unit.name)"))
                .accessibilityIdentifier("picker.more.\(index)")
            }

            if needsPairing {
                Text("\(unit.name) doesn't recognise this \(SetupDevice.name) any more. Pair it again with its pair button.")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Pair again", action: pairAgain)
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("picker.pairAgain.\(index)")
            } else if status == .connecting {
                Button(action: connect) {
                    HStack(spacing: 10) {
                        ProgressView().tint(.white)
                        Text("Connecting…")
                    }
                }
                .buttonStyle(PrimaryButtonStyle(tint: Theme.cobalt.opacity(0.75)))
                .accessibilityLabel(Text("Connecting to \(unit.name)"))
                .accessibilityIdentifier("picker.connect.\(index)")
            } else {
                Button(action: connect) {
                    Text(status == .notFound ? "Try to connect" : status == .failedLastTime ? "Try again" : "Connect")
                }
                .buttonStyle(PrimaryButtonStyle(tint: status == .notFound ? Theme.cobalt.opacity(0.75) : Theme.cobalt))
                .accessibilityIdentifier("picker.connect.\(index)")
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
    }

    private var light: SetupLight {
        if needsPairing { return .blue }
        switch status {
        case .ready, .connecting: return .green
        case .readyDirect: return .yellow
        case .looking, .notFound, .failedLastTime: return .off
        }
    }

    private var statusColour: Color {
        if needsPairing { return Theme.amber }
        switch status {
        case .ready, .readyDirect: return Theme.good
        case .connecting: return Theme.cobalt
        case .looking, .notFound: return Color(uiColor: .systemGray2)
        case .failedLastTime: return Theme.amber
        }
    }

    private var statusText: String {
        if needsPairing { return String(localized: "Needs pairing again") }
        switch status {
        case .looking: return String(localized: "Looking for it…")
        case .ready: return String(localized: "Ready")
        case .readyDirect: return String(localized: "Ready (connected directly)")
        case .notFound: return String(localized: "Not seen yet. Is it switched on? If its back light is yellow, tap ⋯ and choose Connect directly.")
        case .failedLastTime: return String(localized: "Couldn't connect last time")
        case .connecting: return String(localized: "Connecting…")
        }
    }

    private var lastUsedText: String {
        guard let date = unit.lastConnected else { return String(localized: "Not used yet") }
        return String(localized: "Last used \(date.formatted(.relative(presentation: .named)))")
    }
}
