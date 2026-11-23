import SwiftUI
import UIKit
import DomeProtocol
import DomeSession

/// The "Settings" tab.
struct SettingsScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationStack {
            Group {
                if let connection = model.active {
                    SettingsContent(connection: connection)
                } else {
                    NoConnectionView()
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .stopToolbar()
        }
        .errorBanner()
    }
}

private struct SettingsContent: View {
    @Environment(AppModel.self) private var model
    let connection: UnitConnection
    @State private var confirmPowerOff = false

    var body: some View {
        @Bindable var model = model
        List {
            if connection.isDemo { demoSection }
            if !connection.isConnected {
                Section { ConnectionNotice(connection: connection).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            yourModelSection
            controllerSection
            senseSection
            drivingSection(settings: $model.settings)
            if !connection.isDemo { devicesSection }
            switchSection
            if !connection.isDemo { powerSection }
            helpSection
            aboutSection
        }
        .tabBarScrollClearance()
        .accessibilityIdentifier("settings.list")
        .alert("Turn off your model?", isPresented: $confirmPowerOff) {
            Button("Turn off", role: .destructive) { powerOff() }
                .accessibilityIdentifier("settings.confirmPowerOff")
            Button("Keep it on", role: .cancel) {}
        } message: {
            Text("It will switch off completely. You'll need to switch it back on by hand.")
        }
    }

    // MARK: Demo

    private var demoSection: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("You're using the demo model").font(.headline)
                    Text("It's pretend, so nothing here controls a real model. Turning off and the list of devices aren't available.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "play.rectangle.fill").foregroundStyle(Theme.cobalt)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("settings.demoNote")
        }
    }

    // MARK: Your model

    private var yourModelSection: some View {
        Section("Your model") {
            NavigationLink {
                RenameView(connection: connection)
            } label: {
                LabeledContent("Name", value: connection.robot.name ?? connection.unit.name)
            }
            .disabled(!connection.isConnected)
            .accessibilityIdentifier("settings.name")

            LabeledContent("Battery") {
                HStack(spacing: 8) {
                    BatteryBadge(state: connection.robot)
                    if let text = chargingText { Text(text).font(.subheadline).foregroundStyle(.secondary) }
                }
            }

            LabeledContent("Connection") { ConnectionPill(state: connection.connection) }

            if let version = connection.robot.firmwareVersion {
                LabeledContent("Software version", value: "\(version)")
                    .accessibilityIdentifier("settings.version")
            }

            if connection.robot.hasError, let problem = connection.robot.error {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your model reports a problem").font(.headline)
                        Text(problem).font(.subheadline).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.amber)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.error")
            }
        }
    }

    private var chargingText: String? {
        switch connection.robot.charging {
        case .charging: String(localized: "Charging")
        case .full: String(localized: "Fully charged")
        default: nil
        }
    }

    // MARK: Sound and senses

    private var senseSection: some View {
        Section("Sound and senses") {
            RemoteToggleRow(
                title: "Mute", explanation: "Stops your model making any sound.",
                current: connection.robot.mute ?? false, enabled: connection.isConnected,
                identifier: "settings.mute") { on in
                    await connection.setMute(on)
                    return connection.robot.mute == on
                }
            RemoteToggleRow(
                title: "Face detection", explanation: "Your model notices when someone is in front of it.",
                current: connection.robot.faceDetection ?? false, enabled: connection.isConnected,
                identifier: "settings.faceDetection") { on in
                    await connection.setFaceDetection(on)
                    return connection.robot.faceDetection == on
                }
            RemoteToggleRow(
                title: "Voice recognition", explanation: "Your model reacts when you talk to it.",
                current: connection.robot.voiceRecognition ?? false, enabled: connection.isConnected,
                identifier: "settings.voiceRecognition") { on in
                    await connection.setVoiceRecognition(on)
                    return connection.robot.voiceRecognition == on
                }
        }
    }

    // MARK: Driving

