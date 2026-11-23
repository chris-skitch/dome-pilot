import Foundation
import DomeProtocol

/// The control session with one unit: connection, authentication, keep-alive, reconnect,
/// request/reply matching, driving, built-in actions and sequences.
///
/// Safety model (docs/PROTOCOL.md "Safety rules"):
/// - Stick input goes into latest-value boxes synchronously; the send loops read them.
/// - Every frame of a link leaves through that link's FIFO sender, so the order of calls on the
///   actor is the order on the wire, whatever the priority of the calling task. A send stuck for
///   more than `sendStallLimit` is abandoned and the link is treated as lost; a stuck frame on an
///   old link can never hold up the next link.
/// - `stop()` and `stopAll()` always return within a few seconds of session clock, whatever
///   the network does: every await on their path is bounded.
/// - Every stop cancels and awaits the send loops and any sequence before the stop frames
///   are written, so no in-flight `move` can follow a stop. A stop bumps `stopEpoch`, and an
///   action or sequence step queued before the stop is dropped instead of being sent after it.
/// - After a stop or a reconnect the input is disarmed: a still-held stick does nothing
///   until it has been released and pressed again.
/// - Stop frames that could not be delivered are owed: they are the first frames sent after
///   the next successful `grantAccess`.
/// - Only one control socket exists at a time: a new one is opened only after the old one
///   has been closed, and `start()` waits for an in-progress `stop()`.
public actor RobotSession {
    // MARK: Configuration

    private var endpoint: UnitEndpoint
    private let identity: ClientIdentity
    private let transportFactory: any TransportFactory
    private let clock: SessionClock

    static let backoffSchedule: [Duration] = [.seconds(1), .seconds(2), .seconds(4)]
    static let backoffSteady: Duration = .seconds(5)
    static let voiceRestoreDelay: Duration = .seconds(10)
    /// Margin added to an action's table duration before we assume it has finished.
    static let actionMargin: Duration = .seconds(2)
    /// Assumed duration of a `mode` we have no table entry for.
    static let unknownActionDuration: Duration = .seconds(30)
    /// While a direction is held, a repeated move/head-dir line is logged at most this often.
    static let repeatLogInterval: Duration = .seconds(1)
    /// A frame that has been in flight longer than this means the link is dead: the send is
    /// abandoned (left to finish or fail by itself) and the link is treated as lost.
    static let sendStallLimit: Duration = .seconds(1)
    /// How often the stall monitor looks at the frame in flight. A stuck send is therefore
    /// abandoned between `sendStallLimit` and `sendStallLimit + stallCheckInterval` after it began.
    static let stallCheckInterval: Duration = .milliseconds(250)
    /// Teardown waits at most this long for the send loops to finish before closing.
    static let loopDrainLimit: Duration = .milliseconds(250)
    /// Best-effort stop frames on a dying link get at most this long before the close.
    static let bestEffortStopLimit: Duration = .milliseconds(200)
    /// `transport.close()` gets at most this long; then the socket counts as closed anyway.
    static let closeLimit: Duration = .milliseconds(500)
    /// A stop waits at most this long for the send loops and any sequence to finish.
    /// Longer than the worst-case abandonment of a stuck send, so a stuck loop normally ends first.
    static let stopDrainLimit: Duration = .milliseconds(1500)
    /// A stop's frames must have reached the wire this long after the stop began, or the link
    /// is treated as lost and the stop is owed.
    static let stopFrameLimit: Duration = .seconds(2)
    /// stop() waits at most this long for the old supervisor and for sockets being closed.
    static let stopSettleLimit: Duration = .milliseconds(500)
    /// A press that follows a press or release within this time waits for the rest of it.
    /// Releases are never delayed.
    static let transitionSpacing: Duration = .milliseconds(50)

    // MARK: Published state

    private let stateBox = StateBroadcaster<ConnectionState>(.idle)
    private let robotBox = StateBroadcaster<RobotState>(RobotState())
    private let progressBox = StateBroadcaster<Int?>(nil)
    private let stopReasonBox = StateBroadcaster<StopReason>(.sessionEnded, buffer: 16, replaysCurrent: false)
    private let lastStopBox = LatestValue<StopReason?>(nil)
    private let logBook = LogBook(capacity: 500)

    // MARK: Input (written from any thread)

    private let driveGate = InputGate<DriveInput>(.released) { $0.isReleased }
    private let domeGate = InputGate<Int>(0) { $0 == 0 }
    private let speedLimitBox = LatestValue<Double>(1.0)
    private let driveWaker = Waker()
    private let domeWaker = Waker()
    private let drivingMove = LatestValue<Bool>(false)
    private let drivingDome = LatestValue<Bool>(false)

    // MARK: Connection

    private struct Link {
        let id: Int
        let transport: any RobotTransport
        var authenticated = false
        /// Set when the link is being ended on purpose (stop, endpoint change): the drive
        /// loops are not restarted on it and no new action or sequence starts on it.
        var ending = false
        var receiveTask: Task<Void, Never>?
        var pingTask: Task<Void, Never>?
        var userControlTask: Task<Void, Never>?
        var stallTask: Task<Void, Never>?
    }

    private enum Outcome {
        case ended(wasConnected: Bool)
        case unauthorized
        case rejected(Int)
    }

    private var supervisor: Task<Void, Never>?
    private var supervisorToken = 0
    /// Wakes the supervisor when its connection has ended (after the socket is closed).
    private let linkEndWaker = Waker()
    /// Wakes the supervisor out of a backoff wait when the endpoint changed.
    private let endpointWaker = Waker()
    private var endpointChanged = false
    private var link: Link?
    private var linkCounter = 0
    /// Links being closed. A new link is opened only once this is empty.
    private var closingTasks: [Int: Task<Void, Never>] = [:]
    /// The `stop()` in progress, which `start()` waits for.
    private var stopping: Task<Void, Never>?

    // MARK: Wire

    /// Whether the last move / head-dir frame that went out on a link was non-zero.
    private struct Motion {
        var move = false
        var head = false
        var any: Bool { move || head }
    }

    private enum SendPolicy {
        /// An ordinary command or a stop frame: needs the link to still be current.
        case control
        /// A send loop's frame: dropped when the loop was cancelled or the link is not up.
        case loop
        /// An action or sequence step: also dropped when a stop happened since `epoch`.
        case action(epoch: Int)
        /// A best-effort stop frame on a link that is being closed. No link check.
        case closing(any RobotTransport)
    }

    /// A frame dropped on purpose (its sender was cancelled or a stop overtook it).
    private struct SendSkipped: Error {}

    /// How one send ended.
    private enum SendOutcome: Sendable { case sent, failed, abandoned }

    /// A frame waiting for its turn on a link's wire. Resumed exactly once: with true when
    /// its turn comes, false when its wait deadline passed or the link's wire was retired.
    private struct WireWaiter {
        let ticket: Int
        let continuation: CheckedContinuation<Bool, Never>
    }

    /// One FIFO per link. An entry exists while a frame of that link is in flight.
    private var wires: [Int: [WireWaiter]] = [:]
    private var wireTicket = 0
    /// Links whose wire has been retired (after close): no frame is sent on them any more.
    private var retiredWires: Set<Int> = []
    /// The frame in flight on each link: since when, the slot its sender waits on, and an event
    /// fired when the transport's send has actually returned.
    private var inFlight: [Int: (since: Duration, slot: OnceSlot<SendOutcome>, done: OneShotEvent)] = [:]
    private var wireMotion: [Int: Motion] = [:]

    // MARK: Loops, sequences, requests

    private enum Channel { case drive, dome }

    private var moveTask: Task<Void, Never>?
    private var domeTask: Task<Void, Never>?
    private var sequenceTask: Task<Void, Never>?
    private var sequenceToken = 0
    private var voiceRestoreTask: Task<Void, Never>?
    private var voiceRestoreToken = 0

    private var seqCounter = 1

    private struct PendingKey: Hashable {
        let cmd: String
        let seq: Int
    }

    private struct PendingEntry {
        let promise: ReplyPromise
        let linkID: Int
    }

    private var pending: [PendingKey: PendingEntry] = [:]
    private var lastStateTimestamp: Int?
    /// When the most recent built-in action is expected to have finished (session clock offset).
    private var actionUntil: Duration?

    // MARK: Stop bookkeeping

    /// Incremented synchronously by every stop and teardown. Actions and sequence steps
    /// captured an older value are dropped.
    private var stopEpoch = 0
    /// Number of stopAll calls in progress; the drive loops restart when the last one ends.
    private var activeStops = 0
    /// A travelling mode or a sequence went out since the last mode 0, so a stop sends mode 0.
    private var modeStopOwed = false
    /// Stop frames could not be delivered while something may still be running on the unit.
    /// They are sent first after the next successful grantAccess.
    private var stopOwed = false

    private struct RepeatLog {
        var lastLogged: Duration?
        var suppressed = 0
    }

    private var moveRepeatLog = RepeatLog()
    private var headRepeatLog = RepeatLog()

    // MARK: Init

    public init(endpoint: UnitEndpoint, identity: ClientIdentity,
                transportFactory: any TransportFactory,
                clock: any Clock<Duration> = ContinuousClock()) {
        self.endpoint = endpoint
        self.identity = identity
        self.transportFactory = transportFactory
        self.clock = SessionClock(clock)
    }

    // MARK: Streams

    public nonisolated func connectionStates() -> AsyncStream<ConnectionState> { stateBox.stream() }
    public nonisolated func robotStates() -> AsyncStream<RobotState> { robotBox.stream() }
    /// Replays the retained history (up to 500 entries), then follows live.
    public nonisolated func log() -> AsyncStream<SessionLogEntry> { logBook.stream() }
    public nonisolated func sequenceProgress() -> AsyncStream<Int?> { progressBox.stream() }
    /// Why the motors were stopped, one event per stop from the moment of subscribing
    /// (stopAll, stop(), and the loss of a connected link as `.connectionLost`).
    /// Does not replay earlier stops; read `lastStopReason` for the most recent one.
    public nonisolated func lastStopReasons() -> AsyncStream<StopReason> { stopReasonBox.stream() }
    /// The reason of the most recent stop, nil before the first one.
    public nonisolated var lastStopReason: StopReason? { lastStopBox.get() }

    /// The current connection state, without subscribing.
    public nonisolated var connectionState: ConnectionState { stateBox.current }
    /// The latest accepted state frame, without subscribing.
    public nonisolated var robotState: RobotState { robotBox.current }
    /// The retained log entries, oldest first.
    public nonisolated func logEntries() -> [SessionLogEntry] { logBook.snapshot }

    // MARK: Lifecycle

    /// Connects, authenticates, then keeps the session alive (ping, user_control,
    /// reconnect with backoff) until `stop()`. Does nothing if already running.
    /// When a `stop()` is still in progress, the new connection is opened after it has finished.
    public func start() {
        guard supervisor == nil else { return }
        supervisorToken += 1
        let token = supervisorToken
        endpointChanged = false
        endpointWaker.reset()
        note("session started")
        let pendingStop = stopping
        // Queued behind a stop: say so now rather than leave the old state up meanwhile.
        if pendingStop != nil { setState(.connecting) }
        supervisor = Task {
            await pendingStop?.value
            await self.supervise(token: token)
        }
    }

    /// Stops the motors, sends user_control false, closes. Safe to call twice.
    public func stop() async {
        let sup = supervisor
        supervisor = nil
        supervisorToken += 1
        sup?.cancel()
        stopEpoch += 1
        link?.ending = true
        let previous = stopping
        let task = Task {
            await previous?.value
            await self.performStop(supervisor: sup)
        }
        stopping = task
        await task.value
        if stopping == task { stopping = nil }
    }

    /// Every await here is bounded (whatever the network does): the motors part by
    /// `stopDrainLimit` / `stopFrameLimit`, the close by the teardown's own limits, and the
    /// wait for the old supervisor and for closing sockets by `stopSettleLimit`.
    private func performStop(supervisor sup: Task<Void, Never>?) async {
        let deadline = clock.now() + Self.stopFrameLimit
        link?.ending = true
        await stopMotors(reason: .sessionEnded, restartLoops: false)

        if let l = link, l.authenticated {
            // The heartbeat must not follow user_control false. It is cancelled, so a frame of
            // its that has not reached the wire yet is dropped at its turn; only a frame already
            // in flight can precede ours, which is why the wait for it may be cut short.
            let heartbeat = l.userControlTask
            link?.userControlTask = nil
            heartbeat?.cancel()
            if let heartbeat, await completes(by: deadline, { await heartbeat.value; return true }) == nil {
                note("heartbeat still busy at the stop deadline: going on without it")
            }
            if voiceRestoreTask != nil {
                voiceRestoreTask?.cancel()
                voiceRestoreTask = nil
                try? await transmit(.voiceRecognition(enable: true), seq: nextSeq(), linkID: l.id,
                                    waitUntil: deadline)
            }
            if wireMotion[l.id]?.any == true {
                note("a motion frame went out after the stop frames: stopping again")
                try? await sendStopFrames(linkID: l.id, mode: false, waitUntil: deadline)
            }
            try? await transmit(.userControl(enable: false), seq: nextSeq(), linkID: l.id, waitUntil: deadline)
        }
        voiceRestoreTask?.cancel()
        voiceRestoreTask = nil
        if let l = link { await teardown(l.id, reason: "session ended", announce: false) }
        let settleBy = clock.now() + Self.stopSettleLimit
        if let sup, await completes(by: settleBy, { await sup.value; return true }) == nil {
            note("previous connection attempt still winding down after \(Self.stopSettleLimit)")
        }
        if await completes(by: settleBy, { await self.waitForClosing(); return true }) == nil {
            note("a socket was still closing after \(Self.stopSettleLimit)")
        }
        if supervisor == nil { setState(.idle) }
    }

    /// The unit moved to a new address (seen in a beacon). Reconnects there.
    public func updateEndpoint(_ newEndpoint: UnitEndpoint) {
        guard newEndpoint != endpoint else { return }
        endpoint = newEndpoint
        note("endpoint changed to \(newEndpoint.host):\(newEndpoint.controlPort)")
        guard supervisor != nil else { return }
        endpointChanged = true
        if let l = link {
            link?.ending = true
            let id = l.id
            Task { await self.endLinkForEndpointChange(id) }
        }
        endpointWaker.signal()
    }

    private func endLinkForEndpointChange(_ id: Int) async {
        guard link?.id == id else { return }
        await stopMotors(reason: .connectionLost, restartLoops: false)
        await teardown(id, reason: "endpoint changed", announce: false)
    }

    // MARK: Commands

    /// Sends a command without waiting for a reply.
    /// Throws `SessionError.useDriveAPI` for move / head-dir (typed or raw) and
    /// `SessionError.forbidden` for the never-send list.
    public func send(_ command: RobotCommand) async throws {
        try Self.checkAllowed(command)
        guard let l = link, l.authenticated else { throw SessionError.notConnected }
        try await transmit(command, seq: command.carriesSeq ? nextSeq() : nil, linkID: l.id)
    }

    /// Sends a command and waits for the reply with the same `cmd` and `seq`.
    /// `timeout` nil = 10 s, or 30 s for connectWifi.
    public func request(_ command: RobotCommand, timeout: Duration? = nil) async throws -> CommandResponse {
        try Self.checkAllowed(command)
        guard let l = link, l.authenticated else { throw SessionError.notConnected }
        let limit = timeout ?? (command.name == "connectWifi"
            ? ProtocolConstants.longRequestTimeout : ProtocolConstants.requestTimeout)
        let reply = try await exchange(command, timeout: limit, linkID: l.id)
        if reply.isOK { return reply }
        if reply.isUnauthorized { throw SessionError.unauthorized }
        throw SessionError.rejected(resultCode: reply.resultCode)
    }

    private static func checkAllowed(_ command: RobotCommand) throws {
        if command.isDriveCommand { throw SessionError.useDriveAPI }
        if command.isForbidden { throw SessionError.forbidden }
    }

    // MARK: Driving

    /// x: -1 left … 1 right. y: -1 back … 1 forward. (0, 0) means released.
    public nonisolated func setDrive(x: Double, y: Double) {
        let input = DriveInput(x: Self.clampAxis(x), y: Self.clampAxis(y))
        if driveGate.set(input) { driveWaker.signal() }
    }

    /// -1, 0 or 1.
    public nonisolated func setDome(direction: Int) {
        if domeGate.set(direction.signum()) { domeWaker.signal() }
    }

    /// 0.1 … 1.0. Applied in `DriveMath.move` on every frame.
    public nonisolated func setSpeedLimit(_ limit: Double) {
        guard limit.isFinite else { return }
        speedLimitBox.set(min(1.0, max(0.1, limit)))
    }

    /// True while the session is sending non-zero move or head-dir frames.
    public nonisolated var isDriving: Bool { drivingMove.get() || drivingDome.get() }

    private nonisolated static func clampAxis(_ v: Double) -> Double {
        v.isFinite ? min(1, max(-1, v)) : 0
    }

    /// Cancels and awaits the loops and any sequence, then sends the stop frames
    /// (PROTOCOL.md safety rule 2). `.emergencyStop` always sends move 0, head-dir 0 and mode 0.
    /// mode 0 is also sent whenever a travelling mode or a sequence went out since the last
    /// mode 0. When the socket is down, the stop is owed and sent after the next grantAccess.
    public func stopAll(reason: StopReason) async {
        await stopMotors(reason: reason, restartLoops: true)
    }

    /// Bounded whatever the network does: the loops and sequences get `stopDrainLimit`, the
    /// stop frames must reach the wire within `stopFrameLimit` (a stuck send in flight is
    /// abandoned by the stall monitor well before that). A loop still running after the limit
    /// is cancelled, so its next frame is dropped at its turn; only a frame already in flight
    /// can precede the stop frames, never follow them.
    private func stopMotors(reason: StopReason, restartLoops: Bool) async {
        let started = clock.now()
        stopEpoch += 1
        activeStops += 1
        note("stop: \(reason.rawValue)")
        announceStop(reason)
        driveGate.disarm()
        domeGate.disarm()
        var mayBeRunning = reason == .emergencyStop || stopOwed || drivingMove.get() || drivingDome.get()
            || modeStopOwed || actionMayBeRunning
        if let id = link?.id, wireMotion[id]?.any == true { mayBeRunning = true }

        let loops = [moveTask, domeTask]
        moveTask = nil
        domeTask = nil
        for t in loops { t?.cancel() }
        var sequences: [Task<Void, Never>] = []
        if let s = takeSequence() {
            s.cancel()
            sequences.append(s)
        }
        let drainBy = started + Self.stopDrainLimit
        let waits = loops.compactMap { $0 } + sequences
        if !waits.isEmpty, await completes(by: drainBy, { for t in waits { await t.value }; return true }) == nil {
            note("send loops still busy after \(Self.stopDrainLimit): stopping anyway")
        }
        // A sequence that started while we waited is cancelled too.
        while let s = takeSequence() {
            s.cancel()
            sequences.append(s)
            _ = await completes(by: drainBy) { await s.value; return true }
        }
        let hadSequence = !sequences.isEmpty
        if hadSequence {
            progressBox.send(nil)
            mayBeRunning = true
        }
        drivingMove.set(false)
        drivingDome.set(false)

        if let l = link, l.authenticated {
            let forceMode = reason == .emergencyStop || hadSequence || stopOwed
            let frameBy = started + Self.stopFrameLimit
            do {
                try await transmit(.stop, seq: nil, linkID: l.id, waitUntil: frameBy)
                try await transmit(.headStop, seq: nil, linkID: l.id, waitUntil: frameBy)
                // Evaluated after move 0 and head-dir 0, so a mode that went out ahead of them counts.
                if forceMode || modeStopOwed || actionMayBeRunning {
                    try await transmit(.stopAction, seq: nextSeq(), linkID: l.id, waitUntil: frameBy)
                }
                stopOwed = false
            } catch {
                note("stop frames not sent: socket down")
                if mayBeRunning { markStopOwed() }
                if (error as? SessionError) == .timedOut, link?.id == l.id {
                    // The wire did not take a stop in time: this link cannot be trusted to stop the unit.
                    connectionLost(id: l.id, reason: "stop frames could not be sent within \(Self.stopFrameLimit)",
                                   stalled: true)
                }
            }
        } else if mayBeRunning {
            markStopOwed()
        }

        activeStops -= 1
        // Restart the (now idle, disarmed) loops so the person can drive again after releasing.
        if restartLoops, activeStops == 0, moveTask == nil, domeTask == nil,
           let l = link, l.authenticated, !l.ending {
            startDriveLoops(linkID: l.id)
        }
    }

    private func takeSequence() -> Task<Void, Never>? {
        guard let t = sequenceTask else { return nil }
        sequenceTask = nil
        sequenceToken += 1
        return t
    }

    private func markStopOwed() {
        if !stopOwed { note("stop owed: sent first on the next connection") }
        stopOwed = true
    }

    private func announceStop(_ reason: StopReason) {
        lastStopBox.set(reason)
        stopReasonBox.send(reason)
    }

    private var actionMayBeRunning: Bool {
        guard let until = actionUntil else { return false }
        return clock.now() < until
    }

    private func sendStopFrames(linkID: Int, mode: Bool, waitUntil deadline: Duration? = nil) async throws {
        try await transmit(.stop, seq: nil, linkID: linkID, waitUntil: deadline)
        try await transmit(.headStop, seq: nil, linkID: linkID, waitUntil: deadline)
        if mode { try await transmit(.stopAction, seq: nextSeq(), linkID: linkID, waitUntil: deadline) }
    }

    // MARK: Actions and sequences

    /// Sends a `mode` and remembers that an action may be running (so a stop sends mode 0).
    /// Projector modes follow the maker's rule: sent only when `robot.projector` is 0, and if
    /// voice recognition is on it is turned off first and back on 10 s later.
    /// If a stop happens before the mode reaches the wire, the mode is not sent.
    public func runAction(_ mode: ActionMode) async throws {
        guard let l = link, l.authenticated, !l.ending else { throw SessionError.notConnected }
        let epoch = stopEpoch
        do {
            if mode == .projector1 || mode == .projector2 {
                let robot = robotBox.current
                if (robot.projector ?? 0) != 0 {
                    note("\(mode.key) not sent: projector already on (\(robot.projector ?? 0))")
                    return
                }
                if robot.voiceRecognition == true {
                    try await transmit(.voiceRecognition(enable: false), seq: nextSeq(), linkID: l.id,
                                       policy: .action(epoch: epoch))
                    scheduleVoiceRestore()
                }
            }
            try await transmit(.mode(mode.rawValue), seq: nextSeq(), linkID: l.id, policy: .action(epoch: epoch))
        } catch is SendSkipped {
            note("\(mode.key) not sent: a stop happened first")
        }
    }

    /// Starts running the steps in order, waiting `effectiveSeconds` after each, and returns
    /// once it has started. Replaces (cancels, with mode 0) any running sequence.
    /// If a stop happens while the old sequence is being cancelled, the new one does not start.
    public func runSequence(_ steps: [SequenceStep], loop: Bool) async throws {
        guard let first = link, first.authenticated, !first.ending else { throw SessionError.notConnected }
        let epoch = stopEpoch
        while sequenceTask != nil { await cancelSequence() }
        guard epoch == stopEpoch else {
            note("sequence not started: a stop happened first")
            return
        }
        guard let l = link, l.authenticated, !l.ending else { throw SessionError.notConnected }
        guard !steps.isEmpty else { return }
        sequenceToken += 1
        let token = sequenceToken
        modeStopOwed = true
        note("sequence started: \(steps.count) steps\(loop ? ", looping" : "")")
        sequenceTask = Task { await self.runSteps(steps, loop: loop, linkID: l.id, token: token, epoch: epoch) }
    }

    /// Cancels a running sequence and sends mode 0. Does nothing when none is running.
    public func cancelSequence() async {
        guard let t = takeSequence() else { return }
        t.cancel()
        await t.value
        progressBox.send(nil)
        note("sequence cancelled")
        if let l = link, l.authenticated {
            try? await transmit(.stopAction, seq: nextSeq(), linkID: l.id)
        }
    }

    private func runSteps(_ steps: [SequenceStep], loop: Bool, linkID: Int, token: Int, epoch: Int) async {
        var start = clock.now()
        repeat {
            var offset = Duration.zero
            for (index, step) in steps.enumerated() {
                guard !Task.isCancelled, token == sequenceToken else { return }
                progressBox.send(index)
                do {
                    try await transmit(step.command, seq: step.command.carriesSeq ? nextSeq() : nil,
                                       linkID: linkID, policy: .action(epoch: epoch))
                } catch {
                    finishSequence(token: token, note: error is SendSkipped
                                   ? "sequence stopped" : "sequence stopped: send failed")
                    return
                }
                offset += Duration.fromSeconds(step.effectiveSeconds)
                do { try await clock.sleepUntil(start + offset) } catch { return }
            }
            start += offset
        } while loop && !Task.isCancelled
        finishSequence(token: token, note: "sequence finished")
    }

    private func finishSequence(token: Int, note text: String) {
        guard token == sequenceToken, sequenceTask != nil else { return }
        sequenceTask = nil
        sequenceToken += 1
        progressBox.send(nil)
        note(text)
    }

    /// Sends a loop's frame. False when it was not sent: the loop should then exit.
    /// A failed send has already been treated as connection loss by `transmit`.
    private func sendIfCurrent(_ command: RobotCommand, linkID: Int) async -> Bool {
        do {
            try await transmit(command, seq: command.carriesSeq ? nextSeq() : nil, linkID: linkID, policy: .loop)
            return true
        } catch {
            return false
        }
    }

    private func scheduleVoiceRestore() {
        voiceRestoreTask?.cancel()
        voiceRestoreToken += 1
        let token = voiceRestoreToken
        let deadline = clock.now() + Self.voiceRestoreDelay
        let clock = self.clock
        voiceRestoreTask = Task {
            do { try await clock.sleepUntil(deadline) } catch { return }
            await self.restoreVoice(token: token)
        }
    }

    private func restoreVoice(token: Int) async {
        guard token == voiceRestoreToken, voiceRestoreTask != nil else { return }
        voiceRestoreTask = nil
        guard let l = link, l.authenticated else {
            note("voice recognition not restored: not connected")
            return
        }
        try? await transmit(.voiceRecognition(enable: true), seq: nextSeq(), linkID: l.id)
    }

    // MARK: Supervisor

    private static func backoff(attempt: Int) -> Duration {
        let i = attempt - 1
        return i >= 0 && i < backoffSchedule.count ? backoffSchedule[i] : backoffSteady
    }

    private func supervise(token: Int) async {
        var attempt = 0
        while !Task.isCancelled {
            setState(attempt == 0 ? .connecting : .reconnecting(attempt: attempt))
            let outcome = await runConnection()
            if Task.isCancelled { return }
            switch outcome {
            case .unauthorized:
                setState(.unauthorized)
                finishSupervisor(token: token)
                return
            case .rejected(let code):
                setState(.failed("grantAccess refused with result code \(code)"))
                finishSupervisor(token: token)
                return
            case .ended(let wasConnected):
                if endpointChanged {
                    endpointChanged = false
                    attempt = 0
                    continue
                }
                attempt = wasConnected ? 1 : attempt + 1
                setState(.reconnecting(attempt: attempt))
                endpointWaker.reset()
                if endpointChanged {
                    endpointChanged = false
                    attempt = 0
                    continue
                }
                let deadline = clock.now() + Self.backoff(attempt: attempt)
                _ = await sleepOrWake(until: deadline, endpointWaker)
                if endpointChanged {
                    endpointChanged = false
                    attempt = 0
                }
            }
        }
    }

    private func finishSupervisor(token: Int) {
        if token == supervisorToken { supervisor = nil }
    }

    /// Waits until every link being closed has been closed.
    private func waitForClosing() async {
        while let t = closingTasks.values.first { await t.value }
    }

    private func runConnection() async -> Outcome {
        // Never two control sockets to the unit: end any live link, wait for every close.
        if let old = link { await teardown(old.id, reason: "replaced by a new connection", publishState: false) }
        await waitForClosing()
        guard !Task.isCancelled, link == nil else { return .ended(wasConnected: false) }

        linkCounter += 1
        let id = linkCounter
        let ep = endpoint
        let transport = transportFactory.makeTransport(host: ep.host, port: ep.controlPort)
        link = Link(id: id, transport: transport)
        lastStateTimestamp = nil
        note("connecting to \(ep.host):\(ep.controlPort)")

        do {
            try await transport.connect()
        } catch {
            await teardown(id, reason: "connect failed: \(error)")
            return .ended(wasConnected: false)
        }
        guard !Task.isCancelled, link?.id == id else {
            await teardown(id, reason: "cancelled")
            return .ended(wasConnected: false)
        }
        setState(.authenticating)
        link?.receiveTask = Task { await self.receiveLoop(id: id, transport: transport) }
        // From the first frame on (grantAccess included), a stuck send ends the link.
        link?.stallTask = Task { await self.stallMonitor(id: id) }

        let reply: CommandResponse
        do {
            reply = try await exchange(.grantAccess(uuid: identity.uuid, deviceName: identity.deviceName),
                                       timeout: ProtocolConstants.requestTimeout, linkID: id)
        } catch {
            await teardown(id, reason: "grantAccess failed: \(error)")
            return .ended(wasConnected: false)
        }
        // The unit answers 401 and then closes the socket, so check the reply before the link.
        if Task.isCancelled {
            await teardown(id, reason: "cancelled")
            return .ended(wasConnected: false)
        }
        if reply.isUnauthorized {
            await teardown(id, reason: "grantAccess unauthorized (401)")
            return .unauthorized
        }
        guard reply.isOK else {
            await teardown(id, reason: "grantAccess refused (\(reply.resultCode))")
            return .rejected(reply.resultCode)
        }
        guard link?.id == id else { return .ended(wasConnected: false) }

        do {
            try await sendHandshake(linkID: id)
        } catch {
            await teardown(id, reason: "send failed after grantAccess")
            return .ended(wasConnected: false)
        }
        guard !Task.isCancelled, link?.id == id else {
            await teardown(id, reason: "cancelled")
            return .ended(wasConnected: false)
        }

        // Safety rule 3: a stick held across a (re)connect does not drive.
        driveGate.disarm()
        domeGate.disarm()
        link?.authenticated = true
        setState(.connected)
        link?.pingTask = Task { await self.pingLoop(id: id, transport: transport) }
        link?.userControlTask = Task { await self.userControlLoop(id: id) }
        startDriveLoops(linkID: id)

        while link?.id == id, !Task.isCancelled {
            await linkEndWaker.wait()
        }
        return .ended(wasConnected: true)
    }

    /// After grantAccess: any owed stop frames first (move 0, head-dir 0, mode 0; these are
    /// stop frames, so safety rule 4 does not apply), then user_control true and head-dir 0.
    private func sendHandshake(linkID id: Int) async throws {
        let owed = stopOwed
        if owed {
            note("sending the stop frames owed from before the reconnect")
            stopOwed = false
            do { try await sendStopFrames(linkID: id, mode: true) } catch { stopOwed = true; throw error }
        }
        try await transmit(.userControl(enable: true), seq: nextSeq(), linkID: id)
        // In case the unit ignored the first move 0 because control had lapsed.
        if owed { try await transmit(.stop, seq: nil, linkID: id) }
        try await transmit(.headStop, seq: nil, linkID: id)
        if stopOwed {
            // A stop arrived during the handshake.
            stopOwed = false
            do { try await sendStopFrames(linkID: id, mode: true) } catch { stopOwed = true; throw error }
        }
    }

    private func teardown(_ id: Int, reason: String, announce: Bool = true, publishState: Bool = true) async {
        await beginTeardown(id, reason: reason, announce: announce, publishState: publishState)?.value
    }

    /// Ends the connection with this id: cancels the loops synchronously and starts the
    /// close, which awaits the loops (bounded), sends best-effort stop frames when something
    /// may still be running (only if the socket is still usable), closes the socket (bounded),
    /// retires the link's wire and only then wakes the supervisor.
    /// Idempotent: for a link already closing, returns its closing task.
    /// Safe to call from a loop of this link, because the loop is not awaited here.
    /// Every await in the closing task is bounded, so it always finishes.
    @discardableResult
    private func beginTeardown(_ id: Int, reason: String, announce: Bool = true, socketUsable: Bool = true,
                               publishState: Bool = true, lost: Bool = false) -> Task<Void, Never>? {
        guard let l = link, l.id == id else { return closingTasks[id] }
        link = nil
        stopEpoch += 1
        note("connection closed: \(reason)")
        if publishState { publishLinkEnded(wasAuthenticated: l.authenticated) }
        let hadSequence = sequenceTask != nil
        let modeNeeded = hadSequence || modeStopOwed || actionMayBeRunning
        let running = l.authenticated && (modeNeeded || drivingMove.get() || drivingDome.get()
                                          || wireMotion[id]?.any == true)
        if l.authenticated, announce {
            note("stop: \(StopReason.connectionLost.rawValue)")
            announceStop(.connectionLost)
        }
        // A link that was lost (not closed by us) may have been dead for a while before
        // anything noticed: a frame counts as sent once the phone's own network stack takes
        // it, so a Stop pressed in that window looks delivered when it was not. The stop
        // frames are therefore always owed after a loss. They are stop frames only, so
        // sending them again on the next connection is harmless.
        let owedAfterLoss = lost && l.authenticated
        if running || owedAfterLoss { markStopOwed() }
        driveGate.disarm()
        domeGate.disarm()
        let loops = [moveTask, domeTask, sequenceTask, l.userControlTask]
        moveTask = nil
        domeTask = nil
        if hadSequence {
            sequenceTask = nil
            sequenceToken += 1
        }
        for t in loops { t?.cancel() }
        l.receiveTask?.cancel()
        l.pingTask?.cancel()
        l.stallTask?.cancel()
        for key in pending.keys where pending[key]?.linkID == id {
            pending.removeValue(forKey: key)?.promise.fulfill(.failure(SessionError.notConnected))
        }
        drivingMove.set(false)
        drivingDome.set(false)
        if hadSequence { progressBox.send(nil) }
        let task = Task {
            await self.finishTeardown(l, loops: loops, sendStops: running, includeMode: modeNeeded,
                                      socketUsable: socketUsable, keepStopOwed: owedAfterLoss)
        }
        closingTasks[id] = task
        return task
    }

    /// The current link has just ended: say so at once instead of leaving `.connected` up
    /// while the supervisor is busy (or gone, during a stop).
    private func publishLinkEnded(wasAuthenticated: Bool) {
        if supervisor == nil {
            setState(.idle)                     // stop() is ending the session
        } else if stopping != nil || endpointChanged {
            setState(.connecting)               // a start() queued behind a stop, or a new address
        } else if wasAuthenticated {
            setState(.reconnecting(attempt: 1))
        }
        // Otherwise the supervisor is still connecting and publishes the next state itself.
    }

    private func finishTeardown(_ l: Link, loops: [Task<Void, Never>?], sendStops: Bool, includeMode: Bool,
                                socketUsable: Bool, keepStopOwed: Bool = false) async {
        let drained = await completes(by: clock.now() + Self.loopDrainLimit) {
            for t in loops { await t?.value }
            return true
        }
        if drained == nil { note("send loops still busy after \(Self.loopDrainLimit): closing anyway") }
        if l.authenticated, sendStops || wireMotion[l.id]?.any == true {
            if socketUsable {
                let transport = l.transport
                let id = l.id
                let delivered = await completes(by: clock.now() + Self.bestEffortStopLimit) {
                    await self.sendClosingStops(transport, linkID: id, includeMode: includeMode)
                }
                if delivered == true {
                    // On a lost link "sent" proves nothing, so the stop stays owed.
                    if !keepStopOwed { stopOwed = false }
                    note("stop frames sent before closing")
                } else {
                    markStopOwed()
                }
            } else {
                markStopOwed()
            }
        }
        // A frame already handed to the transport may finish before the socket closes (bounded;
        // a stuck one was already abandoned by the stall monitor, or is released by retireWire).
        if let pendingSend = inFlight[l.id]?.done {
            _ = await completes(by: clock.now() + Self.bestEffortStopLimit) {
                await pendingSend.wait()
                return true
            }
        }
        let transport = l.transport
        let closed = await completes(by: clock.now() + Self.closeLimit) {
            await transport.close()
            return true
        }
        if closed == nil { note("socket close took longer than \(Self.closeLimit): treated as closed") }
        // Nothing more goes out on this link; any sender still waiting on it is released.
        retireWire(l.id)
        wireMotion[l.id] = nil
        closingTasks[l.id] = nil
        linkEndWaker.signal()
    }

    private func sendClosingStops(_ transport: any RobotTransport, linkID: Int, includeMode: Bool) async -> Bool {
        do {
            try await transmit(.stop, seq: nil, linkID: linkID, policy: .closing(transport))
            try await transmit(.headStop, seq: nil, linkID: linkID, policy: .closing(transport))
            if includeMode {
                try await transmit(.stopAction, seq: nextSeq(), linkID: linkID, policy: .closing(transport))
            }
            return true
        } catch {
            return false
        }
    }

    /// Runs `work`; returns its result if it finished by `deadline`, nil otherwise
    /// (the work then carries on by itself and its result is dropped).
    private nonisolated func completes<T: Sendable>(by deadline: Duration,
                                                    _ work: @escaping @Sendable () async -> T) async -> T? {
        let slot = OnceSlot<T?>()
        Task { slot.resume(await work()) }
        let clock = self.clock
        let timer = Task {
            do { try await clock.sleepUntil(deadline); slot.resume(nil) } catch {}
        }
        let result = await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in slot.arm(c) }
        timer.cancel()
        return result
    }

    /// `stalled`: the socket stopped accepting frames, so no best-effort stop is tried on it
    /// (the stop is owed instead).
    private func connectionLost(id: Int, reason: String, stalled: Bool = false) {
        beginTeardown(id, reason: reason, socketUsable: !stalled, lost: true)
    }

    // MARK: Per-connection loops

    private func receiveLoop(id: Int, transport: any RobotTransport) async {
        var why = "socket closed"
        while !Task.isCancelled {
            let message: TransportMessage
            do {
                message = try await transport.receive()
            } catch {
                // Keep the transport's own reason: it tells a drop by the model from a
                // network failure.
                if !(error is CancellationError) { why = "socket closed: \(error)" }
                break
            }
            guard link?.id == id else { break }
            handle(message)
        }
        connectionLost(id: id, reason: why)
    }

    private func pingLoop(id: Int, transport: any RobotTransport) async {
        var deadline = clock.now() + ProtocolConstants.pingInterval
        while !Task.isCancelled {
            do { try await clock.sleepUntil(deadline) } catch { return }
            guard link?.id == id else { return }
            let ok = await Self.ping(transport, clock: clock,
                                     timeoutAt: clock.now() + ProtocolConstants.pingTimeout)
            if Task.isCancelled { return }
            guard link?.id == id else { return }
            guard ok else {
                connectionLost(id: id, reason: "ping failed")
                return
            }
            deadline += ProtocolConstants.pingInterval
            let now = clock.now()
            if deadline <= now { deadline = now + ProtocolConstants.pingInterval }
        }
    }

    /// One ping, raced against its timeout. True when the pong arrived in time.
    private nonisolated static func ping(_ transport: any RobotTransport, clock: SessionClock,
                                         timeoutAt deadline: Duration) async -> Bool {
        let flag = OnceFlag()
        let pinger = Task {
            do { try await transport.ping(); flag.resume(true) } catch { flag.resume(false) }
        }
        let timer = Task {
            do { try await clock.sleepUntil(deadline); flag.resume(false) } catch {}
        }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in flag.arm(c) }
        } onCancel: {
            flag.resume(false)
        }
        timer.cancel()
        pinger.cancel()
        return result
    }

    private func userControlLoop(id: Int) async {
        var deadline = clock.now() + ProtocolConstants.userControlInterval
        while !Task.isCancelled {
            do { try await clock.sleepUntil(deadline) } catch { return }
            guard await sendIfCurrent(.userControl(enable: true), linkID: id) else { return }
            deadline += ProtocolConstants.userControlInterval
            let now = clock.now()
            if deadline <= now { deadline = now + ProtocolConstants.userControlInterval }
        }
    }

    /// Treats a frame that stays in flight on this link for more than `sendStallLimit` as
    /// connection loss, so a stuck socket is noticed long before the 20 s ping timeout.
    private func stallMonitor(id: Int) async {
        var deadline = clock.now() + Self.stallCheckInterval
        while !Task.isCancelled {
            do { try await clock.sleepUntil(deadline) } catch { return }
            guard link?.id == id else { return }
            if let f = inFlight[id], clock.now() - f.since > Self.sendStallLimit {
                // Release the sender (it reports the loss) and end the link now.
                abandonInFlight(id)
                connectionLost(id: id, reason: "a send took longer than \(Self.sendStallLimit)", stalled: true)
                return
            }
            deadline += Self.stallCheckInterval
            let now = clock.now()
            if deadline <= now { deadline = now + Self.stallCheckInterval }
        }
    }

    private func startDriveLoops(linkID: Int) {
        moveTask = Task { await self.driveLoop(.drive, linkID: linkID) }
        domeTask = Task { await self.driveLoop(.dome, linkID: linkID) }
    }

    /// The command to send now for a channel, or nil when released or disarmed.
    private func heldCommand(_ channel: Channel) -> RobotCommand? {
        switch channel {
        case .drive:
            guard let input = driveGate.effective() else { return nil }
            return DriveMath.move(x: input.x, y: input.y, speedLimit: speedLimitBox.get())
        case .dome:
            guard let dir = domeGate.effective() else { return nil }
            return .headDir(dir)
        }
    }

    private func setDriving(_ channel: Channel, _ on: Bool) {
        switch channel {
        case .drive: drivingMove.set(on)
        case .dome: drivingDome.set(on)
        }
    }

    /// While held: sends every interval with no de-duplication. On release: exactly one
    /// stop frame at once, then silence until the next press. A press that comes within
    /// `transitionSpacing` of the previous press or release waits for the rest of it, so a
    /// stick jittering at the deadzone cannot flood the socket; a release is never delayed.
    /// A late tick is re-anchored rather than sent in a burst.
    /// Exits on cancellation, link loss or a failed send (which is connection loss).
    private func driveLoop(_ channel: Channel, linkID: Int) async {
        let interval = channel == .drive ? ProtocolConstants.moveInterval : ProtocolConstants.headInterval
        let stopFrame: RobotCommand = channel == .drive ? .stop : .headStop
        let waker = channel == .drive ? driveWaker : domeWaker
        var held = false
        var timerDriven = false
        var deadline = Duration.zero
        var lastTransition: Duration?
        defer { setDriving(channel, false) }
        while !Task.isCancelled {
            waker.reset()
            if let command = heldCommand(channel) {
                if !held, let last = lastTransition, clock.now() < last + Self.transitionSpacing {
                    _ = await sleepOrWake(until: last + Self.transitionSpacing, waker)
                    continue
                }
                if !held { lastTransition = clock.now() }
                held = true
                setDriving(channel, true)
                guard await sendIfCurrent(command, linkID: linkID) else { return }
                let now = clock.now()
                deadline = timerDriven ? deadline + interval : now + interval
                if deadline <= now { deadline = now + interval }
                timerDriven = await sleepOrWake(until: deadline, waker)
            } else {
                timerDriven = false
                if held {
                    held = false
                    lastTransition = clock.now()
                    setDriving(channel, false)
                    guard await sendIfCurrent(stopFrame, linkID: linkID) else { return }
                }
                await waker.wait()
            }
        }
    }

    /// Sleeps until the deadline or a signal. True when the deadline was reached.
    private nonisolated func sleepOrWake(until deadline: Duration, _ waker: Waker) async -> Bool {
        let clock = self.clock
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do { try await clock.sleepUntil(deadline); return true } catch { return false }
            }
            group.addTask {
                await waker.wait()
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    // MARK: Wire

    private func nextSeq() -> Int {
        defer { seqCounter += 1 }
        return seqCounter
    }

    /// Waits for this frame's turn on its link's wire. Turns are handed out in call order.
    /// False when `deadline` passed first or the wire was retired; the caller then has no turn.
    private func acquireWire(_ linkID: Int, until deadline: Duration?) async -> Bool {
        if retiredWires.contains(linkID) { return false }
        if wires[linkID] == nil {
            wires[linkID] = []
            return true
        }
        wireTicket += 1
        let ticket = wireTicket
        var timer: Task<Void, Never>?
        if let deadline {
            let clock = self.clock
            timer = Task {
                do { try await clock.sleepUntil(deadline) } catch { return }
                self.expireWaiter(linkID: linkID, ticket: ticket)
            }
        }
        let granted = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            wires[linkID, default: []].append(WireWaiter(ticket: ticket, continuation: c))
        }
        timer?.cancel()
        return granted
    }

    /// Hands the wire to the next waiting frame of the link, or frees it.
    private func releaseWire(_ linkID: Int) {
        guard var queue = wires[linkID] else { return }
        if queue.isEmpty {
            wires[linkID] = nil
        } else {
            let next = queue.removeFirst()
            wires[linkID] = queue
            next.continuation.resume(returning: true)
        }
    }

    /// A waiter's deadline passed before its turn: it leaves the queue (once; actor-serialised).
    private func expireWaiter(linkID: Int, ticket: Int) {
        guard var queue = wires[linkID], let i = queue.firstIndex(where: { $0.ticket == ticket }) else { return }
        let waiter = queue.remove(at: i)
        wires[linkID] = queue
        waiter.continuation.resume(returning: false)
    }

    /// The link's socket is closed: the frame in flight is abandoned and every queued frame is
    /// dropped, so no sender of this link is left waiting and nothing more goes out on it.
    private func retireWire(_ linkID: Int) {
        retiredWires.insert(linkID)
        if let f = inFlight.removeValue(forKey: linkID) {
            f.slot.resume(.abandoned)
            f.done.fire()
        }
        if let queue = wires.removeValue(forKey: linkID) {
            for w in queue { w.continuation.resume(returning: false) }
        }
    }

    /// The frame in flight on this link has been stuck too long: stop waiting for it.
    private func abandonInFlight(_ linkID: Int) {
        if let f = inFlight.removeValue(forKey: linkID) { f.slot.resume(.abandoned) }
    }

    /// Starts one `transport.send` outside the actor; its outcome goes to `slot`. If the send
    /// never completes, the slot is resumed by the stall monitor or by `retireWire` instead,
    /// and the orphaned send is left to finish or fail by itself (its late result is ignored).
    private nonisolated static func startSend(_ text: String, on transport: any RobotTransport,
                                              into slot: OnceSlot<SendOutcome>, done: OneShotEvent) {
        Task {
            do {
                try await transport.send(.text(text))
                slot.resume(.sent)
            } catch {
                slot.resume(.failed)
            }
            done.fire()
        }
    }

    /// The FIFO sender: per link, one frame in flight at a time, in call order. The policy is
    /// checked when the frame's turn comes, so a frame overtaken by a stop is dropped
    /// (`SendSkipped`). A failed or stuck send on the current link is connection loss.
    /// `waitUntil` bounds the wait for the turn (`SessionError.timedOut` when it passes);
    /// the send itself is bounded by the stall monitor (current link) or by the close.
    private func transmit(_ command: RobotCommand, seq: Int?, linkID: Int,
                          policy: SendPolicy = .control, waitUntil deadline: Duration? = nil) async throws {
        guard await acquireWire(linkID, until: deadline) else {
            throw retiredWires.contains(linkID) ? SessionError.notConnected : SessionError.timedOut
        }
        defer { releaseWire(linkID) }
        let transport: any RobotTransport
        var isClosing = false
        switch policy {
        case .closing(let t):
            transport = t
            isClosing = true
        case .control:
            guard let l = link, l.id == linkID else { throw SessionError.notConnected }
            transport = l.transport
        case .loop:
            guard !Task.isCancelled, let l = link, l.id == linkID, l.authenticated else { throw SendSkipped() }
            transport = l.transport
        case .action(let epoch):
            guard !Task.isCancelled, epoch == stopEpoch else { throw SendSkipped() }
            guard let l = link, l.id == linkID, l.authenticated, !l.ending else { throw SessionError.notConnected }
            transport = l.transport
        }
        let text = command.wireText(seq: seq)
        logOutgoing(command, line: text.trimmingCharacters(in: .newlines))
        trackBeforeSend(command, linkID: linkID)
        let slot = OnceSlot<SendOutcome>()
        let done = OneShotEvent()
        inFlight[linkID] = (clock.now(), slot, done)
        Self.startSend(text, on: transport, into: slot, done: done)
        let outcome = await withCheckedContinuation { (c: CheckedContinuation<SendOutcome, Never>) in slot.arm(c) }
        if inFlight[linkID]?.slot === slot { inFlight[linkID] = nil }
        switch outcome {
        case .sent:
            trackAfterSend(command, linkID: linkID)
        case .failed:
            if !isClosing { connectionLost(id: linkID, reason: "send failed (\(command.name))") }
            throw SessionError.notConnected
        case .abandoned:
            if !isClosing {
                connectionLost(id: linkID, reason: "a send took longer than \(Self.sendStallLimit) (\(command.name))",
                               stalled: true)
            }
            throw SessionError.notConnected
        }
    }

    /// Registers the reply slot before sending so a fast reply cannot be missed. The timeout
    /// starts now and covers the wait for the wire as well as the wait for the reply.
    private func exchange(_ command: RobotCommand, timeout: Duration, linkID: Int) async throws -> CommandResponse {
        guard let l = link, l.id == linkID else { throw SessionError.notConnected }
        let seq = nextSeq()
        let key = PendingKey(cmd: command.name, seq: seq)
        let promise = ReplyPromise()
        pending[key] = PendingEntry(promise: promise, linkID: l.id)
        let deadline = clock.now() + timeout
        let clock = self.clock
        let timer = Task {
            do { try await clock.sleepUntil(deadline) } catch { return }
            promise.fulfill(.failure(SessionError.timedOut))
        }
        defer {
            timer.cancel()
            pending.removeValue(forKey: key)
        }
        try await transmit(command, seq: seq, linkID: linkID, waitUntil: deadline)
        return try await promise.value()
    }

    private static func modeValue(_ command: RobotCommand) -> Int? {
        guard command.name == "mode" else { return nil }
        if case .mode(let m) = command { return m }
        return command.fields["mode"]?.intValue
    }

    /// Anything that may set the unit going is recorded before the send (conservative).
    private func trackBeforeSend(_ command: RobotCommand, linkID: Int) {
        switch command {
        case .move(let power, _):
            if power != 0 { wireMotion[linkID, default: Motion()].move = true }
        case .headDir(let dir):
            if dir != 0 { wireMotion[linkID, default: Motion()].head = true }
        default:
            guard let m = Self.modeValue(command), m != 0 else { return }
            let action = ActionMode(rawValue: m)
            // An unknown mode is treated as one that may travel.
            if action?.movesUnit ?? true { modeStopOwed = true }
            let duration = action?.defaultDuration ?? Self.unknownActionDuration
            let until = clock.now() + duration + Self.actionMargin
            actionUntil = max(actionUntil ?? until, until)
        }
    }

    /// Anything that stops the unit counts only once it has been sent.
    private func trackAfterSend(_ command: RobotCommand, linkID: Int) {
        switch command {
        case .move(let power, _):
            if power == 0 { wireMotion[linkID]?.move = false }
        case .headDir(let dir):
            if dir == 0 { wireMotion[linkID]?.head = false }
        default:
            guard Self.modeValue(command) == 0 else { return }
            actionUntil = nil
            modeStopOwed = false
        }
    }

    private func handle(_ message: TransportMessage) {
        guard case .text(let frame) = message else {
            logBook.append(.received, "<binary frame on control socket ignored>")
            return
        }
        for line in frame.split(whereSeparator: \.isNewline) where !line.isEmpty {
            logBook.append(.received, String(line))
        }
        for inbound in InboundMessage.parse(frame: frame) {
            switch inbound {
            case .state(let robot):
                applyState(robot)
            case .response(let response):
                if let robot = response.robot { applyState(robot) }
                if let seq = response.seq,
                   let entry = pending.removeValue(forKey: PendingKey(cmd: response.cmd, seq: seq)) {
                    entry.promise.fulfill(.success(response))
                }
            case .streamingRefused, .other:
                break
            }
        }
    }

    private func applyState(_ robot: RobotState) {
        if let ts = robot.timestamp, let held = lastStateTimestamp, ts < held {
            note("stale state frame dropped (timestamp \(ts) < \(held))")
            return
        }
        if let ts = robot.timestamp { lastStateTimestamp = ts }
        robotBox.update { $0 = $0.merging(robot) }
    }

    // MARK: Logging

    private func note(_ text: String) {
        logBook.append(.note, text)
    }

    private func setState(_ state: ConnectionState) {
        guard stateBox.current != state else { return }
        stateBox.send(state)
        note("state: \(state)")
    }

    /// Repeated move / head-dir frames are collapsed: the first is logged, then at most
    /// one line per second while held; every stop frame is logged.
    private func logOutgoing(_ command: RobotCommand, line: String) {
        let value: Int
        let isMove: Bool
        switch command {
        case .move(let power, _): value = power; isMove = true
        case .headDir(let dir): value = dir; isMove = false
        default:
            logBook.append(.sent, line)
            return
        }
        var r = isMove ? moveRepeatLog : headRepeatLog
        let now = clock.now()
        if value == 0 {
            logBook.append(.sent, r.suppressed > 0 ? "\(line) (after \(r.suppressed) repeats not shown)" : line)
            r = RepeatLog()
        } else if let last = r.lastLogged, now - last < Self.repeatLogInterval {
            r.suppressed += 1
        } else {
            logBook.append(.sent, r.suppressed > 0 ? "\(line) (+\(r.suppressed) repeats not shown)" : line)
            r.lastLogged = now
            r.suppressed = 0
        }
        if isMove { moveRepeatLog = r } else { headRepeatLog = r }
    }
}
