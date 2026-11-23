import SwiftUI
import UIKit
import DomeProtocol
import DomeSession

/// The one driving screen: the camera picture behind, the joystick under the left thumb, the
/// dome under the right, Stop in the top trailing corner.
struct DriveScreen: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let connection = model.active {
            DriveContent(connection: connection)
                .id(ObjectIdentifier(connection))
        } else {
            DriveBackdrop(reason: .notConnected, onRetry: {}, onTurnCameraOn: {})
                .ignoresSafeArea()
        }
    }
}

private struct DriveContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    let connection: UnitConnection

    /// Bumped whenever control is taken away (stop, disappear, scene change): the touch
    /// controls then ignore the finger that is down until it lifts.
    @State private var resetToken = 0
    @State private var isVisible = false
    @State private var showSpeed = false
    @State private var coachStep = 0
    @State private var errorMessage: String?
    @State private var errorHide: Task<Void, Never>?
    @State private var battery = DriveLowBatteryWatch()
    /// The emergency-stop banner goes by itself after a few seconds; other reasons stay.
    @State private var stopBannerExpired = false
    @State private var stopBannerHide: Task<Void, Never>?

    private var capture: DriveCaptureCenter { DriveCaptureCenter.shared }
    private var name: String { DriveText.name(of: connection) }
    private var connected: Bool { connection.isConnected }
    /// A picture is on screen (the same rule `DriveCameraView` uses).
    private var hasPicture: Bool {
        model.settings.showCamera && connection.frame != nil
            && (connection.video == .streaming || connection.video == .stalled)
    }
    private var showCoach: Bool { connected && isVisible && !model.settings.hasSeenDrivingTips }

    /// The pretend-model chip now sits at the top of the screen, so nothing is reserved.
    private var simulatedPanelReserve: CGFloat { 0 }

    var body: some View {
        GeometryReader { proxy in
            let landscape = proxy.size.width > proxy.size.height
            let metrics = DriveMetrics(size: proxy.size, safeArea: proxy.safeAreaInsets, landscape: landscape,
                                       isPad: UIDevice.current.userInterfaceIdiom == .pad,
                                       bottomReserve: simulatedPanelReserve)
            ZStack {
                if landscape {
                    landscapeLayout(metrics)
                } else {
                    portraitLayout(metrics)
                }
                if !connected {
                    DriveConnectionOverlay(state: connection.connection, name: name, unitID: connection.unit.uuid,
                                           onPairAgain: pairAgain, onTryAgain: tryAgain,
                                           onChooseAnother: chooseAnother)
                        .padding(.top, 70)
                        .padding(.bottom, simulatedPanelReserve)
                        .transition(.opacity)
                }
                topLayer(metrics)
            }
        }
        .overlayPreferenceValue(DriveCoachAnchorKey.self) { anchors in
            if showCoach {
                DriveCoachOverlay(anchors: anchors, bottomReserve: simulatedPanelReserve, step: $coachStep) {
                    withAnimation { model.settings.hasSeenDrivingTips = true }
                }
                .transition(.opacity)
            }
        }
        .environment(\.colorScheme, .dark)
        .defersSystemGestures(on: .bottom)
        .animation(.easeInOut(duration: 0.2), value: connected)
        .onAppear(perform: appeared)
        .onDisappear(perform: disappeared)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { takeControlAway() }
        }
        .onChange(of: model.settings.showCamera) { updateCamera() }
        .onChange(of: connected) { _, isConnected in
            if !isConnected { takeControlAway() }
            if isConnected { DriveRetryTracker.shared.noteConnected(unit: connection.unit.uuid) }
            updateIdleTimer()
        }
        .onChange(of: connection.lastStop) { _, reason in
            // The controls forget the finger without reporting its end, so tell the
            // connection the touch let go (it waits for that before touch drives again).
            if reason != nil { takeControlAway() }
            scheduleStopBannerHide(for: reason)
        }
        .onChange(of: connection.lastError, initial: true) { _, message in
            guard let message else { return }
            showError(message)
            connection.lastError = nil
        }
        .onChange(of: connection.robot, initial: true) { _, state in
            battery.update(level: state.battery, charging: state.charging)
        }
        .onChange(of: connection.isRecording) { _, recording in
            if !recording { capture.recordingEndedElsewhere() }
        }
    }

    // MARK: Layouts

    /// iPhone landscape (the main driving layout) and iPad: the picture fills the screen and
    /// the thumbs sit at the bottom corners.
    private func landscapeLayout(_ m: DriveMetrics) -> some View {
        ZStack {
            camera(insets: EdgeInsets(), showsMessage: false)
                .ignoresSafeArea()
            scrims.ignoresSafeArea()
            // Thumbs in the bottom corners. Where the tab bar floats in the middle (iOS 26 and
            // later, and iPad), the corners go below its level, just clear of the home indicator.
            HStack(alignment: .bottom, spacing: 12) {
                joystick(m)
                Spacer(minLength: 0)
                domeControl(m)
            }
            .padding(.horizontal, m.sidePadding)
            .padding(.bottom, m.cornerBottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .ignoresSafeArea(.container, edges: m.cornersBelowTabBar ? .bottom : [])
            quickRow(m)
                .padding(.bottom, 8 + m.bottomReserve)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    /// iPhone portrait: the picture on top, the controls in the lower part.
    private func portraitLayout(_ m: DriveMetrics) -> some View {
        VStack(spacing: 0) {
            camera(insets: EdgeInsets(top: 150, leading: 0, bottom: 0, trailing: 0), showsMessage: true)
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 40)
                        .allowsHitTesting(false)
                }
                .clipped()
                .ignoresSafeArea(edges: .top)
            VStack(spacing: 14) {
                quickRow(m)
                HStack(alignment: .bottom) {
                    joystick(m)
                    Spacer(minLength: 12)
                    domeControl(m)
                }
            }
            .padding(.horizontal, m.sidePadding)
            .padding(.top, 14)
            .padding(.bottom, 10 + m.bottomReserve)
            .frame(maxWidth: .infinity)
            .background(Color(red: 0.03, green: 0.05, blue: 0.11))
        }
    }

    /// Status, speed, stop, camera tools and banners: always on top of everything else.
    private func topLayer(_ m: DriveMetrics) -> some View {
        VStack(spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    statusCard
                    speedChip
                }
                .layoutPriority(1)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 12) {
                    stopArea
                    cameraTools(vertical: true)
                }
            }
            .overlay(alignment: .top) {
                // Landscape: centred, below the status card's height, between the two columns.
                if m.landscape {
                    banners(m).frame(maxWidth: m.bannerWidth).padding(.top, 84)
                }
            }
            if !m.landscape { banners(m).frame(maxWidth: 560) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, m.sidePadding)
        .padding(.top, 8)
    }

    // MARK: Pieces

    private func camera(insets: EdgeInsets, showsMessage: Bool) -> some View {
        DriveCameraView(connection: connection, showCamera: model.settings.showCamera, insets: insets,
                        // While the connection overlay is up it explains; the backdrop's own
                        // message would sit behind the card.
                        showsMessage: showsMessage && connected,
                        fit: model.settings.cameraFit, boost: model.settings.cameraBoost) {
            model.settings.showCamera = true
        }
    }

    /// The camera notice for the banner stack: a frozen picture anywhere; in landscape, also
    /// why there is no picture (portrait says it on the backdrop itself).
    private func cameraNotice(landscape: Bool) -> DriveNoPictureReason? {
        guard connected else { return nil }
        let showCamera = model.settings.showCamera
        if showCamera, hasPicture {
            return connection.video == .stalled ? .froze : nil
        }
        guard landscape else { return nil }
        return DriveNoPictureReason.from(video: connection.video, showCamera: showCamera, connected: connected)
    }

    /// Soft darkening at the top and bottom so labels read over any picture.
    private var scrims: some View {
        VStack {
            LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 110)
            Spacer()
            LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .top, endPoint: .bottom)
                .frame(height: 150)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name)
                .font(.headline)
                .lineLimit(1)
                .accessibilityIdentifier("drive.modelName")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    ConnectionPill(state: connection.connection).fixedSize()
                    BatteryBadge(state: connection.robot).fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    ConnectionPill(state: connection.connection)
                    BatteryBadge(state: connection.robot)
                }
            }
        }
        .padding(10)
        // Darker than the other chips: the battery text must read over a bright picture.
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var speedChip: some View {
        Button {
            showSpeed = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: model.settings.effectiveSpeedLimit < 0.5 ? "tortoise.fill" : "hare.fill")
                VStack(alignment: .leading, spacing: 0) {
                    Text("Speed").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    Text(speedSummary).font(.subheadline.weight(.semibold)).monospacedDigit()
                }
                Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .background(.ultraThinMaterial, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Speed"))
        .accessibilityValue(Text(speedSummary))
        .accessibilityHint(Text("Change how fast your model drives, and turn gentle mode on or off"))
        .accessibilityIdentifier("drive.speedChip")
        .popover(isPresented: $showSpeed, arrowEdge: .top) {
            DriveSpeedPanel(model: model)
                .presentationCompactAdaptation(.popover)
        }
    }

    private var speedSummary: String {
        let percent = Int((model.settings.effectiveSpeedLimit * 100).rounded())
        return model.settings.gentleMode
            ? String(localized: "Gentle, \(percent)%")
            : String(localized: "\(percent)%")
    }

    private var stopArea: some View {
        let running = DriveText.runningTitle(connection, sequences: model.sequences)
        return VStack(alignment: .trailing, spacing: 6) {
            StopButton(compact: running == nil, action: emergencyStop)
                .overlay {
                    if running != nil { DrivePulseRing() }
                }
                .driveCoachTarget(.stop)
            if let running {
                Text("\(running) is running")
                    .font(.subheadline.weight(.bold))
                    .lineLimit(2)
                    .multilineTextAlignment(.trailing)
                    .frame(minWidth: 150, alignment: .trailing)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Theme.stopRed.opacity(0.9), in: Capsule())
                    .accessibilityIdentifier("drive.runningLabel")
            }
        }
    }

    private func cameraTools(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            DriveRoundButton(symbol: "camera.fill", label: Text("Take photo"), id: "drive.photoButton",
                             enabled: connected && hasPicture && !capture.isBusy) {
                DriveHaptics.press(model.settings.haptics)
                Task { await capture.takePhoto(from: connection) }
            }
            DriveRoundButton(symbol: connection.isRecording ? "stop.fill" : "record.circle",
                             label: connection.isRecording ? Text("Stop recording") : Text("Record video"),
                             id: "drive.recordButton",
                             // Stopping (and saving) a recording works even while not connected.
                             enabled: connection.isRecording || (connected && hasPicture),
                             tint: connection.isRecording ? Theme.stopRed : nil) {
                DriveHaptics.press(model.settings.haptics)
                Task { await capture.toggleRecording(on: connection) }
            }
            DriveRoundButton(symbol: model.settings.cameraFit ? "arrow.up.left.and.arrow.down.right"
                                                              : "arrow.down.right.and.arrow.up.left",
                             label: model.settings.cameraFit ? Text("Fill the screen with the picture")
                                                             : Text("Show the whole picture"),
                             id: "drive.fitButton",
                             enabled: hasPicture) {
                DriveHaptics.press(model.settings.haptics)
                model.settings.cameraFit.toggle()
            }
        }
    }

    private func banners(_ m: DriveMetrics) -> some View {
        VStack(spacing: 8) {
            if let toast = DriveToaster.shared.current {
                DriveToastView(toast: toast)
            }
            if connection.isRecording, let started = capture.recordingStarted {
                DriveRecordingBadge(started: started)
            }
            if battery.visible {
                DriveBanner(symbol: "battery.25", text: Text("Battery low — put your model on charge soon"),
                            style: .warning, id: "drive.lowBatteryBanner") {
                    withAnimation { battery.visible = false }
                }
            }
            if let reason = cameraNotice(landscape: m.landscape) {
                DriveCameraNotice(reason: reason, onRetry: { connection.retryCamera() },
                                  onTurnCameraOn: { model.settings.showCamera = true })
            }
            // While not connected the overlay explains; the stop reason shows again after.
            if connected, let explanation = stopBannerText {
                DriveBanner(symbol: "octagon.fill", text: Text(explanation), style: .stop, id: "drive.stopBanner")
            }
            if let errorMessage {
                DriveBanner(symbol: "exclamationmark.triangle.fill", text: Text(errorMessage),
                            style: .warning, id: "drive.errorBanner") {
                    withAnimation { self.errorMessage = nil }
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: connection.lastStop)
        .animation(.spring(response: 0.35), value: DriveToaster.shared.current)
        .animation(.easeInOut(duration: 0.2), value: battery.visible)
    }

    private func joystick(_ m: DriveMetrics) -> some View {
        DriveJoystick(diameter: m.joystick, isEnabled: connected, resetToken: resetToken,
                      haptics: model.settings.haptics) { x, y in
            connection.drive(x: x, y: y, from: .touch)
        }
        .driveCoachTarget(.joystick)
    }

    private func domeControl(_ m: DriveMetrics) -> some View {
        DriveDomeControl(buttonSize: m.domeButton, isEnabled: connected, resetToken: resetToken,
                         haptics: model.settings.haptics) { direction in
            connection.dome(direction, from: .touch)
        }
        .driveCoachTarget(.dome)
    }

    private func quickRow(_ m: DriveMetrics) -> some View {
        let upcoming = DriveSoundCycler.shared.upcoming(favourites: model.settings.favouriteSounds)
        return HStack(alignment: .top, spacing: m.quickSpacing) {
            DriveQuickButton(symbol: "speaker.wave.2.fill", title: Text("Play a sound"),
                             detail: upcoming.title, id: "drive.quick.sound", enabled: connected) {
                DriveHaptics.press(model.settings.haptics)
                // playNext says which sound in a toast.
                DriveSoundCycler.shared.playNext(on: connection, favourites: model.settings.favouriteSounds)
            }
            ForEach([ActionMode.shakeHead, .propArm, .frontLED]) { mode in
                DriveQuickButton(symbol: mode.symbol, title: Text(mode.title), detail: nil,
                                 id: "drive.quick.\(mode.key)", enabled: connected) {
                    DriveHaptics.press(model.settings.haptics)
                    DriveToaster.shared.show(String(localized: "Sent: \(mode.title)"), symbol: "checkmark.circle.fill")
                    Task { await connection.run(mode) }
                }
            }
        }
        .driveCoachTarget(.quickRow)
    }

    // MARK: Behaviour

    private func appeared() {
        isVisible = true
        DriveToaster.shared.drivingScreenVisible = true
        updateCamera()
        updateIdleTimer()
        DriveScenarioRunner.applyOnce(DriveScenario.current(model), model: model, connection: connection,
                                      battery: $battery)
    }

    private func disappeared() {
        isVisible = false
        DriveToaster.shared.drivingScreenVisible = false
        takeControlAway()
        if connection.isRecording {
            Task { await capture.stopRecording(on: connection) }
        }
        updateCamera()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func updateCamera() {
        connection.setCameraWanted(isVisible && model.settings.showCamera)
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = isVisible && connected
    }

    /// Lets go of everything the on-screen controls hold and makes them ignore the fingers
    /// that are still down.
    private func takeControlAway() {
        connection.release(.touch)
        resetToken += 1
    }

    private func emergencyStop() {
        DriveHaptics.stop(model.settings.haptics)
        takeControlAway()
        ControllerHub.shared.noteStopped()
        // A second press while the reason is unchanged shows the banner again.
        if connection.lastStop == .emergencyStop { scheduleStopBannerHide(for: .emergencyStop) }
        Task { await connection.emergencyStop() }
    }

    /// The stop explanation to show, if any. The emergency-stop one goes after a few seconds
    /// and gives way to a toast (both would sit in the same spot).
    private var stopBannerText: String? {
        guard let reason = connection.lastStop else { return nil }
        if reason == .emergencyStop, stopBannerExpired || DriveToaster.shared.current != nil { return nil }
        return reason.explanation
    }

    private func scheduleStopBannerHide(for reason: StopReason?) {
        stopBannerHide?.cancel()
        stopBannerExpired = false
        guard reason == .emergencyStop else { return }
        stopBannerHide = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation { stopBannerExpired = true }
        }
    }

    private func showError(_ message: String) {
        withAnimation { errorMessage = message }
        errorHide?.cancel()
        errorHide = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            withAnimation { errorMessage = nil }
        }
    }

    private func pairAgain() {
        Task {
            await saveRecording()
            await model.disconnect()
        }
    }

    private func tryAgain() {
        let unit = connection.unit
        guard !DriveRetryTracker.shared.busy else { return }
        DriveRetryTracker.shared.noteTrying(unit: unit.uuid)
        Task {
            await saveRecording()
            await model.disconnect()
            model.connect(to: unit)
        }
    }

    private func chooseAnother() {
        Task {
            await saveRecording()
            await model.disconnect()
        }
    }

    /// Leaving from the overlay: a recording still running is stopped and saved first.
    private func saveRecording() async {
        guard connection.isRecording else { return }
        await capture.stopRecording(on: connection)
    }
}

