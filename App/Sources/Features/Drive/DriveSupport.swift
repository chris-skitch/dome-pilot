import SwiftUI
import UIKit
import DomeProtocol
import DomeSession

/// Small shared helpers for the driving screen and controller support. Everything here is
/// prefixed `Drive…` because all feature folders compile into one module.
enum DriveText {
    /// The name to show for the connected model: what the model reports, else the saved name.
    @MainActor
    static func name(of connection: UnitConnection) -> String {
        if let name = connection.robot.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return connection.unit.name
    }

    /// "iPhone" or "iPad", for sentences like "this iPhone".
    @MainActor
    static var deviceWord: String {
        UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "iPad") : String(localized: "iPhone")
    }

    /// What is moving the model by itself right now, for "Patrol is running".
    @MainActor
    static func runningTitle(_ connection: UnitConnection, sequences: [SavedSequence]) -> String? {
        if let mode = connection.actionInProgress { return mode.title }
        if let id = connection.runningSequenceID {
            return sequences.first { $0.id == id }?.name ?? String(localized: "Your sequence")
        }
        return nil
    }
}

/// Which sound "Next sound" plays: the favourites in order, or every sound from the first
/// when nothing is favourited. Shared by the quick row and the controller.
@MainActor
final class DriveSoundCycler {
    static let shared = DriveSoundCycler()
    private var position = 0

    /// Pure rule, testable: the clip at `position` in the play order.
    nonisolated static func clip(at position: Int, favourites: [Int]) -> SoundClip {
        let valid = favourites.compactMap { id in SoundClip.all.first { $0.id == id } }
        let order = valid.isEmpty ? SoundClip.all : valid
        let index = ((position % order.count) + order.count) % order.count
        return order[index]
    }

    func upcoming(favourites: [Int]) -> SoundClip {
        Self.clip(at: position, favourites: favourites)
    }

    func playNext(on connection: UnitConnection, favourites: [Int]) {
        let clip = upcoming(favourites: favourites)
        position += 1
        DriveToaster.shared.show(String(localized: "Playing: \(clip.title)"), symbol: "speaker.wave.2.fill")
        Task { await connection.play(clip) }
    }
}

/// "Ask before the model travels by itself": the first time in each connection, and every
/// time in gentle mode.
@MainActor
final class DriveTravelConsent {
    static let shared = DriveTravelConsent()
    func needsConfirmation(for connection: UnitConnection, gentle: Bool) -> Bool {
        gentle || !connection.travelConfirmed
    }

    func noteConfirmed(for connection: UnitConnection) {
        connection.travelConfirmed = true
    }
}

@MainActor
enum DriveHaptics {
    /// The joystick left or came back to the centre.
    static func tick(_ enabled: Bool) {
        guard enabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// A button press that does something (a quick action, a photo).
    static func press(_ enabled: Bool) {
        guard enabled else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// The stop button.
    static func stop(_ enabled: Bool) {
        guard enabled else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}

/// A short message that appears briefly at the top of the screen ("Saved to Photos").
/// Rendered by `ControllerInputModifier`, so it shows on every tab.
@MainActor
@Observable
final class DriveToaster {
    struct Toast: Equatable, Identifiable {
        let id = UUID()
        let text: String
        let symbol: String
        var isProblem = false
    }

    static let shared = DriveToaster()
    private(set) var current: Toast?
    /// The driving screen shows toasts in its own banner stack; elsewhere the modifier does.
    var drivingScreenVisible = false
    @ObservationIgnored private var hideTask: Task<Void, Never>?

    func show(_ text: String, symbol: String, problem: Bool = false) {
        current = Toast(text: text, symbol: symbol, isProblem: problem)
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(problem ? 4 : 3))
            guard !Task.isCancelled else { return }
            self?.current = nil
        }
    }
}

struct DriveToastView: View {
    let toast: DriveToaster.Toast

    var body: some View {
        Label(toast.text, systemImage: toast.symbol)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .foregroundStyle(toast.isProblem ? Color.white : Color.primary)
            .background(toast.isProblem ? AnyShapeStyle(Theme.stopRed) : AnyShapeStyle(.regularMaterial),
                        in: Capsule())
            .shadow(color: .black.opacity(0.2), radius: 6, y: 2)
            .frame(maxWidth: 420)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("drive.toast")
            .accessibilityAddTraits(.updatesFrequently)
    }
}

/// Test and review hook: `-simulated -driveScenario <name>` puts the simulated model into
/// a state that is otherwise hard to reach, so every designed state can be screenshotted.
/// Does nothing without `-simulated`.
enum DriveScenario: String {
    case reconnecting, unauthorized, cameraInUse, cameraFroze, cameraOff, lowBattery, busy, noTips

    @MainActor
    static func current(_ model: AppModel) -> DriveScenario? {
        guard model.environment.isSimulated else { return nil }
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-driveScenario"), i + 1 < args.count else { return nil }
        return DriveScenario(rawValue: args[i + 1])
    }
}

/// How the person's attempts to get the model back are going. Lives outside the driving
/// screen because "Try again" replaces the connection (and so the screen's state).
@MainActor
@Observable
final class DriveRetryTracker {
    static let shared = DriveRetryTracker()

    /// How long "Trying again…" shows at least, so a tap is always seen.
    static let busyFor: TimeInterval = 2
    /// After this long without the model, the overlay suggests switching it off and on.
    static let stuckAfter: TimeInterval = 30

    private(set) var attempts = 0
    private(set) var busy = false
    /// When the model was last lost (or a first connection began) for `unitID`.
    private(set) var troubleSince: Date?
    @ObservationIgnored private var unitID: String?
    @ObservationIgnored private var busyEnd: Task<Void, Never>?

    /// The overlay is up for this model.
    func noteTrouble(unit: String) {
        if unitID != unit { reset(for: unit) }
        if troubleSince == nil { troubleSince = Date() }
    }

    /// The person tapped "Try again".
    func noteTrying(unit: String) {
        if unitID != unit { reset(for: unit) }
        if troubleSince == nil { troubleSince = Date() }
        attempts += 1
        busy = true
        busyEnd?.cancel()
        busyEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.busyFor))
            guard !Task.isCancelled else { return }
            self?.busy = false
        }
    }

    /// Connected again: start afresh next time.
    func noteConnected(unit: String) {
        reset(for: unit)
    }

    private func reset(for unit: String) {
        unitID = unit
        attempts = 0
        busy = false
        busyEnd?.cancel()
        troubleSince = nil
    }
}
