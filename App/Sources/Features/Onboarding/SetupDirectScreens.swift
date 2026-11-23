import SwiftUI
import DomeProtocol

/// A model found in direct mode (the phone is already on its network): pair straight
/// away, then say it is connected directly.
struct SetupDirectFoundScreen: View {
    let found: SetupFoundModel

    @Environment(SetupContext.self) private var context

    enum Phase: Equatable {
        case pairing(started: Date)
        case failed(SetupProblem)
        case connected(SetupPairedModel)
    }

    @State private var phase = Phase.pairing(started: Date())
    @State private var work: Task<Void, Never>?

    var body: some View {
        SetupScaffold {
            switch phase {
            case .pairing(let started):
                SetupStepPicture(light: .yellow)
                SetupWaitingPanel(title: String(localized: "Connecting to \(found.name)…"),
                                  detail: String(localized: "Your model is making its own Wi-Fi network, so this \(SetupDevice.name) can talk to it directly."),
                                  started: started, expected: 45)
            case .failed(let problem):
                SetupProblemView(problem: problem)
            case .connected(let paired):
                SetupDirectConnectedContent(name: paired.name)
            }
        } actions: {
            switch phase {
            case .pairing:
                Button("Cancel") { context.pop() }
                    .buttonStyle(SecondaryButtonStyle())
                    .accessibilityIdentifier("onboarding.cancelPairing")
            case .failed:
                Button("Try again") { pair() }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityIdentifier("onboarding.tryAgain")
                SetupLinkButton(String(localized: "Look for my model again"), identifier: "onboarding.lookAgain") {
                    context.backToFinding()
                }
            case .connected(let paired):
                SetupDirectConnectedActions(paired: paired)
            }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .setupBackButton {
            work?.cancel()
            context.pop()
        }
        .task { if case .pairing = phase { pair() } }
        .onDisappear { work?.cancel() }
    }

    private func pair() {
        work?.cancel()
        phase = .pairing(started: Date())
        let coordinator = context.coordinator
        let host = found.host
        work = Task {
            do {
                let state = try await coordinator.register(host: host)
                try Task.checkCancellation()
                guard let paired = context.pairedModel(from: state, found: found, host: host) else {
                    phase = .failed(.noIdentity)
                    return
                }
                phase = .connected(paired)
            } catch {
                guard !Task.isCancelled else { return }
                if let problem = SetupProblem(error, route: .direct) { phase = .failed(problem) }
            }
        }
    }
}

/// "Connect directly instead": mode button, join the model's network, pair.
struct SetupDirectRouteScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(SetupContext.self) private var context

    enum Phase: Equatable {
        case modeButton
        case joining(started: Date)
        case manualJoin
        case registering(started: Date)
        case failed(SetupProblem)
        case connected(SetupPairedModel)
    }

    @State private var phase = Phase.modeButton
    @State private var work: Task<Void, Never>?

