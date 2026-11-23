import GameController
import SwiftUI
import DomeProtocol
import DomeSession

/// Reads whichever game controller iOS recognises (Xbox, PlayStation, Switch Pro, 8BitDo,
/// MFi) through the extended gamepad profile, and drives the connected model with it.
/// Handlers run on the main queue and call the connection synchronously: no `Task` hops
/// between a stick moving and `drive`, so a release can never be overtaken (rule 2a).
@MainActor
@Observable
final class ControllerHub {
    static let shared = ControllerHub()

    /// Name of the controller in use, nil when none.
    private(set) var controllerName: String?
    /// Live values for the test area in controller settings.
    private(set) var leftStick: CGPoint = .zero
    private(set) var rightStick: CGPoint = .zero
    private(set) var pressed: Set<ControllerButton> = []
    /// A travelling action pressed on the controller, waiting for the on-screen "go ahead".
    var pendingTravel: ActionMode?

    /// While set, the next button press is handed here (remapping) instead of running its action.
    @ObservationIgnored var captureHandler: ((ControllerButton) -> Void)?

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var current: GCController?
    @ObservationIgnored private var filter = ControllerPressFilter()
    @ObservationIgnored private var driveLatch = ControllerStickLatch()
    @ObservationIgnored private var domeLatch = ControllerStickLatch()
    @ObservationIgnored private var lastDome = 0
    @ObservationIgnored private var users = 0
    /// A travelling action was started from the controller since the last stop.
    @ObservationIgnored private var startedMovingAction = false

    // MARK: Lifecycle

