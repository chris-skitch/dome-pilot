import CoreGraphics
import Foundation
import Observation
import DomeProtocol
import DomeSession
import DomeVideo

/// Where driving input comes from. Used to arbitrate between on-screen controls and a
/// game controller (PROTOCOL.md safety rule 2b).
enum InputSource: Hashable {
    case touch, controller
}

// MARK: InputArbiter begin

/// Who owns one control (driving or the dome) between the input sources.
/// Rule 2b: whichever source pressed most recently owns it; when it releases, the result is
/// "released", and the source it took over from does not get control back until that source
/// has let go too. Rule 3: a source that was holding when the model was stopped must let go
/// before it counts again.
struct InputArbiter {
    enum Decision: Equatable {
        /// Send the held value.
        case send
        /// Send "released".
        case release
        /// Send nothing.
        case ignore
    }

    private(set) var owner: InputSource?
    /// Sources whose held values are ignored until they send a release.
    private(set) var blocked: Set<InputSource> = []

    mutating func input(held: Bool, from source: InputSource) -> Decision {
        if held {
            if blocked.contains(source) { return .ignore }
            if let owner, owner != source { blocked.insert(owner) }
            owner = source
            return .send
        }
        blocked.remove(source)
        guard owner == source || owner == nil else { return .ignore }
        owner = nil
        return .release
    }

    /// Control was taken away: the source that was holding must let go first.
    mutating func stop() {
        if let owner { blocked.insert(owner) }
        owner = nil
    }
}

// MARK: InputArbiter end

/// One live connection to a unit: the control session, the camera, and everything the
/// screens need to show. All screens drive the unit through this class, never through
/// `RobotSession` directly, so the safety rules are applied in one place.
@MainActor
@Observable
final class UnitConnection {
    let unit: SavedUnit
    let isDemo: Bool

    private(set) var connection: ConnectionState = .idle
    private(set) var robot = RobotState()
    private(set) var video: VideoState = .idle
    /// The latest camera frame, upright. Nil until the camera delivers one.
    private(set) var frame: CGImage?
    /// Why the unit was last stopped by something other than the person letting go.
    private(set) var lastStop: StopReason?
    /// Index of the sequence step in progress, nil when none is running.
    private(set) var sequenceStep: Int?
    private(set) var runningSequenceID: UUID?
    /// A travelling built-in action was started and may still be running.
    private(set) var actionInProgress: ActionMode?
    /// A short message for a banner when a command fails. Screens clear it once shown.
    var lastError: String?
    /// The person has confirmed "the floor is clear" once on this connection. Shared by
    /// every screen and the controller so the question is asked once, not once per area.
    var travelConfirmed = false
    /// True while a photo/recording is being captured, for UI feedback.
    private(set) var isRecording = false

    @ObservationIgnored let session: RobotSession
    @ObservationIgnored let feed: VideoFeed
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var driveArbiter = InputArbiter()
    @ObservationIgnored private var domeArbiter = InputArbiter()
    @ObservationIgnored private var cameraWanted = false
    /// Camera start/stop requests, run one after another in the order they were made.
    @ObservationIgnored private var cameraTask: Task<Void, Never>?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    /// Counts stops, so an action whose send raced a stop is not shown as running.
    @ObservationIgnored private var stopCount = 0
    /// A step of the sequence started last has been reported, so its end (nil) is its own.
    @ObservationIgnored private var sequenceStepSeen = false
    /// Set by the screen that started a recording: keeps a recording that is still running
    /// when the connection is shut down (the person left), instead of deleting it.
    @ObservationIgnored var recordingSaver: (@MainActor (URL) async -> Void)?
    @ObservationIgnored private var actionTimer: Task<Void, Never>?
    @ObservationIgnored private var recorder: FrameRecorder?
    @ObservationIgnored private var recordingTask: Task<Void, Never>?
    @ObservationIgnored private var latestFrame: VideoFrame?

