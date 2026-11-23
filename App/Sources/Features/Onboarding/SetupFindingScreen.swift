import SwiftUI

/// "Looking for your model on your Wi-Fi…": results as they appear, and after a while
/// clear choices instead of an endless spinner.
struct SetupFindingScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(SetupContext.self) private var context
    @Environment(\.scenePhase) private var scenePhase

    /// Nil while the first check runs.
    @State private var access: SetupNetworkAccess?
    @State private var startedAt = Date()
    @State private var waitedLongEnough = false
    @State private var showChoicesAnyway = false

    private var results: [SetupFoundModel] { context.candidates(in: model) }
    private var showChoices: Bool {
        access == .noWiFi || (results.isEmpty ? waitedLongEnough : showChoicesAnyway)
    }
    private var pairAgainName: String? {
        if case .pairAgain(let unit) = context.purpose { unit.name } else { nil }
    }

    var body: some View {
        SetupScaffold {
            if access == .denied {
                SetupNetworkDeniedCard()
            } else {
                searchingHeader
                if access == .noWiFi { noWiFiNotice }
                if !results.isEmpty { resultsList }
                if !results.isEmpty && !showChoicesAnyway {
                    SetupLinkButton(String(localized: "Don't see your model?"), identifier: "onboarding.notMine") {
                        withAnimation { showChoicesAnyway = true }
                    }
                }
                if showChoices { choices }
                if results.isEmpty { SetupSwitchOnCard() }
            }
        } actions: {
            actions
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .setupBackButton { context.pop() }
        .animation(.default, value: results)
        .animation(.default, value: showChoices)
        .task {
            context.beginScanning()
            startedAt = Date()
            await refreshAccess()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                // The slower sweep needs longer when the quick method is unavailable.
                let limit: TimeInterval = model.beaconAvailable ? 10 : 26
                if !waitedLongEnough, Date().timeIntervalSince(startedAt) >= limit {
                    waitedLongEnough = true
                }
                if access == .denied, scenePhase == .active,
                   Int(Date().timeIntervalSince(startedAt)) % 3 == 0 {
                    await refreshAccess()
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshAccess() } }
        }
    }

    // MARK: Parts

    private var searchingHeader: some View {
        VStack(spacing: 16) {
            SetupSearchingPulse()
                .scaleEffect(showChoices ? 0.6 : 1)
                .frame(height: showChoices ? 90 : 150)
            Group {
                if results.count == 1, let found = results.first {
                    Text("Found \(found.name)")
                } else if results.count > 1 {
                    Text("Found more than one model")
                } else if let pairAgainName {
                    Text("Looking for \(pairAgainName) on your Wi-Fi…")
                } else {
                    Text("Looking for your model on your Wi-Fi…")
                }
            }
            .font(.title2.bold())
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("onboarding.lookingTitle")
            Text(results.isEmpty
                 ? String(localized: "Keep your model switched on and close by. This usually takes a few seconds.")
                 : (results.count == 1 ? String(localized: "Is this your model?") : String(localized: "Tap yours.")))
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var noWiFiNotice: some View {
        SetupCard {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("This \(SetupDevice.name) isn't on Wi-Fi").font(.headline)
                    Text("Join your home Wi-Fi in Settings, or connect to your model directly with one of the choices below.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "wifi.slash").foregroundStyle(Theme.amber)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("onboarding.noWiFi")
    }

    private var resultsList: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(results.enumerated()), id: \.element) { index, found in
                SetupFoundCard(found: found) { context.choose(found) }
                    .accessibilityIdentifier("onboarding.found.\(index)")
            }
        }
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(results.isEmpty ? String(localized: "Can't find it? Choose one:") : String(localized: "Other ways to connect"))
                .font(.title3.bold())
                .padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding.choicesTitle")
            SetupChoiceRow(title: String(localized: "My model isn't on my Wi-Fi yet"),
                           detail: String(localized: "Set it up with a code it reads from this screen"),
                           symbol: "qrcode", identifier: "onboarding.choice.wifi") {
                context.push(.wifiSetup(.fresh))
            }
            SetupChoiceRow(title: String(localized: "Connect directly instead"),
                           detail: String(localized: "Your model makes its own Wi-Fi network for this \(SetupDevice.name)"),
                           symbol: "point.3.connected.trianglepath.dotted", identifier: "onboarding.choice.direct") {
                context.push(.directRoute)
            }
            SetupChoiceRow(title: String(localized: "Type its address"),
                           detail: String(localized: "If you know it, for example 192.168.1.50"),
                           symbol: "keyboard", identifier: "onboarding.choice.address") {
                context.push(.manualEntry)
            }
            SetupCard {
                Text("Things to check").font(.headline)
                SetupTip(text: String(localized: "Is this \(SetupDevice.name) on the same Wi-Fi as your model?"))
                SetupTip(text: String(localized: "Is it a 2.4 GHz network? Your model can't use 5 GHz."))
                SetupTip(text: String(localized: "Is the back light on your model's dome green? Green means it's on your home Wi-Fi."))
            }
            .accessibilityIdentifier("onboarding.troubleshooting")
            Link(destination: AppLinks.troubleshooting) {
                Label("More help on the web", systemImage: "book")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .accessibilityHint(Text("Opens in your browser"))
            .accessibilityIdentifier("onboarding.moreHelp")
        }
    }

    @ViewBuilder
    private var actions: some View {
        if access == .denied {
            Button("Open Settings") { setupOpenAppSettings() }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding.openSettings")
            SetupLinkButton(String(localized: "Check again"), identifier: "onboarding.checkAgain") {
                Task { await refreshAccess() }
            }
        } else if results.count == 1, !showChoicesAnyway, let found = results.first {
            Button {
                context.choose(found)
            } label: {
                Text(found.alreadySaved ? "Connect to \(found.name)" : "Set up \(found.name)")
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("onboarding.useFound")
        }
    }

    // MARK: Permission

    /// The first check can read as "denied" while iOS's own prompt is still on screen, so
    /// a denial is only believed when it is seen twice with the app in front.
    private func refreshAccess() async {
        var result = await SetupNetworkCheck.check(model: model)
        if result == .denied {
            try? await Task.sleep(for: .seconds(1.5))
            guard scenePhase == .active else { return }
            result = await SetupNetworkCheck.check(model: model)
        }
        if result != access {
            access = result
            if result == .allowed { startedAt = Date(); waitedLongEnough = false }
        }
    }
}

/// One model found on the network.
struct SetupFoundCard: View {
    let found: SetupFoundModel
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                SetupModelGlyph(light: found.directMode ? .yellow : .green)
                    .frame(width: 54, height: 62)
                VStack(alignment: .leading, spacing: 4) {
                    Text(found.name)
                        .font(.title3.bold())
                        .foregroundStyle(.primary)
                    Text(statusText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.headline)
                    .foregroundStyle(Theme.cobalt)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
                .strokeBorder(Theme.cobalt.opacity(0.5), lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(found.name). \(statusText)"))
        .accessibilityAddTraits(.isButton)
    }

    private var statusText: String {
        if found.alreadySaved { return String(localized: "Already set up on this \(SetupDevice.name)") }
        return found.directMode
            ? String(localized: "Making its own Wi-Fi network (back light yellow)")
            : String(localized: "On your Wi-Fi (back light green)")
    }
}