    func start(model: AppModel) {
        self.model = model
        users += 1
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [.GCControllerDidConnect, .GCControllerDidDisconnect,
                                          .GCControllerDidBecomeCurrent, .GCControllerDidStopBeingCurrent]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let isDisconnect = note.name == .GCControllerDidDisconnect
                let controller = note.object as? GCController
                let id = controller.map(ObjectIdentifier.init)
                MainActor.assumeIsolated {
                    self?.controllersChanged(disconnectedID: isDisconnect ? id : nil)
                }
            })
        }
        controllersChanged(disconnectedID: nil)
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        adopt(nil)
    }

    /// Something stopped the model: a held stick must be let go before it drives again.
    func noteStopped() {
        driveLatch.stop()
        domeLatch.stop()
        lastDome = 0
        startedMovingAction = false
    }

    /// The app lost focus. AppModel stops the model; here the controller lets go and must be
    /// re-centred before it drives again.
    func sceneBecameInactive() {
        let heldDrive = driveLatch.stop()
        let heldDome = domeLatch.stop()
        lastDome = 0
        filter.reset()
        if heldDrive || heldDome { model?.active?.release(.controller) }
    }

    // MARK: Controllers

    private func controllersChanged(disconnectedID: ObjectIdentifier?) {
        if let disconnectedID, let current, ObjectIdentifier(current) == disconnectedID {
            controllerLost()
        }
        let candidates = GCController.controllers().filter { $0.extendedGamepad != nil }
        let next = GCController.current.flatMap { c in candidates.first { $0 === c } } ?? candidates.first
        if next !== current { adopt(next) }
    }

    private func controllerLost() {
        let heldDrive = driveLatch.stop()
        let heldDome = domeLatch.stop()
        let ranAction = startedMovingAction
        startedMovingAction = false
        lastDome = 0
        filter.reset()
        pressed = []
        leftStick = .zero
        rightStick = .zero
        guard let connection = model?.active else { return }
        // Always let go, so a stick that was waiting to be re-centred does not block the next
        // controller.
        connection.release(.controller)
        // Stop when it was driving, or when an action it started may still be running.
        guard heldDrive || heldDome || (ranAction && connection.isBusyMoving) else { return }
        Task { await connection.stop(for: .controllerDisconnected) }
    }

    private func adopt(_ controller: GCController?) {
        if let old = current, let pad = old.extendedGamepad {
            detach(pad)
            model?.active?.release(.controller)
            driveLatch = ControllerStickLatch()
            domeLatch = ControllerStickLatch()
        }
        current = controller
        filter.reset()
        pressed = []
        leftStick = .zero
        rightStick = .zero
        controllerName = controller.map { $0.vendorName ?? String(localized: "Game controller") }
        model?.controllerName = controllerName
        guard let controller, let pad = controller.extendedGamepad else { return }
        controller.handlerQueue = .main
        latchHeldSticks(pad)
        attach(pad)
    }

    private func attach(_ pad: GCExtendedGamepad) {
        pad.leftThumbstick.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.leftStickChanged(x: Double(x), y: Double(y)) }
        }
        pad.rightThumbstick.valueChangedHandler = { [weak self] _, x, y in
            MainActor.assumeIsolated { self?.rightStickChanged(x: Double(x), y: Double(y)) }
        }
        for button in ControllerButton.allCases {
            Self.element(for: button, in: pad)?.pressedChangedHandler = { [weak self] _, _, isPressed in
                MainActor.assumeIsolated { self?.buttonChanged(button, pressed: isPressed) }
            }
        }
    }

    private func detach(_ pad: GCExtendedGamepad) {
        pad.leftThumbstick.valueChangedHandler = nil
        pad.rightThumbstick.valueChangedHandler = nil
        for button in ControllerButton.allCases {
            Self.element(for: button, in: pad)?.pressedChangedHandler = nil
        }
    }

    static func element(for button: ControllerButton, in pad: GCExtendedGamepad) -> GCControllerButtonInput? {
        switch button {
        case .a: pad.buttonA
        case .b: pad.buttonB
        case .x: pad.buttonX
        case .y: pad.buttonY
        case .leftShoulder: pad.leftShoulder
        case .rightShoulder: pad.rightShoulder
        case .leftTrigger: pad.leftTrigger
        case .rightTrigger: pad.rightTrigger
        case .dpadUp: pad.dpad.up
        case .dpadDown: pad.dpad.down
        case .dpadLeft: pad.dpad.left
        case .dpadRight: pad.dpad.right
        case .leftStickPress: pad.leftThumbstickButton
        case .rightStickPress: pad.rightThumbstickButton
        case .menu: pad.buttonMenu
        case .options: pad.buttonOptions
        }
    }

    /// The controller's own glyph for a button (for example a PlayStation cross), when the
    /// framework provides one.
    func symbol(for button: ControllerButton) -> String? {
        guard let pad = current?.extendedGamepad else { return nil }
        return Self.element(for: button, in: pad)?.sfSymbolsName
    }

    func hasButton(_ button: ControllerButton) -> Bool {
        guard let pad = current?.extendedGamepad else { return true }
        return Self.element(for: button, in: pad) != nil
    }

    // MARK: Input

    /// Whether the sticks may drive: connected, and not while the remap sheet is listening.
    /// Otherwise input is only shown, never sent, and a pushed stick is latched (rule 3).
    private var sticksLive: Bool {
        model?.active?.isConnected == true && captureHandler == nil
    }

    private func leftStickChanged(x: Double, y: Double) {
        leftStick = CGPoint(x: x, y: y)
        let value = ControllerStickMath.drive(x: x, y: y)
        let active = value.x != 0 || value.y != 0
        let target = model?.active
        switch driveLatch.event(active: active, live: sticksLive) {
        case .send: target?.drive(x: value.x, y: value.y, from: .controller)
        case .release: target?.drive(x: 0, y: 0, from: .controller)
        case .none: break
        }
    }

    private func rightStickChanged(x: Double, y: Double) {
        rightStick = CGPoint(x: x, y: y)
        let direction = ControllerStickMath.dome(x: x)
        let target = model?.active
        let live = sticksLive
        switch domeLatch.event(active: direction != 0, live: live) {
        case .send:
            if direction != lastDome {
                lastDome = direction
                target?.dome(direction, from: .controller)
            }
        case .release:
            lastDome = 0
            target?.dome(0, from: .controller)
        case .none:
            if !live { lastDome = 0 }
        }
    }

    /// A stick already pushed when a controller is adopted must be re-centred first.
    private func latchHeldSticks(_ pad: GCExtendedGamepad) {
        let left = ControllerStickMath.drive(x: Double(pad.leftThumbstick.xAxis.value),
                                             y: Double(pad.leftThumbstick.yAxis.value))
        _ = driveLatch.event(active: left.x != 0 || left.y != 0, live: false)
        let dome = ControllerStickMath.dome(x: Double(pad.rightThumbstick.xAxis.value))
        _ = domeLatch.event(active: dome != 0, live: false)
        lastDome = 0
    }

    private func buttonChanged(_ button: ControllerButton, pressed isPressed: Bool) {
        if isPressed { pressed.insert(button) } else { pressed.remove(button) }
        guard filter.update(button, pressed: isPressed) else { return }
        if let captureHandler {
            // A Stop button still stops while the remap sheet listens. When something was
            // moving the press is only a stop, never also a remap.
            if let model, model.bindings[button] == .emergencyStop, let connection = model.active {
                let wasMoving = connection.session.isDriving || connection.isBusyMoving
                perform(.emergencyStop, model: model)
                if wasMoving { return }
            }
            captureHandler(button)
            return
        }
        guard let model, let action = model.bindings[button] else { return }
        perform(action, model: model)
    }

    private func perform(_ action: ControllerAction, model: AppModel) {
        guard let connection = model.active else { return }
        if action == .emergencyStop {
            DriveHaptics.stop(model.settings.haptics)
            noteStopped()
            Task { await connection.emergencyStop() }
            return
        }
        guard connection.isConnected else { return }
        switch action {
        case .emergencyStop:
            break
        case .action(let raw):
            guard let mode = ActionMode(rawValue: raw) else { return }
            if mode.movesUnit, connection.isBusyMoving { return refuseWhileBusy() }
            if mode.movesUnit,
               DriveTravelConsent.shared.needsConfirmation(for: connection, gentle: model.settings.gentleMode) {
                pendingTravel = mode
            } else {
                if mode.movesUnit { startedMovingAction = true }
                Task { await connection.run(mode) }
            }
        case .nextSound:
            DriveSoundCycler.shared.playNext(on: connection, favourites: model.settings.favouriteSounds)
        case .sound(let id):
            guard let clip = SoundClip.all.first(where: { $0.id == id }) else { return }
            Task { await connection.play(clip) }
        case .takePhoto:
            Task { await DriveCaptureCenter.shared.takePhoto(from: connection) }
        case .toggleGentle:
            model.settings.gentleMode.toggle()
            DriveToaster.shared.show(model.settings.gentleMode ? String(localized: "Gentle mode on")
                                                               : String(localized: "Gentle mode off"),
                                     symbol: "tortoise.fill")
        }
    }

    /// A travelling action while something already runs would send a second `mode`.
    private func refuseWhileBusy() {
        DriveToaster.shared.show(String(localized: "Something is already running. Press Stop first."),
                                 symbol: "hand.raised.fill", problem: true)
    }

    /// The person agreed to the travelling action shown on screen.
    func confirmPendingTravel() {
        guard let mode = pendingTravel, let connection = model?.active else { return }
        pendingTravel = nil
        guard !connection.isBusyMoving else { return refuseWhileBusy() }
        DriveTravelConsent.shared.noteConfirmed(for: connection)
        startedMovingAction = true
        Task { await connection.run(mode) }
    }
}

