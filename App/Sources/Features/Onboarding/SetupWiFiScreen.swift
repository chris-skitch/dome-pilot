import SwiftUI
import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins
import DomeProtocol
import DomeDiscovery

/// Puts a model on home Wi-Fi: the person types the network name and password, the app
/// shows them as a QR code, and the model reads it with its camera.
/// The password lives only in this screen's state; it is never saved.
struct SetupWiFiScreen: View {
    let origin: SetupWiFiOrigin

    @Environment(AppModel.self) private var model
    @Environment(SetupContext.self) private var context
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    enum Phase: Equatable {
        case explain
        case details
        /// Press the pair button; the code is shown once its light is flashing.
        case pressPair
        case showCode(key: String, started: Date)
        case connecting(name: String, started: Date)
        case failed(SetupProblem)
    }

    @State private var phase = Phase.explain
    @State private var ssid = ""
    @State private var password = ""
    @State private var detailsError: String?
    @State private var work: Task<Void, Never>?
    @State private var qrImage: UIImage?
    @FocusState private var focus: Field?

    private enum Field { case ssid, password }

    var body: some View {
        SetupScaffold {
            switch phase {
            case .explain: explain
            case .details: details
            case .pressPair: pressPair
            case .showCode(let key, let started): code(key: key, started: started)
            case .connecting(let name, let started):
                SetupStepPicture(light: .green)
                SetupWaitingPanel(title: String(localized: "\(name) is on your Wi-Fi. Connecting…"),
                                  detail: String(localized: "This usually takes a few seconds."),
                                  started: started, expected: 45)
            case .failed(let problem):
                SetupProblemView(problem: problem)
            }
        } actions: {
            actions
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .setupBackButton { back() }
        .background {
            if case .showCode = phase { SetupBrightScreen() }
        }
        .onChange(of: phase) { _, newPhase in
            if case .showCode(let key, _) = newPhase {
                model.pendingProvisioningKey = key
            } else {
                model.pendingProvisioningKey = nil
            }
        }
        .onDisappear {
            work?.cancel()
            model.pendingProvisioningKey = nil
            password = ""
            qrImage = nil
        }
    }

    // MARK: Phases

    @ViewBuilder
    private var explain: some View {
        SetupHeading(String(localized: "Put your model on your home Wi-Fi"),
                     detail: String(localized: "You'll type your Wi-Fi name and password. Dome Pilot turns them into a code on this screen, and your model reads it with its camera and joins your Wi-Fi."))
        HStack(spacing: 18) {
            Image(systemName: "qrcode")
                .font(.system(size: 60, weight: .regular))
                .foregroundStyle(.primary)
                .padding(12)
                .background(.white, in: RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.black)
            Image(systemName: "arrow.right")
                .font(.title.weight(.semibold))
                .foregroundStyle(Theme.cobalt)
            SetupModelGlyph(light: .blue, flashing: true, highlightCamera: true)
                .frame(width: 100, height: 112)
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
        .accessibilityHidden(true)
        Text("First check the back light on the dome. It must be green.")
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
        SetupStepPicture(light: .green, button: SetupButtons.mode,
                         caption: String(localized: "If the back light is yellow, hold button 5 for two seconds until it turns green"))
            .accessibilityIdentifier("onboarding.wifiDirectHint")
        Text("Afterwards your model is ready whenever this \(SetupDevice.name) is on the same Wi-Fi.")
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var details: some View {
        SetupHeading(String(localized: "Which Wi-Fi should your model join?"))
        SetupCard {
            VStack(alignment: .leading, spacing: 6) {
                Text("Wi-Fi name").font(.subheadline.weight(.semibold))
                TextField("For example: Smith Family", text: $ssid)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focus, equals: .ssid)
                    .onSubmit { focus = .password }
                    .padding(12)
                    .background(Theme.background, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityIdentifier("onboarding.ssidField")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Wi-Fi password").font(.subheadline.weight(.semibold))
                // A plain field, never a secure one: iOS offers to save whatever was typed
                // in a secure field as a password, and that sheet covers the code.
                TextField("Password", text: $password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .submitLabel(.done)
                    .focused($focus, equals: .password)
                    .onSubmit { showCode() }
                    .padding(12)
                    .background(Theme.background, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityIdentifier("onboarding.passwordField")
                Text("Shown as you type so you can check it. Leave it empty if your Wi-Fi has no password.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        if let detailsError {
            Label(detailsError, systemImage: "exclamationmark.circle.fill")
                .foregroundStyle(Theme.stopRed)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("onboarding.detailsError")
        }
        SetupCard {
            SetupTip(text: String(localized: "Your model only works with 2.4 GHz Wi-Fi. If your router shows two names, use the one without \u{201C}5G\u{201D} in it."),
                     symbol: "wifi")
            SetupTip(text: String(localized: "Dome Pilot doesn't keep your password. It only goes into the code."),
                     symbol: "lock")
        }
    }

    @ViewBuilder
    private var pressPair: some View {
        SetupHeading(String(localized: "Now press the pair button"),
                     detail: String(localized: "It's button 4, \(SetupButtons.position(of: SetupButtons.pair)). Then watch the front light: it flashes blue slowly for about 30 seconds. The code comes up next, so have your model in front of you."))
        SetupStepPicture(light: .blue, flashing: true, button: SetupButtons.pair, other: .green)
        SetupCard {
            SetupNumberedStep(number: 1, text: String(localized: "Press button 4 on your model (the pair button)."))
            SetupNumberedStep(number: 2, text: String(localized: "When the front light flashes blue, tap the button below and hold the code up to the camera straight away."))
        }
        .accessibilityIdentifier("onboarding.codePairSteps")
    }

    @ViewBuilder
    private func code(key: String, started: Date) -> some View {
        let instruction = String(localized: "Hold this code in front of the camera at the top of the dome, about a hand's width away, while the front light is flashing blue. Your model buzzes and the front light flashes quickly when it has read the code.")
        let card = SetupQRCard(image: qrImage, networkName: ssid)
        if verticalSizeClass == .compact {
            HStack(alignment: .top, spacing: 20) {
                card.frame(maxWidth: 300)
                VStack(alignment: .leading, spacing: 14) {
                    Text(instruction).font(.headline).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("onboarding.qrInstruction")
                    waitingLine(started: started)
                }
            }
        } else {
            Text(instruction).font(.headline).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("onboarding.qrInstruction")
            card.frame(maxWidth: 420).frame(maxWidth: .infinity)
            waitingLine(started: started)
        }
    }

    private func waitingLine(started: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView()
                Text("Waiting for your model to join your Wi-Fi…")
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ProgressView(timerInterval: started...started.addingTimeInterval(90), countsDown: false) {
                EmptyView()
            } currentValueLabel: {
                EmptyView()
            }
            .tint(Theme.cobalt)
            if case .fromDirect = origin {
                Text("This \(SetupDevice.name) goes back to your home Wi-Fi while it waits.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("onboarding.qrWaiting")
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        switch phase {
        case .explain:
            Button("Next") { phase = .details; focus = .ssid }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding.wifiNext")
        case .details:
            Button("Show the code") { showCode() }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding.showCode")
        case .pressPair:
            Button("The front light is flashing blue") { startCode() }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding.codeLightFlashing")
        case .showCode:
            SetupHelpLink(heading: String(localized: "Your model didn't join?"),
                          tips: [
                              String(localized: "If the front light flashes red slowly, your model read the code but couldn't join. Check the Wi-Fi name and password. Capital letters matter."),
                              String(localized: "The camera reads the code more easily when the room isn't too bright."),
                              String(localized: "Make sure it's a 2.4 GHz network, not 5 GHz."),
                              String(localized: "The front light must be flashing blue while you hold up the code. Press the pair button again and hold the code steady."),
                              String(localized: "Hold the screen about a hand's width from the dark lens on the dome, with no glare on the screen."),
                          ],
                          actions: helpActions)
        case .connecting:
            Button("Cancel") { work?.cancel(); phase = .details }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("onboarding.cancelPairing")
        case .failed:
            Button("Try again") { work?.cancel(); phase = .pressPair }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding.tryAgain")
            Button("Change Wi-Fi name or password") { phase = .details }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("onboarding.changeDetails")
            if origin == .fresh {
                SetupLinkButton(String(localized: "Connect directly instead"), identifier: "onboarding.tryDirect") {
                    context.push(.directRoute)
                }
            }
        }
    }

    private var helpActions: [SetupHelpAction] {
        var list = [
            SetupHelpAction(id: "showAgain", title: String(localized: "Press the pair button and show the code again")) { work?.cancel(); phase = .pressPair },
            SetupHelpAction(id: "changeDetails", title: String(localized: "Change Wi-Fi name or password")) { work?.cancel(); phase = .details },
        ]
        if origin == .fresh {
            list.append(SetupHelpAction(id: "direct", title: String(localized: "Connect directly instead")) {
                context.push(.directRoute)
            })
        }
        return list
    }

    // MARK: Steps

    private func showCode() {
        let name = ssid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            detailsError = String(localized: "Type the name of your Wi-Fi network.")
            focus = .ssid
            return
        }
        guard Provisioning.isAcceptablePassword(password) else {
            detailsError = String(localized: "Wi-Fi passwords are at least 8 characters. Check it, or leave it empty if your Wi-Fi has no password.")
            focus = .password
            return
        }
        ssid = name
        detailsError = nil
        focus = nil
        phase = .pressPair
    }

    /// Shows a fresh code and waits up to 90 seconds for the model to appear with it.
    private func startCode() {
        work?.cancel()
        let coordinator = context.coordinator
        let key = coordinator.makeProvisioningKey()
        qrImage = SetupQRCode.image(for: coordinator.qrPayload(ssid: ssid, password: password, key: key))
        phase = .showCode(key: key, started: Date())
        let knownIDs = Set(model.discovered.map(\.id))
        let expectedUUID = origin.expectedUUID
        let leaveHotspot = !model.environment.isSimulated && origin.modelMayBeInDirectMode
        work = Task {
            if leaveHotspot { await SystemHotspotJoiner().leaveJoinedHotspot() }
            do {
                let found = try await waitForModel(key: key, coordinator: coordinator,
                                                   expectedUUID: expectedUUID, knownIDs: knownIDs)
                try Task.checkCancellation()
                guard let found else {
                    // The model may have rejoined at the address it already had, which the
                    // wait cannot tell from "not yet": try it once before giving up.
                    if let expectedUUID,
                       let known = model.discovered.first(where: { $0.uuid == expectedUUID && !$0.directMode
                           && $0.host != ProtocolConstants.directModeHost }) {
                        await register(SetupFoundModel(known, alreadySaved: false))
                    } else {
                        phase = .failed(.qrTimeout)
                    }
                    return
                }
                await register(found)
            } catch {
                guard !Task.isCancelled else { return }
                if (error as? PairingError) == .timedOut {
                    phase = .failed(.qrTimeout)
                } else if let problem = SetupProblem(error, route: .qrCode) {
                    phase = .failed(problem)
                }
            }
        }
    }

    /// The model's beacon carries the key once it has joined. Where beacons can't be heard
    /// (a permission real devices may lack), also accept the expected model, or a new model,
    /// turning up on the network.
    private func waitForModel(key: String, coordinator: PairingCoordinator,
                              expectedUUID: String?, knownIDs: Set<String>) async throws -> SetupFoundModel? {
        let model = model
        let knownSightings = Set(model.discovered.map { "\($0.id)@\($0.host)" })
        return try await Self.firstFound(
            {
                let unit = try await coordinator.waitForProvisionedUnit(key: key, timeout: .seconds(90))
                return SetupFoundModel(unit, alreadySaved: false)
            },
            { @MainActor in
                for _ in 0..<90 {
                    try await Task.sleep(for: .seconds(1))
                    let match = model.discovered.first { unit in
                        guard !unit.directMode, unit.host != ProtocolConstants.directModeHost else { return false }
                        // Only a sighting made after the code went up counts: the model as it
                        // was before (same address) has not read the code yet.
                        if let expectedUUID { return unit.uuid == expectedUUID && !knownSightings.contains("\(unit.id)@\(unit.host)") }
                        return !model.beaconAvailable && !knownIDs.contains(unit.id) && !model.isPaired(unit)
                    }
                    if let match { return SetupFoundModel(match, alreadySaved: false) }
                }
                return nil
            })
    }

    /// Runs both searches and returns the first model either finds (nil if both give up).
    private nonisolated static func firstFound(
        _ first: @escaping @Sendable () async throws -> SetupFoundModel?,
        _ second: @escaping @Sendable () async throws -> SetupFoundModel?
    ) async throws -> SetupFoundModel? {
        try await withThrowingTaskGroup(of: SetupFoundModel?.self) { group in
            group.addTask(operation: first)
            group.addTask(operation: second)
            for try await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
    }

    private func register(_ found: SetupFoundModel) async {
        phase = .connecting(name: found.name, started: Date())
        do {
            let state = try await context.coordinator.register(host: found.host)
            try Task.checkCancellation()
            guard let paired = context.pairedModel(from: state, found: found, host: found.host) else {
                phase = .failed(.noIdentity)
                return
            }
            password = ""
            qrImage = nil
            context.finish(paired)
        } catch {
            guard !Task.isCancelled else { return }
            if let problem = SetupProblem(error, route: .qrCode) { phase = .failed(problem) }
        }
    }

    private func back() {
        switch phase {
        case .explain:
            context.pop()
        case .details:
            phase = .explain
        case .pressPair:
            phase = .details
        case .showCode, .connecting, .failed:
            work?.cancel()
            phase = .details
        }
    }
}

/// The QR code, large, on a white card with a quiet border.
struct SetupQRCard: View {
    let image: UIImage?
    let networkName: String

    var body: some View {
        VStack(spacing: 10) {
            if let image {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel(Text("Wi-Fi code for your model"))
                    .accessibilityIdentifier("onboarding.qrCode")
            } else {
                Text("The code couldn't be drawn. Go back and try again.")
                    .foregroundStyle(.black)
                    .padding()
            }
            Text("Wi-Fi: \(networkName)")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color(white: 0.3))
                .lineLimit(1)
        }
        .padding(20)
        .background(.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color(white: 0.85), lineWidth: 1))
        .environment(\.colorScheme, .light)
    }
}

enum SetupQRCode {
    /// A crisp QR code image of the text.
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        guard let cgImage = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// Turns the screen brightness up while it is on screen and puts it back afterwards.
struct SetupBrightScreen: UIViewRepresentable {
    func makeUIView(context: Context) -> BrightnessView { BrightnessView() }
    func updateUIView(_ uiView: BrightnessView, context: Context) {}
    static func dismantleUIView(_ uiView: BrightnessView, coordinator: ()) { uiView.restore() }

    final class BrightnessView: UIView {
        private var saved: CGFloat?
        private weak var screen: UIScreen?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let screen = window?.windowScene?.screen {
                guard saved == nil else { return }
                saved = screen.brightness
                self.screen = screen
                screen.brightness = 1
            } else {
                restore()
            }
        }

        func restore() {
            if let saved, let screen { screen.brightness = saved }
            saved = nil
        }
    }
}