    init(unit: SavedUnit, identity: ClientIdentity, transportFactory: any TransportFactory, speedLimit: Double) {
        self.unit = unit
        self.isDemo = unit.isDemo
        let endpoint = UnitEndpoint(host: unit.lastHost)
        session = RobotSession(endpoint: endpoint, identity: identity, transportFactory: transportFactory)
        feed = VideoFeed(endpoint: endpoint, transportFactory: transportFactory)
        session.setSpeedLimit(speedLimit)
    }

    // MARK: Lifecycle

    func start() {
        guard tasks.isEmpty else { return }
        let session = session, feed = feed
        tasks.append(Task { [weak self] in
            for await state in session.connectionStates() { self?.connectionChanged(state) }
        })
        if !isDemo {
            // Connection events go to a small file on the device (see ConnectionLogFile).
            let host = unit.lastHost
            tasks.append(Task {
                await ConnectionLogFile.shared.write("--- session to \(host)")
                for await entry in session.log() where entry.direction == .note {
                    await ConnectionLogFile.shared.write(entry.text, at: entry.date)
                }
            })
            tasks.append(Task {
                for await state in feed.states() {
                    await ConnectionLogFile.shared.write("camera: \(state)")
                }
            })
        }
        tasks.append(Task { [weak self] in
            for await state in session.robotStates() { self?.robot = state }
        })
        tasks.append(Task { [weak self] in
            for await step in session.sequenceProgress() {
                guard let self else { continue }
                self.sequenceStep = step
                // The old sequence's end, reported after a new one was started, must not
                // clear the new one.
                if step != nil {
                    self.sequenceStepSeen = true
                } else if self.sequenceStepSeen {
                    self.runningSequenceID = nil
                }
            }
        })
        tasks.append(Task { [weak self] in
            for await state in feed.states() { await self?.videoChanged(state) }
        })
        tasks.append(Task { [weak self] in
            for await frame in feed.uprightFrames() {
                // A late frame must not reappear after the camera was refused or turned off.
                guard let self, self.cameraWanted, self.video == .streaming || self.video == .stalled
                        || self.video == .connecting else { continue }
                self.frame = frame.image
            }
        })
        tasks.append(Task { [weak self] in
            for await frame in feed.frames() { self?.latestFrame = frame }
        })
        startTask = Task { await session.start() }
    }

    /// Stops the unit, closes both sockets and ends every observer.
    func shutDown() async {
        releaseAll()
        actionTimer?.cancel()
        // A start still on its way must land first, so the stop below ends it.
        await startTask?.value
        // A recording still running is kept (handed to whoever started it), not deleted.
        let saver = recordingSaver
        if let url = await stopRecording(save: saver != nil), let saver {
            Task { await saver(url) }
        }
        enqueueCamera { await $0.stop() }
        await cameraTask?.value
        await session.stop()
        for task in tasks { task.cancel() }
        tasks.removeAll()
        connection = .idle
        video = .idle
    }

    var isConnected: Bool { connection == .connected }
    var host: String { unit.lastHost }

    func updateHost(_ host: String) async {
        await session.updateEndpoint(UnitEndpoint(host: host))
    }

    // MARK: Driving (safety rules 1, 2a, 2b)

    /// Stick position from one input source. x: -1 left … 1 right, y: -1 back … 1 forward.
    /// Whichever source moved most recently owns the stick; when the owner releases, the
    /// result is "released", never a fall-back to the other source (see `InputArbiter`).
    func drive(x: Double, y: Double, from source: InputSource) {
        let held = abs(x) > 0.001 || abs(y) > 0.001
        switch driveArbiter.input(held: held, from: source) {
        case .send:
            // Only input that actually drives clears the stop banner.
            lastStop = nil
            session.setDrive(x: x, y: y)
        case .release:
            session.setDrive(x: 0, y: 0)
        case .ignore:
            break
        }
    }