/// Applied by Core to the main tabs, so a controller works on every tab. Also shows the
/// things a controller press can trigger anywhere: the "clear floor" question, the photo
/// permission help and short confirmations.
struct ControllerInputModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        @Bindable var hub = ControllerHub.shared
        @Bindable var capture = DriveCaptureCenter.shared
        let toaster = DriveToaster.shared
        let travelTitle = hub.pendingTravel.map { String(localized: "Start \($0.title)?") } ?? ""
        return content
            .onAppear { hub.start(model: model) }
            .onDisappear { hub.stop() }
            .onChange(of: model.active?.lastStop) { _, reason in
                if reason != nil { hub.noteStopped() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { hub.sceneBecameInactive() }
            }
            .alert(travelTitle, isPresented: Binding(get: { hub.pendingTravel != nil },
                                                     set: { if !$0 { hub.pendingTravel = nil } })) {
                Button("Start") { hub.confirmPendingTravel() }
                    .accessibilityIdentifier("drive.travelConfirm")
                Button("Cancel", role: .cancel) { hub.pendingTravel = nil }
            } message: {
                Text("Your model will move by itself. Make sure there's clear floor around it.")
            }
            .alert("Dome Pilot can't save to Photos", isPresented: $capture.showPermissionHelp) {
                Button("Open Settings") { DriveCaptureCenter.openSettings() }
                    .accessibilityIdentifier("drive.openSettings")
                Button("Not now", role: .cancel) {}
            } message: {
                Text("To keep photos and videos from your model's camera, allow Dome Pilot to add to your photo library in Settings.")
            }
            .overlay(alignment: .top) {
                if let toast = toaster.current, !toaster.drivingScreenVisible {
                    DriveToastView(toast: toast)
                        .padding(.horizontal, 16)
                        .padding(.top, 76)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .animation(.spring(response: 0.35), value: toaster.current)
    }
}
