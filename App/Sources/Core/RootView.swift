import SwiftUI
import DomeProtocol

/// Chooses between first-run setup, the list of saved models, and the main screens.
struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if model.active != nil {
                    MainTabs()
                } else if model.units.isEmpty {
                    OnboardingFlow()
                } else {
                    UnitPickerScreen()
                }
            }
            .animation(.default, value: model.active == nil)
            .task { SetupPairingNeeds.shared.attach(model) }

            if model.environment.isSimulated {
                SimulatedUnitPanel()
            }
        }
    }
}

/// The three main areas once connected. The stop button lives inside each screen, in the
/// same place, so it is never more than one tap away.
struct MainTabs: View {
    var body: some View {
        TabView {
            DriveScreen()
                .tabItem { Label("Drive", systemImage: "gamecontroller") }
            LibraryScreen()
                .tabItem { Label("Actions", systemImage: "sparkles") }
            SettingsScreen()
                .tabItem { Label("Settings", systemImage: "gearshape") }
        }
        .modifier(ControllerInputModifier())
    }
}

/// Simulated mode only: stands in for the physical buttons on a real model so the whole
/// pairing flow can be walked through without hardware. Never shown in a normal launch.
///
/// A small chip at the top of the screen, centred under the status bar (it may cover part
/// of a navigation title; acceptable for a test rig, and it keeps clear of the bottom
/// buttons). Tapping it opens a card BELOW the chip, so nothing under the person's finger
/// moves; the card has a fixed layout (one-line buttons and a reserved two-line note) and
/// closes by itself after a button is pressed. The latest status stays visible in the chip.
struct SimulatedUnitPanel: View {
    @Environment(AppModel.self) private var model
    @State private var expanded = false
    @State private var directMode = false
    /// What the last press did, in a sentence (shown in the card).
    @State private var note = ""
    /// The same in a few words (shown in the chip).
    @State private var status = ""

    var body: some View {
        VStack(spacing: 8) {
            chip
            if expanded {
                card
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.95, anchor: .top)),
                                            removal: .opacity))
            }
        }
        // On iPad the tabs sit in the middle of the top bar, so the chip goes just below
        // it. (It used to sit in the status bar, where newer systems no longer pass taps.)
        .padding(.top, isPad ? 56 : 2)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
    }

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    private var chip: some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: expanded ? "xmark" : "hand.tap")
                Text(expanded ? "Hide pretend buttons" : "Pretend model")
                    .fontWeight(.semibold)
                if !expanded && !status.isEmpty {
                    Text("· \(status)")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: isPad ? 22 : 28)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.amber, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? Text("Hide the pretend model's buttons")
                                     : Text("Pretend model's buttons"))
        .accessibilityValue(Text(status))
        .accessibilityIdentifier("sim.toggle")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No real model is attached. These stand in for the buttons on its body.")
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
            press(directMode ? "Mode button: back to green light" : "Mode button: yellow light (direct)",
                  id: "sim.modeButton") {
                directMode.toggle()
                let on = directMode
                Task { await model.simulatedUnit?.setDirectMode(on) }
                say(on ? "Yellow light on: the model is now its own Wi-Fi network." : "Green light on: the model is on home Wi-Fi.",
                    short: on ? "Yellow light" : "Green light")
            }
            press("Pair button: blue light flashes 30 s", id: "sim.pairButton") {
                Task { await model.simulatedUnit?.inject(.openPairWindow) }
                say("Blue light flashing: the model will accept a new device or read a QR code.",
                    short: "Blue light flashing")
            }
            press("Hold the QR code up to its camera", id: "sim.showQR") {
                guard let key = model.pendingProvisioningKey else {
                    say("There is no QR code on screen to show it.", short: "No QR code on screen")
                    return
                }
                Task {
                    await model.simulatedUnit?.setDirectMode(false)
                    await model.simulatedUnit?.simulateProvisioning(key: key)
                }
                directMode = false
                say("The model read the code and is joining your Wi-Fi.", short: "Read the QR code")
            }
            // Always two lines tall, so the card never changes height.
            Text(note.isEmpty ? " " : note)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(2, reservesSpace: true)
                .accessibilityIdentifier("sim.note")
        }
        .padding(10)
        .frame(width: 300, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.amber, lineWidth: 1))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
    }

    private func press(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            withAnimation(.snappy(duration: 0.2)) { expanded = false }
        } label: {
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier(id)
    }

    private func say(_ sentence: String, short: String) {
        note = sentence
        status = short
    }
}