    /// Dome direction from one input source: -1 left, 0 released, 1 right.
    func dome(_ direction: Int, from source: InputSource) {
        switch domeArbiter.input(held: direction != 0, from: source) {
        case .send:
            lastStop = nil
            session.setDome(direction: direction)
        case .release:
            session.setDome(direction: 0)
        case .ignore:
            break
        }
    }

    /// Releases everything one source was holding (finger lifted, touch cancelled,
    /// controller unplugged).
    func release(_ source: InputSource) {
        drive(x: 0, y: 0, from: source)
        dome(0, from: source)
    }

    /// Takes control away from every source; one that was holding must let go first.
    private func releaseAll() {
        driveArbiter.stop()
        domeArbiter.stop()
        session.setDrive(x: 0, y: 0)
        session.setDome(direction: 0)
    }

    func setSpeedLimit(_ limit: Double) {
        session.setSpeedLimit(limit)
    }

    /// The big red button. Stops driving, the dome, any built-in action and any sequence.
    func emergencyStop() async {
        await stop(for: .emergencyStop)
    }

    /// Stops the unit for a reason other than the person letting go, and remembers why.
    func stop(for reason: StopReason) async {
        releaseAll()
        stopCount += 1
        actionTimer?.cancel()
        actionInProgress = nil
        runningSequenceID = nil
        lastStop = reason
        await session.stopAll(reason: reason)
    }

    // MARK: Actions, sounds, sequences

    /// Whether anything that moves the unit by itself is running, so the stop button
    /// should be prominent.
    var isBusyMoving: Bool { actionInProgress != nil || runningSequenceID != nil }

    func run(_ mode: ActionMode) async {
        let stops = stopCount
        await attempt {
            try await self.session.runAction(mode)
            // A stop during the send dropped the mode or ended it: nothing is running.
            if mode.movesUnit, stops == self.stopCount { self.noteActionStarted(mode) }
        }
    }

    private func noteActionStarted(_ mode: ActionMode) {
        actionInProgress = mode
        actionTimer?.cancel()
        actionTimer = Task { [weak self] in
            try? await Task.sleep(for: mode.defaultDuration + .seconds(1))
            guard !Task.isCancelled else { return }
            if self?.actionInProgress == mode { self?.actionInProgress = nil }
        }
    }

    func play(_ clip: SoundClip) async {
        await attempt { try await self.session.send(.playSound(id: clip.id, interrupt: true)) }
    }

    func run(_ sequence: SavedSequence) async {
        guard !sequence.steps.isEmpty else { return }
        sequenceStepSeen = false
        runningSequenceID = sequence.id
        await attempt {
            try await self.session.runSequence(sequence.steps, loop: sequence.loops)
        }
        if lastError != nil { runningSequenceID = nil }
    }

    func cancelSequence() async {
        runningSequenceID = nil
        await session.cancelSequence()
    }

    // MARK: Settings on the unit

    func setMute(_ on: Bool) async {
        await requestAndApply(.mute(enable: on)) { $0.mute = on }
    }

    func setFaceDetection(_ on: Bool) async {
        await requestAndApply(.faceDetection(enable: on)) { $0.faceDetection = on }
    }

    func setVoiceRecognition(_ on: Bool) async {
        await requestAndApply(.voiceRecognition(enable: on)) { $0.voiceRecognition = on }
    }