    private func drivingSection(settings: Binding<AppSettings>) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Top speed")
                    Spacer()
                    Text("\(Int((model.settings.effectiveSpeedLimit * 100).rounded()))%")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Slider(value: settings.speedLimit, in: 0.1...1.0, step: 0.05) {
                    Text("Top speed")
                } minimumValueLabel: {
                    Image(systemName: "tortoise.fill").accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "hare.fill").accessibilityHidden(true)
                }
                .accessibilityValue("\(Int((settings.wrappedValue.speedLimit * 100).rounded())) percent")
                .accessibilityIdentifier("settings.speed")
                if model.settings.gentleMode {
                    Text("Gentle mode is on, so your model won't go faster than \(Int(AppSettings.gentleSpeed * 100))%.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: settings.gentleMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gentle mode")
                    Text("Slower, and asks before your model moves by itself")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings.gentle")
            Toggle(isOn: settings.haptics) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Buzz when you tap")
                    Text("A small vibration on this device when you press things.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings.haptics")
            Toggle(isOn: settings.showCamera) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show camera while driving")
                    Text("Shows what your model can see. Only one phone or tablet can use the camera at a time.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings.showCamera")
            Toggle(isOn: settings.cameraFit) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Show the whole camera picture")
                    Text("Off: the picture fills the screen and its edges are cut off. On: you see all of it, with bars at the sides.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings.cameraFit")
            Toggle(isOn: settings.cameraBoost) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Brighten the camera picture")
                    Text("Lifts brightness, contrast and colour on screen. Photos and videos are saved as your model sends them.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings.cameraBoost")
        } header: {
            Text("Driving")
        }
    }

    // MARK: Controller, devices, switching, power

    private var controllerSection: some View {
        Section("Game controller") {
            NavigationLink {
                ControllerSettingsView()
            } label: {
                // Only what iOS reports as attached; never a guessed name.
                LabeledContent("Game controller", value: model.controllerName ?? String(localized: "Not connected"))
            }
            .accessibilityIdentifier("settings.controller")
        }
    }

    private var devicesSection: some View {
        Section {
            NavigationLink {
                DevicesView(connection: connection)
            } label: {
                Label("Devices that can control this model", systemImage: "iphone.and.ipad")
            }
            .disabled(!connection.isConnected)
            .accessibilityIdentifier("settings.devices")
        } footer: {
            Text("See which phones and tablets are allowed to drive your model, and remove ones you no longer use.")
        }
    }

    private var switchSection: some View {
        Section {
            Button {
                Task { await model.disconnect() }
            } label: {
                Label("Switch model", systemImage: "arrow.left.arrow.right")
            }
            .accessibilityIdentifier("settings.switchModel")
        } footer: {
            Text("Disconnects from this model and goes back to your list of models.")
        }
    }

    private var powerSection: some View {
        Section {
            Button(role: .destructive) {
                confirmPowerOff = true
            } label: {
                Label("Turn off your model", systemImage: "power")
            }
            .disabled(!connection.isConnected)
            .accessibilityIdentifier("settings.powerOff")
        }
    }

    private func powerOff() {
        Task {
            await connection.powerOff()
            // If your model refused, stay here and let the message show.
            guard connection.lastError == nil else { return }
            await model.disconnect()
        }
    }

    // MARK: Help, about

    private var helpSection: some View {
        Section {
            NavigationLink {
                HelpView()
            } label: {
                Label("Help", systemImage: "questionmark.circle")
            }
            .accessibilityIdentifier("settings.help")
            WebLinkRow(title: "Guides on the web", symbol: "book", url: AppLinks.guides,
                       identifier: "settings.guides")
            WebLinkRow(title: "Report a problem or suggest an idea", symbol: "exclamationmark.bubble",
                       url: AppLinks.reportProblem, identifier: "settings.reportProblem")
            ShareLink(item: DiagnosticsExport(header: DiagnosticsText.header(connection: connection),
                                              entries: { [session = connection.session] in session.logEntries() }),
                      preview: SharePreview("Dome Pilot diagnostics")) {
                Label("Share diagnostics", systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("settings.shareDiagnostics")
            NavigationLink {
                DiagnosticsView(connection: connection)
            } label: {
                Label("Diagnostics", systemImage: "stethoscope")
            }
            .accessibilityIdentifier("settings.diagnostics")
        } header: {
            Text("Help")
        } footer: {
            Text("Diagnostics is a technical log. Share it with whoever is helping you if something won't work. Reporting a problem opens in your browser and needs a free GitHub account.")
        }
    }

    private var aboutSection: some View {
        Section {
            NavigationLink {
                AboutView()
            } label: {
                LabeledContent("About Dome Pilot", value: AboutView.versionText)
            }
            .accessibilityIdentifier("settings.about")
        }
    }
}

// MARK: - A switch that lives on the model

/// A toggle whose value is kept on your model. While the model answers it shows
/// progress; if the change fails it goes back and says so.
private struct RemoteToggleRow: View {
    let title: LocalizedStringKey
    let explanation: LocalizedStringKey
    let current: Bool
    let enabled: Bool
    let identifier: String
    let apply: (Bool) async -> Bool

    @State private var pending: Bool?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Toggle(isOn: Binding(get: { pending ?? current }, set: change)) {
                    Text(title)
                }
                .disabled(!enabled || pending != nil)
                .accessibilityIdentifier(identifier)
                if pending != nil {
                    ProgressView().accessibilityLabel("Waiting for your model")
                }
            }
            Text(explanation).font(.footnote).foregroundStyle(.secondary)
            if failed {
                Label("Your model didn't accept that, so it has been put back.", systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote).foregroundStyle(Theme.stopRed)
                    .accessibilityIdentifier("\(identifier).failed")
            }
        }
        .padding(.vertical, 2)
    }

    private func change(_ on: Bool) {
        failed = false
        pending = on
        Task {
            let ok = await apply(on)
            pending = nil
            failed = !ok
        }
    }
}