    var body: some View {
        SetupScaffold {
            switch phase {
            case .modeButton:
                SetupHeading(String(localized: "Switch your model to direct mode"),
                             detail: String(localized: "Hold button 5, \(SetupButtons.position(of: SetupButtons.mode)), for two seconds. Then watch the back light: it turns yellow."))
                SetupStepPicture(light: .yellow, button: SetupButtons.mode,
                                 caption: String(localized: "Hold button 5 for two seconds: the back light turns yellow"))
                SetupCard {
                    SetupNumberedStep(number: 1, text: String(localized: "Hold button 5 on your model (the mode button) for two seconds."))
                    SetupNumberedStep(number: 2, text: String(localized: "When the back light turns yellow, tap the button below."))
                }
                .accessibilityIdentifier("onboarding.modeSteps")
                Text("Yellow means your model is making its own Wi-Fi network, just for this \(SetupDevice.name).")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .joining(let started):
                SetupStepPicture(light: .yellow)
                SetupWaitingPanel(title: String(localized: "Joining your model's Wi-Fi…"),
                                  detail: String(localized: "If your \(SetupDevice.name) asks whether to join your model's network, tap Join."),
                                  started: started, expected: 20)
            case .manualJoin:
                manualJoin
            case .registering(let started):
                SetupStepPicture(light: .yellow)
                SetupWaitingPanel(title: String(localized: "Connecting to your model…"),
                                  detail: String(localized: "This usually takes a few seconds. It can take up to a minute."),
                                  started: started, expected: 45)
            case .failed(let problem):
                SetupProblemView(problem: problem)
            case .connected(let paired):
                SetupDirectConnectedContent(name: paired.name)
            }
        } actions: {
            actions
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .setupBackButton { back() }
        .onDisappear { work?.cancel() }
    }

    private var manualJoin: some View {
        VStack(alignment: .leading, spacing: 20) {
            SetupHeading(String(localized: "Join your model's Wi-Fi in Settings"),
                         detail: String(localized: "Your \(SetupDevice.name) couldn't join it by itself. It only takes a minute:"))
            SetupCard {
                SetupNumberedStep(number: 1, text: String(localized: "Open the Settings app and tap Wi-Fi."))
                SetupNumberedStep(number: 2, text: String(localized: "Choose the network with \u{201C}Router\u{201D} in its name. It appeared when your model's back light turned yellow."))
                SetupNumberedStep(number: 3, text: String(localized: "Type the password 00000000 (eight zeros)."))
                SetupNumberedStep(number: 4, text: String(localized: "When it has a tick next to it, come back to Dome Pilot."))
            }
            .accessibilityIdentifier("onboarding.manualJoinSteps")
            HStack(spacing: 12) {
                Text("Password").font(.subheadline).foregroundStyle(.secondary)
                Text(verbatim: ProtocolConstants.directModePassphrase)
                    .font(.title2.monospaced().bold())
                    .textSelection(.enabled)
                    .accessibilityLabel(Text("eight zeros"))
            }
            Text("Settings may say \u{201C}No Internet Connection\u{201D}. That's normal: the network is just your model.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch phase {
        case .modeButton:
            Button("The back light is yellow") { join() }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding.lightIsYellow")
            SetupHelpLink(heading: String(localized: "Light not yellow?"),
                          tips: [
                              String(localized: "Hold the mode button for a full two seconds, then let go. The back light can take a few seconds to change."),
                              String(localized: "Already yellow? You're ready: tap \u{201C}The back light is yellow\u{201D}."),
                              String(localized: "No light at all? Check your model is switched on and charged."),
                          ],
                          actions: [
                              SetupHelpAction(id: "lookAgain", title: String(localized: "Look for my model again")) {
                                  context.backToFinding()
                              },
                          ])
        case .joining:
            Button("Cancel") {
                work?.cancel()
                phase = .modeButton
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("onboarding.cancelPairing")
        case .manualJoin:
            Button("I've joined it") { register() }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding.joinedIt")
            SetupHelpLink(heading: String(localized: "Can't see your model's network?"),
                          tips: [
                              String(localized: "Wait about 30 seconds after the back light turns yellow, then look again. The list can be slow to update."),
                              String(localized: "Is the back light still yellow? If it went back to green, hold the mode button again."),
                              String(localized: "Move closer to your model."),
                          ],
                          actions: [
                              SetupHelpAction(id: "modeButton", title: String(localized: "Back to the mode button step")) {
                                  phase = .modeButton
                              },
                          ])
        case .registering:
            Button("Cancel") {
                work?.cancel()
                phase = .manualJoin
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("onboarding.cancelPairing")
        case .failed(let problem):
            Button("Try again") {
                switch problem.kind {
                case .notAccepting: phase = .modeButton
                case .unreachable, .joinFailed: phase = .manualJoin
                default: register()
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("onboarding.tryAgain")
            Button("Show me how to join in Settings") { phase = .manualJoin }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("onboarding.showManualJoin")
            SetupLinkButton(String(localized: "Look for my model again"), identifier: "onboarding.lookAgain") {
                context.backToFinding()
            }
        case .connected(let paired):
            SetupDirectConnectedActions(paired: paired)
        }
    }

    private func join() {
        work?.cancel()
        phase = .joining(started: Date())
        let coordinator = context.coordinator
        work = Task {
            do {
                try await coordinator.joinDirectModeHotspot()
                try Task.checkCancellation()
                register()
            } catch {
                guard !Task.isCancelled else { return }
                // .hotspotUnavailable or anything else: the person joins in Settings.
                phase = .manualJoin
            }
        }
    }

    private func register() {
        work?.cancel()
        phase = .registering(started: Date())
        let coordinator = context.coordinator
        let host = ProtocolConstants.directModeHost
        work = Task {
            do {
                let state = try await coordinator.register(host: host)
                try Task.checkCancellation()
                guard let paired = context.pairedModel(from: state, found: nil, host: host) else {
                    phase = .failed(.noIdentity)
                    return
                }
                phase = .connected(paired)
            } catch {
                guard !Task.isCancelled else { return }
                if let problem = SetupProblem(error, route: .direct) { phase = .failed(problem) }
            }
        }
    }

    private func back() {
        work?.cancel()
        switch phase {
        case .modeButton, .connected: context.pop()
        case .joining, .manualJoin: phase = .modeButton
        case .registering, .failed: phase = .manualJoin
        }
    }
}

/// "You're connected directly", shared by both direct-mode routes.
struct SetupDirectConnectedContent: View {
    let name: String

    var body: some View {
        SetupSuccessMark(title: String(localized: "You're connected to \(name)"))
        Text("It's connected directly: your model is making its own Wi-Fi network for this \(SetupDevice.name). You can put it on your home Wi-Fi later from this app.")
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("onboarding.directExplanation")
        SetupCard {
            SetupTip(text: String(localized: "While connected like this, this \(SetupDevice.name) can't use the internet over Wi-Fi."),
                     symbol: "info.circle")
            SetupTip(text: String(localized: "On your home Wi-Fi, your model is ready whenever you open the app."),
                     symbol: "house")
        }
    }
}

/// "Start driving" or "Put it on my home Wi-Fi first".
struct SetupDirectConnectedActions: View {
    let paired: SetupPairedModel
    @Environment(SetupContext.self) private var context

    var body: some View {
        Button("Start driving") { context.finish(paired) }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("onboarding.startDriving")
        Button("Put it on my home Wi-Fi first") { context.push(.wifiSetup(.fromDirect(paired))) }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("onboarding.homeWiFi")
    }
}