    /// The unit accepts names of 1 to 16 characters.
    func rename(_ name: String) async -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...16).contains(trimmed.count) else {
            lastError = String(localized: "Names must be 1 to 16 characters.")
            return false
        }
        await requestAndApply(.changeName(trimmed)) { $0.name = trimmed }
        return lastError == nil
    }

    func powerOff() async {
        await stop(for: .sessionEnded)
        await attempt { _ = try await self.session.request(.powerOff) }
    }

    func pairedClients() async -> [PairedClient] {
        do {
            return try await session.request(.pairedList).pairedClients ?? []
        } catch {
            lastError = Self.describe(error)
            return []
        }
    }

    /// Removes one client from the unit's paired list. Never sends a null uuid, which
    /// would remove every client including this app.
    func unpair(_ client: PairedClient) async -> [PairedClient] {
        do {
            return try await session.request(.unpair(uuid: client.uuid)).pairedClients ?? []
        } catch {
            lastError = Self.describe(error)
            return []
        }
    }

    // MARK: Camera

    /// The camera allows one viewer, so it runs only while a screen that shows it is up.
    func setCameraWanted(_ wanted: Bool) {
        guard wanted != cameraWanted else { return }
        cameraWanted = wanted
        if wanted {
            enqueueCamera { await $0.start() }
        } else {
            frame = nil
            enqueueCamera { await $0.stop() }
        }
    }

    func retryCamera() {
        enqueueCamera { feed in
            await feed.stop()
            await feed.start()
        }
    }

    /// Runs camera requests one after another, so the camera ends up as last asked.
    private func enqueueCamera(_ work: @escaping @Sendable (VideoFeed) async -> Void) {
        let previous = cameraTask, feed = feed
        cameraTask = Task {
            await previous?.value
            await work(feed)
        }
    }

    /// JPEG data of the current frame, upright, or nil when there is no picture.
    func snapshotData() -> Data? {
        latestFrame.flatMap(Snapshot.jpegData(from:))
    }

    func startRecording() {
        guard recorder == nil else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("dome-pilot-\(Int(Date().timeIntervalSince1970)).mp4")
        let recorder = FrameRecorder(outputURL: url)
        self.recorder = recorder
        isRecording = true
        let feed = feed
        recordingTask = Task {
            for await frame in feed.frames() {
                if Task.isCancelled { break }
                try? await recorder.append(frame)
            }
        }
    }

    /// Ends a recording. Returns the movie file when `save` is true and frames were captured.
    @discardableResult
    func stopRecording(save: Bool = true) async -> URL? {
        guard let recorder else { return nil }
        recordingSaver = nil
        recordingTask?.cancel()
        recordingTask = nil
        self.recorder = nil
        isRecording = false
        let url = try? await recorder.finish()
        if !save, let url { try? FileManager.default.removeItem(at: url) }
        return save ? url : nil
    }

    // MARK: Internals

    private func connectionChanged(_ state: ConnectionState) {
        let wasConnected = connection == .connected
        connection = state
        if wasConnected, state != .connected {
            // The session has already stopped its loops; make the UI agree and require
            // a fresh press after reconnecting (safety rule 3).
            driveArbiter.stop()
            domeArbiter.stop()
            actionInProgress = nil
            runningSequenceID = nil
            if state != .idle { lastStop = .connectionLost }
        }
    }

    private func videoChanged(_ state: VideoState) async {
        let wasStreaming = video == .streaming
        video = state
        if state != .streaming { frame = state == .stalled ? frame : nil }
        // Losing the picture while driving by camera stops the unit.
        if wasStreaming, state != .streaming, state != .idle, session.isDriving || isBusyMoving {
            await stop(for: .videoStalled)
        }
    }

    private func requestAndApply(_ command: RobotCommand, apply: @escaping (inout RobotState) -> Void) async {
        await attempt {
            _ = try await self.session.request(command)
            apply(&self.robot)
        }
    }

    private func attempt(_ work: @escaping @MainActor () async throws -> Void) async {
        do {
            lastError = nil
            try await work()
        } catch is CancellationError {
        } catch {
            lastError = Self.describe(error)
        }
    }

    static func describe(_ error: Error) -> String {
        switch error as? SessionError {
        case .notConnected: String(localized: "Not connected to your model.")
        case .timedOut: String(localized: "Your model didn't answer. Try again.")
        case .unauthorized: String(localized: "Your model no longer recognises this device. Pair it again.")
        case .rejected(let code): String(localized: "Your model refused that (code \(code)).")
        case .useDriveAPI, .forbidden: String(localized: "That command isn't allowed.")
        case nil: String(localized: "Something went wrong. Try again.")
        }
    }
}