// MARK: - Sizes

struct DriveMetrics {
    let landscape: Bool
    let joystick: CGFloat
    let domeButton: CGFloat
    let sidePadding: CGFloat
    let quickSpacing: CGFloat
    let bannerWidth: CGFloat
    let bottomReserve: CGFloat
    /// Landscape: the thumb controls may sit below the tab bar's level (it floats in the
    /// middle of the bottom edge on iOS 26 and later, and at the top on iPad from iPadOS 18).
    let cornersBelowTabBar: Bool
    let cornerBottom: CGFloat

    init(size: CGSize, safeArea: EdgeInsets, landscape: Bool, isPad: Bool, bottomReserve: CGFloat) {
        self.landscape = landscape
        self.bottomReserve = bottomReserve
        if #available(iOS 26, *) {
            cornersBelowTabBar = true
        } else if #available(iOS 18, *) {
            cornersBelowTabBar = isPad
        } else {
            cornersBelowTabBar = false
        }
        cornerBottom = cornersBelowTabBar ? max(safeArea.bottom > 0 ? 24 : 12, 12) : 10
        let cap: CGFloat = isPad ? 200 : (landscape ? 160 : 170)
        if landscape {
            // Height the left column has: from the top of the safe area to the corner's bottom,
            // less the status card and speed chip above the stick and its label below.
            let columnHeight = size.height + (cornersBelowTabBar ? safeArea.bottom - cornerBottom : -10)
            let byHeight = columnHeight - 140 - 28
            joystick = max(110, min(cap, byHeight, size.width * 0.22))
        } else {
            joystick = max(130, min(cap, size.width * 0.42))
        }
        domeButton = max(Theme.minimumTarget, min(isPad ? 84 : 72, joystick * 0.45))
        sidePadding = isPad ? 28 : 16
        quickSpacing = isPad ? 16 : 8
        bannerWidth = max(260, min(420, size.width - 2 * 175))
    }
}

// MARK: - Low battery

/// Shows the low-battery banner once each time the level drops under 20 %, not again until
/// it has been charged.
struct DriveLowBatteryWatch {
    var warned = false
    var visible = false
    /// Review hook (`-driveScenario lowBattery`): keep the banner up whatever the level.
    var forced = false

    mutating func update(level: Int?, charging: ChargingState?) {
        guard let level, !forced else { return }
        let onCharge = charging == .charging || charging == .full
        if level < 20, !onCharge {
            if !warned {
                warned = true
                visible = true
            }
        } else if onCharge || level >= 25 {
            warned = false
            visible = false
        }
    }
}
