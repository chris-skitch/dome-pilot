import SwiftUI

/// First launch: shown while no model is saved. Welcome, then finding and pairing.
struct OnboardingFlow: View {
    @Environment(AppModel.self) private var model
    @State private var context = SetupContext(purpose: .firstRun)

    var body: some View {
        @Bindable var context = context
        NavigationStack(path: $context.path) {
            SetupWelcomeScreen()
                .navigationDestination(for: SetupStep.self) { SetupStepView(step: $0) }
        }
        .environment(context)
        .onAppear {
            context.attach(model)
            SetupPairingNeeds.shared.attach(model)
        }
        .onChange(of: context.path.isEmpty) { _, empty in
            if empty { context.endScanning() }
        }
        .onDisappear { context.endScanning() }
    }
}

/// What the app does, "Find my model", and "Try the demo".
struct SetupWelcomeScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(SetupContext.self) private var context
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        SetupScaffold {
            VStack(spacing: 18) {
                SetupModelGlyph(light: .green)
                    .frame(width: verticalSizeClass == .compact ? 90 : 150,
                           height: verticalSizeClass == .compact ? 100 : 170)
                    .padding(.top, verticalSizeClass == .compact ? 0 : 24)
                Text("Dome Pilot")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Drive your model from this \(SetupDevice.name): move it around, turn its dome, play its sounds and see through its camera.")
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboarding.welcomeText")
            }
            .frame(maxWidth: .infinity)
        } actions: {
            Button {
                context.purpose = .firstRun
                context.push(.networkPermission)
            } label: {
                Label("Find my model", systemImage: "magnifyingglass")
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("onboarding.findButton")
            .accessibilityHint(Text("Looks for your model and sets it up"))

            Button {
                model.connectDemo()
            } label: {
                Text("Try the demo")
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("onboarding.demoButton")
            .accessibilityHint(Text("A pretend model on screen. Nothing to set up."))

            Link(destination: AppLinks.gettingStarted) {
                Label("Set-up guide", systemImage: "book")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .accessibilityHint(Text("Opens in your browser"))
            .accessibilityIdentifier("onboarding.guideLink")

            Text("Dome Pilot is an independent app. It isn't made by, or connected with, the company that makes your kit.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("onboarding.independentNote")
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Before the first scan: iOS is about to ask for the local network permission, and why.
struct SetupNetworkPermissionScreen: View {
    @Environment(SetupContext.self) private var context

    var body: some View {
        SetupScaffold {
            SetupPhoneAndModelPicture()
            SetupHeading(String(localized: "Allow Dome Pilot to look for your model"),
                         detail: String(localized: "Your \(SetupDevice.name) will ask if Dome Pilot can find devices on your Wi-Fi. Tap Allow. That's how it finds your model and talks to it."))
            SetupCard {
                SetupTip(text: String(localized: "Nothing leaves your home network."), symbol: "lock.shield")
                SetupTip(text: String(localized: "If you tap Don't Allow by mistake, we'll show you how to turn it back on."),
                         symbol: "arrow.uturn.backward.circle")
            }
        } actions: {
            Button("Continue") {
                context.push(.finding)
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityIdentifier("onboarding.permissionContinue")
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .setupBackButton { context.pop() }
    }
}

/// Shown when the local network permission is off: how to turn it on.
struct SetupNetworkDeniedCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 44))
                .foregroundStyle(Theme.amber)
                .accessibilityHidden(true)
            Text("Dome Pilot isn't allowed to look on your Wi-Fi")
                .font(.title.bold())
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("onboarding.deniedTitle")
            Text("Without this, your \(SetupDevice.name) can't find your model or talk to it. You can turn it on in Settings:")
                .fixedSize(horizontal: false, vertical: true)
            SetupCard {
                SetupNumberedStep(number: 1, text: String(localized: "Tap Open Settings below."))
                SetupNumberedStep(number: 2, text: String(localized: "Turn on Local Network."))
                SetupNumberedStep(number: 3, text: String(localized: "Come back to Dome Pilot. We'll carry on by ourselves."))
            }
        }
    }
}
