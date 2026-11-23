import SwiftUI

/// A model on home Wi-Fi that this device is not paired with yet: press the pair button,
/// then register while the blue light flashes.
struct SetupPairButtonScreen: View {
    let found: SetupFoundModel

    @Environment(SetupContext.self) private var context
    @Environment(AppModel.self) private var model

    enum Phase: Equatable {
        case instructions(again: Bool)
        case pairing(started: Date)
        case failed(SetupProblem)
    }

    @State private var phase = Phase.instructions(again: false)
    @State private var work: Task<Void, Never>?

    var body: some View {
        SetupScaffold {
            switch phase {
            case .instructions(let again):
                instructions(again: again)
            case .pairing(let started):
                SetupStepPicture(light: .blue, flashing: true, other: found.directMode ? .yellow : .green)
                SetupWaitingPanel(title: String(localized: "Pairing with \(found.name)…"),
                                  detail: String(localized: "This usually takes a few seconds. If your Wi-Fi is busy it can take up to a minute."),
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
        .onDisappear { work?.cancel() }
    }

    @ViewBuilder
    private func instructions(again: Bool) -> some View {
        SetupHeading(again ? String(localized: "Press the pair button again")
                           : String(localized: "Press the pair button on your model"),
                     detail: String(localized: "It's button 4, \(SetupButtons.position(of: SetupButtons.pair)). Then watch the front light: it flashes blue slowly for about 30 seconds."))
        if inDirectMode { directModeNotice }
        SetupStepPicture(light: .blue, flashing: true, button: SetupButtons.pair, other: found.directMode ? .yellow : .green)
        SetupCard {
            SetupNumberedStep(number: 1, text: String(localized: "Press button 4 on your model (the pair button)."))
            SetupNumberedStep(number: 2, text: String(localized: "When the front light on the dome flashes blue, tap the button below."))
        }
        .accessibilityIdentifier("onboarding.pairSteps")
    }

    /// The model is (now) making its own Wi-Fi network: yellow light. The pair button does
    /// nothing useful then, so say so here rather than only in the help sheet.
    private var inDirectMode: Bool {
        if found.directMode { return true }
        return model.discovered.contains { seen in
            guard seen.directMode else { return false }
            if let uuid = found.uuid { return seen.uuid == uuid }
            return seen.host == found.host
        }
    }

    private var directModeNotice: some View {
        SetupCard {
            Label {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your model's back light is yellow").font(.headline)
                    Text("It is making its own Wi-Fi network, so the pair button won't work from here. Hold its mode button (button 5) for two seconds until the back light is green, or connect to it directly.")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Connect directly instead") { context.push(.directRoute) }
                        .font(.headline)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("onboarding.directModeConnect")
                }
            } icon: {
                Image(systemName: "wifi.router").foregroundStyle(Theme.amber)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: Theme.corner, style: .continuous)
            .strokeBorder(Theme.amber, lineWidth: 1.5))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.directModeNotice")
    }

    @ViewBuilder
    private var actions: some View {
        switch phase {
        case .instructions:
            Button("The front light is flashing blue") { pair() }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("onboarding.lightIsFlashing")
            SetupHelpLink(heading: String(localized: "No flashing blue light?"),
                          tips: [
                              String(localized: "Press the pair button once and let go. Holding it down does something else."),
                              String(localized: "Make sure your model is switched on and its back light is green."),
                              String(localized: "If the back light is yellow, your model is in direct mode. Use \u{201C}Connect directly instead\u{201D}."),
                          ],
                          actions: [
                              SetupHelpAction(id: "direct", title: String(localized: "Connect directly instead")) {
                                  context.push(.directRoute)
                              },
                              SetupHelpAction(id: "lookAgain", title: String(localized: "Look for my model again")) {
                                  context.backToFinding()
                              },
                          ])
        case .pairing:
            Button("Cancel") { cancel() }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("onboarding.cancelPairing")
        case .failed(let problem):
            Button("Try again") {
                phase = .instructions(again: problem.kind == .notAccepting)
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("onboarding.tryAgain")
            Button("Connect directly instead") { context.push(.directRoute) }
                .buttonStyle(SecondaryButtonStyle())
                .accessibilityIdentifier("onboarding.tryDirect")
            SetupLinkButton(String(localized: "Look for my model again"), identifier: "onboarding.lookAgain") {
                context.backToFinding()
            }
        }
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
                context.finish(paired)
            } catch {
                guard !Task.isCancelled else { return }
                if let problem = SetupProblem(error, route: .pairButton) { phase = .failed(problem) }
            }
        }
    }

    private func cancel() {
        work?.cancel()
        work = nil
        phase = .instructions(again: true)
    }

    private func back() {
        switch phase {
        case .instructions: context.pop()
        case .pairing: cancel()
        case .failed: phase = .instructions(again: true)
        }
    }
}
