import Foundation
import DomeProtocol

/// One command the unit received on its control socket.
public struct DemoLoggedCommand: Sendable, Equatable {
    /// The frame exactly as received.
    public let text: String
    /// Time since the unit was created, by the unit's clock.
    public let at: Duration
    /// `cmd` of the first JSON line, empty when the frame was not a JSON command.
    public let command: String
    public let seq: Int?
}

/// All of the simulated unit's state and behaviour. Every mutable field is guarded by
/// `lock`; the public `DemoUnit` and the transports are thin wrappers. Time-based rules
/// (silence timeout, control lapse, pair window, action durations, battery) are evaluated
/// lazily against the injected clock, so they are exact however the clock is driven;
/// tasks exist only to push things to clients (`gin`, frames, beacons).
final class DemoCore: @unchecked Sendable {
    static let controlPort = ProtocolConstants.controlPort
    static let cameraPort = ProtocolConstants.videoPort
    static let ginInterval: Duration = .seconds(10)
    static let beaconInterval: Duration = .milliseconds(1500)
    static let frameInterval: Duration = .milliseconds(100)
    static let batteryStep: Duration = .seconds(60)
    static let domeDegreesPerSecond = 45.0
    static let forwardActionSpeed = 0.4
    static let wifiNetworks: [(ssid: String, rssi: Int)] = [
        ("Demo Wi-Fi", -45), ("Neighbour 2.4", -62), ("Guest Network", -71),
    ]

    let timebase: Timebase
    private let lock = NSLock()

    // Immutable identity.
    private let uuid: String
    private let localAddress: String
    private let baseEpochMs: Int
    private let initialBattery: Int

    private struct Faults {
        var stallVideo = false
        var refuseConnections = false
        var unauthorized = false
        var slowReplies: Duration = .zero
        var videoInUse = false
        var rateLimitConnections = false
    }

    private struct ActiveAction {
        var end: Duration
        var order: Int
    }

    // MARK: Guarded by `lock`
    private var name: String
    private var directMode: Bool
    private var key: String?
    private var ssid: String
    private var paired: [PairedClient]
    private var pairUntil: Duration?
    private var powered = true
    private var mute = false
    private var faceDetection = false
    private var voiceRecognition = false
    private var silenceTimeout: Duration
    private var faults = Faults()
    /// New control connection attempts seen while `rateLimitConnections` is on; odd ones are refused.
    private var rateLimitAttempts = 0
    /// A control socket that authenticates with a UUID that already has a live authenticated
    /// control socket closes the older one (the real unit does this; see PROTOCOL.md).
    private var secondSocketDropsFirst = true

    private var actions: [ActionMode: ActiveAction] = [:]
    private var actionOrder = 0
    private var reportedMode = 2
    private var actionTask: Task<Void, Never>?

    private var controlUntil: Duration?
    private var wheels: (power: Int, angle: Int, until: Duration)?
    private var dome: (direction: Int, until: Duration)?
    private var pose = DemoPose()
    private var poseTime: Duration = .zero

    private var lastTimestamp = 0
    private var log: [DemoLoggedCommand] = []
    private var cameraReceived: [TransportMessage] = []
    private var framesGenerated = 0
    private var ginsSent = 0

    private var connections: [Int: DemoConnection] = [:]
    private var nextConnectionID = 0
    /// Every control `connect()` the unit has seen, refused ones included.
    private var controlAttempts = 0
    /// The most control sockets that were open and authenticated at the same time.
    private var maxAuthenticatedControl = 0
    private var cameraViewer: Int?
    private var cameraTask: Task<Void, Never>?
    private var ginTask: Task<Void, Never>?

    init(name: String, uuid: String, clock: any Clock<Duration>, silenceTimeout: Duration,
         paired: [ClientIdentity], directMode: Bool, localAddress: String, battery: Int) {
        self.timebase = Timebase(clock)
        self.name = name
        self.uuid = uuid
        self.localAddress = localAddress
        self.initialBattery = min(100, max(0, battery))
        self.silenceTimeout = silenceTimeout
        self.directMode = directMode
        self.ssid = Self.wifiNetworks[0].ssid
        self.paired = paired.map { PairedClient(uuid: $0.uuid, deviceName: $0.deviceName) }
        self.baseEpochMs = Int(Date().timeIntervalSince1970 * 1000)
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: Transports

    func makeTransport(host: String, port: Int) -> DemoTransport {
        let kind: DemoConnection.Kind = switch port {
        case Self.controlPort: .control
        case Self.cameraPort: .camera
        default: .unreachable
        }
        let id = locked { () -> Int in
            nextConnectionID += 1
            return nextConnectionID
        }
        return DemoTransport(core: self, connection: DemoConnection(id: id, kind: kind, host: host, timebase: timebase))
    }

    /// Called by `DemoTransport.connect()`.
    func attach(_ conn: DemoConnection) throws {
        try locked {
            guard conn.kind != .unreachable else { throw TransportError.closed(reason: "connection refused") }
            if conn.kind == .control { controlAttempts += 1 }
            guard powered else { throw TransportError.connectTimedOut }
            guard !faults.refuseConnections else { throw TransportError.closed(reason: "connection refused") }
            if conn.kind == .control && faults.rateLimitConnections {
                // The real unit lets roughly one new connection in two through. Deterministic here:
                // the 1st, 3rd, 5th ... attempt is refused, the 2nd, 4th ... is accepted.
                rateLimitAttempts += 1
                if rateLimitAttempts % 2 == 1 { throw TransportError.closed(reason: "connection rate limited") }
            }
            connections[conn.id] = conn
            conn.attached = true
            switch conn.kind {
            case .control: ensureGinTaskLocked()
            case .camera: attachCameraLocked(conn)
            case .unreachable: break
            }
        }
    }

    /// Called when the client closes, or after the unit closed a socket.
    func detach(_ conn: DemoConnection) {
        locked { dropLocked(conn) }
    }

    func pongDelay() -> Duration {
        locked { faults.slowReplies }
    }

    private func dropLocked(_ conn: DemoConnection) {
        connections[conn.id] = nil
        if cameraViewer == conn.id {
            cameraViewer = nil
            cameraTask?.cancel()
            cameraTask = nil
        }
        if !connections.values.contains(where: { $0.kind == .control }) {
            ginTask?.cancel()
            ginTask = nil
        }
    }

    /// The unit closes a socket (after delivering what is already queued).
    private func closeLocked(_ conn: DemoConnection, reason: String) {
        conn.closeFromUnit(reason: reason)
        dropLocked(conn)
    }

    // MARK: Admin

    func inject(_ fault: DemoFault) {
        locked {
            let now = timebase.now()
            switch fault {
            case .dropControl:
                for conn in connections.values where conn.kind == .control { closeLocked(conn, reason: "connection dropped") }
            case .stallVideo: faults.stallVideo = true
            case .refuseConnections: faults.refuseConnections = true
            case .unauthorized: faults.unauthorized = true
            case .slowReplies(let d): faults.slowReplies = max(.zero, d)
            case .videoInUse: faults.videoInUse = true
            case .openPairWindow: pairUntil = now + ProtocolConstants.pairWindow
            case .rateLimitConnections:
                faults.rateLimitConnections = true
                rateLimitAttempts = 0
            }
        }
    }

    func clearFaults() {
        locked {
            faults = Faults()
            rateLimitAttempts = 0
            pairUntil = nil
        }
    }

    func setDirectMode(_ on: Bool) {
        locked {
            directMode = on
            if on { key = nil }
        }
    }

    func simulateProvisioning(key: String) {
        locked {
            self.key = key
            directMode = false
        }
    }

    func pair(_ identity: ClientIdentity) {
        locked { addPairedLocked(uuid: identity.uuid, deviceName: identity.deviceName) }
    }

    func setSecondSocketDropsFirst(_ on: Bool) {
        locked { secondSocketDropsFirst = on }
    }

    func setSilenceTimeout(_ d: Duration) {
        locked { silenceTimeout = d }
    }

    func powerOff() {
        locked { powerOffLocked() }
    }

    func powerOn() {
        locked {
            guard !powered else { return }
            powered = true
            reportedMode = 2
        }
    }

    private func powerOffLocked() {
        powered = false
        for conn in Array(connections.values) { closeLocked(conn, reason: "unit powered off") }
        actions.removeAll()
        actionTask?.cancel()
        actionTask = nil
        reportedMode = 2
        wheels = nil
        dome = nil
        controlUntil = nil
        pairUntil = nil
    }

    private func addPairedLocked(uuid: String, deviceName: String) {
        if let i = paired.firstIndex(where: { $0.uuid == uuid }) {
            if !deviceName.isEmpty { paired[i].deviceName = deviceName }
        } else {
            paired.append(PairedClient(uuid: uuid, deviceName: deviceName))
        }
    }

    // MARK: Queries

    var beacon: Beacon {
        locked { beaconLocked() }
    }

    private func beaconLocked() -> Beacon {
        Beacon(uuid: uuid, name: name, ip: directMode ? ProtocolConstants.directModeHost : localAddress,
               apMode: directMode, key: directMode ? nil : key)
    }

    func commandLog() -> [DemoLoggedCommand] { locked { log } }

    func cameraReceivedMessages() -> [TransportMessage] { locked { cameraReceived } }

    func state() -> RobotState {
        locked {
            let now = timebase.now()
            reapLocked(now)
            return stateLocked(now)
        }
    }

    /// Wheel motion from `move` frames only (power > 0 within the silence timeout, accepted
    /// while manual control was on). Built-in actions are reported by `currentActions()`.
    func isDriving() -> Bool {
        locked {
            let now = timebase.now()
            reapLocked(now)
            return wheels.map { now < $0.until } ?? false
        }
    }

    func isDomeTurning() -> Bool {
        locked {
            let now = timebase.now()
            return dome.map { now < $0.until } ?? false
        }
    }

    func isControlEnabled() -> Bool {
        locked { controlEnabledLocked(timebase.now()) }
    }

    func currentActions() -> [ActionMode] {
        locked {
            reapLocked(timebase.now())
            return actions.sorted { $0.value.order < $1.value.order }.map(\.key)
        }
    }

    func isPairWindowOpen() -> Bool {
        locked { pairUntil.map { timebase.now() < $0 } ?? false }
    }

    func pairedClients() -> [PairedClient] { locked { paired } }

    func isPoweredOn() -> Bool { locked { powered } }

    func connectionCounts() -> (control: Int, camera: Int) {
        locked {
            (connections.values.filter { $0.kind == .control }.count,
             connections.values.filter { $0.kind == .camera }.count)
        }
    }

    func controlConnectionAttempts() -> Int { locked { controlAttempts } }

    func authenticatedControlSockets() -> Int { locked { authenticatedControlLocked() } }

    func maxConcurrentAuthenticatedControlSockets() -> Int { locked { maxAuthenticatedControl } }

    private func authenticatedControlLocked() -> Int {
        connections.values.filter { $0.kind == .control && $0.authenticated }.count
    }

    func cameraStats() -> (frames: Int, viewerConnected: Bool) {
        locked { (framesGenerated, cameraViewer != nil) }
    }

    func cameraPose() -> DemoPose {
        locked {
            advancePoseLocked(timebase.now())
            return pose
        }
    }

    func ginCount() -> Int { locked { ginsSent } }

    // MARK: Beacons

    func beaconStream() -> AsyncStream<Beacon> {
        let start = timebase.now()
        let timebase = self.timebase
        return AsyncStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            let task = Task { [weak self] in
                var k = 0
                while !Task.isCancelled {
                    do { try await timebase.sleepUntil(start + Self.beaconInterval * k) } catch { break }
                    guard let self else { break }
                    if let b = self.beaconIfPowered() { continuation.yield(b) }
                    k += 1
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func beaconIfPowered() -> Beacon? {
        locked { powered ? beaconLocked() : nil }
    }

    // MARK: Time-based state (all called with the lock held)

    private func controlEnabledLocked(_ now: Duration) -> Bool {
        guard powered, let until = controlUntil else { return false }
        return now < until
    }

    private func battery(_ now: Duration) -> Int {
        let steps = Int(now.inSeconds / Self.batteryStep.inSeconds)
        return max(0, initialBattery - steps)
    }

    /// Moves the pose forward to `now`, using the motion that was in force until then.
    private func advancePoseLocked(_ now: Duration) {
        guard now > poseTime else { return }
        func overlap(until: Duration) -> Double {
            let end = min(now, until)
            return end > poseTime ? (end - poseTime).inSeconds : 0
        }
        if let w = wheels {
            let dt = overlap(until: w.until)
            let speed = Double(w.power) / 100
            let radians = Double(w.angle) * .pi / 180
            pose.forward += cos(radians) * speed * dt
            pose.lateral += sin(radians) * speed * dt
        }
        if let d = dome {
            var degrees = pose.domeDegrees + Double(d.direction) * Self.domeDegreesPerSecond * overlap(until: d.until)
            degrees = degrees.truncatingRemainder(dividingBy: 360)
            if degrees >= 180 { degrees -= 360 }
            if degrees < -180 { degrees += 360 }
            pose.domeDegrees = degrees
        }
        if let a = actions[.forward] {
            pose.forward += Self.forwardActionSpeed * overlap(until: a.end)
        }
        poseTime = now
    }

    /// Ends actions whose time is up: clears their flags, returns `robot.mode` to idle and
    /// emits a `gin`. Returns whether anything ended.
    @discardableResult
    private func reapLocked(_ now: Duration) -> Bool {
        let expired = actions.filter { $0.value.end <= now }
        guard !expired.isEmpty else { return false }
        advancePoseLocked(now)
        for mode in expired.keys { actions[mode] = nil }
        updateReportedModeLocked()
        armActionTimerLocked()
        emitGinLocked(now)
        return true
    }

    private func updateReportedModeLocked() {
        if let latest = actions.max(by: { $0.value.order < $1.value.order }) {
            reportedMode = latest.key.rawValue
        } else {
            reportedMode = 2
        }
    }

    private func armActionTimerLocked() {
        actionTask?.cancel()
        actionTask = nil
        guard let next = actions.values.map(\.end).min() else { return }
        let timebase = self.timebase
        actionTask = Task { [weak self] in
            do { try await timebase.sleepUntil(next) } catch { return }
            self?.actionTimerFired()
        }
    }

    private func actionTimerFired() {
        locked { _ = reapLocked(timebase.now()) }
    }

    // MARK: State and frames

    private func stateLocked(_ now: Duration) -> RobotState {
        var s = RobotState()
        s.name = name
        s.uuid = uuid
        s.ip = directMode ? ProtocolConstants.directModeHost : localAddress
        s.ssid = directMode ? ProtocolConstants.directModeSSIDPrefixes[0] : ssid
        s.apMode = directMode
        s.battery = battery(now)
        s.charging = .notCharging
        s.selfUpdate = 0
        s.updateDownloadProgress = 0
        s.mode = reportedMode
        s.error = "NO ERROR"
        s.timestamp = lastTimestamp
        s.arm = actions[.utilityArm] != nil
        s.lightsaber = actions[.propArm] != nil
        s.shortLCD = actions[.shortLCD] != nil
        s.longLCD = actions[.longLCD] != nil
        s.projector = actions[.projector1] != nil ? 1 : (actions[.projector2] != nil ? 2 : 0)
        s.mute = mute
        s.faceDetection = faceDetection
        s.voiceRecognition = voiceRecognition
        return s
    }

    /// A state object with a fresh, strictly increasing timestamp, as carried by every frame.
    private func freshStateLocked(_ now: Duration) -> RobotState {
        lastTimestamp = max(lastTimestamp + 1, baseEpochMs + Int(now.inSeconds * 1000))
        return stateLocked(now)
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    private static func line(_ object: [String: JSONValue]) -> String {
        let data = (try? encoder.encode(object)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    private static func json(_ state: RobotState) -> JSONValue {
        guard let data = try? JSONEncoder().encode(state),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .null }
        return value
    }

    private func ginTextLocked(_ now: Duration) -> String {
        Self.line(["cmd": .string("gin"), "robot": Self.json(freshStateLocked(now))])
    }

    /// Pushes a `gin` to every authenticated control socket.
    private func emitGinLocked(_ now: Duration) {
        let targets = connections.values.filter { $0.kind == .control && $0.authenticated }
        guard !targets.isEmpty else { return }
        let text = ginTextLocked(now)
        ginsSent += 1
        for conn in targets { conn.deliver(.text(text)) }
    }

    private func reply(_ conn: DemoConnection, cmd: String, seq: Int?, code: Int, extra: [String: JSONValue] = [:]) {
        var o = extra
        o["cmd"] = .string(cmd)
        o["resultCode"] = .int(code)
        if let seq { o["seq"] = .int(seq) }
        conn.deliver(.text(Self.line(o)), delay: faults.slowReplies)
    }

    private func clientsJSON() -> JSONValue {
        .array(paired.map { .object(["uuid": .string($0.uuid), "device_name": .string($0.deviceName)]) })
    }

    // MARK: Gin timer

    private func ensureGinTaskLocked() {
        guard ginTask == nil else { return }
        let timebase = self.timebase
        let interval = Self.ginInterval
        let first = interval * (Int(timebase.now().inSeconds / interval.inSeconds) + 1)
        ginTask = Task { [weak self] in
            var next = first
            while !Task.isCancelled {
                do { try await timebase.sleepUntil(next) } catch { return }
                guard let self else { return }
                self.ginTick()
                next += interval
            }
        }
    }

    private func ginTick() {
        locked {
            let now = timebase.now()
            guard powered else { return }
            // The reap emits its own gin when something ended; a periodic one follows regardless.
            reapLocked(now)
            emitGinLocked(now)
        }
    }

    // MARK: Camera

    private func attachCameraLocked(_ conn: DemoConnection) {
        if faults.videoInUse || cameraViewer != nil {
            conn.deliver(.text("{\"cmd\":\"streaming\",\"resultCode\":421}"))
            closeLocked(conn, reason: "camera in use")
            return
        }
        cameraViewer = conn.id
        let id = conn.id
        let timebase = self.timebase
        let start = timebase.now()
        cameraTask?.cancel()
        cameraTask = Task { [weak self] in
            var k = 1
            while !Task.isCancelled {
                let due = start + Self.frameInterval * k
                do { try await timebase.sleepUntil(due) } catch { return }
                guard let self else { return }
                self.cameraTick(connection: id, due: due)
                k += 1
            }
        }
    }

    private func cameraTick(connection id: Int, due: Duration) {
        let work: (DemoPose, Int, DemoConnection)? = locked {
            guard powered, cameraViewer == id, let conn = connections[id], !faults.stallVideo else { return nil }
            advancePoseLocked(due)
            framesGenerated += 1
            return (pose, framesGenerated, conn)
        }
        guard let (pose, index, conn) = work else { return }
        if let jpeg = DemoCamera.jpeg(pose: pose, frame: index) { conn.deliver(.data(jpeg)) }
    }

    // MARK: Incoming frames

    func received(_ message: TransportMessage, from conn: DemoConnection) {
        locked {
            guard powered else { return }
            let now = timebase.now()
            if conn.kind == .camera {
                cameraReceived.append(message)
                return
            }
            guard conn.kind == .control, case .text(let text) = message else { return }
            reapLocked(now)
            let objects: [[String: JSONValue]] = text.split(whereSeparator: \.isNewline).compactMap {
                try? JSONDecoder().decode([String: JSONValue].self, from: Data($0.utf8))
            }
            log.append(DemoLoggedCommand(text: text, at: now, command: objects.first?["cmd"]?.stringValue ?? "",
                                         seq: objects.first?["seq"]?.intValue))
            for object in objects {
                guard connections[conn.id] != nil else { break }
                handleLocked(object, from: conn, now: now)
            }
        }
    }

    private func handleLocked(_ obj: [String: JSONValue], from conn: DemoConnection, now: Duration) {
        let cmd = obj["cmd"]?.stringValue ?? ""
        let seq = obj["seq"]?.intValue

        guard conn.authenticated else {
            switch cmd {
            case "grantAccess":
                grantLocked(obj, conn: conn, seq: seq, now: now)
            case "paired_list":
                // One unauthenticated query: the state frame, then the unit closes the socket.
                conn.deliver(.text(ginTextLocked(now)))
                ginsSent += 1
                closeLocked(conn, reason: "unauthenticated query answered")
            case "getWifiList" where directMode, "connectWifi" where directMode:
                wifiLocked(cmd, obj, conn: conn, seq: seq)
            default:
                break
            }
            return
        }

        switch cmd {
        case "grantAccess":
            grantLocked(obj, conn: conn, seq: seq, now: now)
        case "user_control":
            advancePoseLocked(now)
            if obj["enable"]?.boolValue == true {
                controlUntil = now + ProtocolConstants.userControlTimeout
            } else {
                // Only manual control is released. The contract does not say this stops motion:
                // wheels and dome keep going until a power-0 move / dir-0 head-dir, the silence
                // timeout, or mode 0. A client that skips its stop frames must look unsafe here.
                controlUntil = nil
            }
        case "move":
            guard controlEnabledLocked(now) else { return }
            advancePoseLocked(now)
            let power = min(100, max(0, obj["power"]?.intValue ?? 0))
            wheels = power > 0 ? (power, obj["angle"]?.intValue ?? 0, now + silenceTimeout) : nil
        case "head-dir":
            guard controlEnabledLocked(now) else { return }
            advancePoseLocked(now)
            let dir = (obj["dir"]?.intValue ?? 0).signum()
            dome = dir != 0 ? (dir, now + silenceTimeout) : nil
        case "mode":
            guard let id = obj["mode"]?.intValue else { return }
            if id == 0 {
                advancePoseLocked(now)
                actions.removeAll()
                wheels = nil
                dome = nil
                updateReportedModeLocked()
                armActionTimerLocked()
                emitGinLocked(now)
            } else if let mode = ActionMode(rawValue: id) {
                startActionLocked(mode, now: now)
                emitGinLocked(now)
            }
        case "mute", "face_detection", "voice_recognition":
            let enable = obj["enable"]?.boolValue ?? false
            switch cmd {
            case "mute": mute = enable
            case "face_detection": faceDetection = enable
            default: voiceRecognition = enable
            }
            reply(conn, cmd: cmd, seq: seq, code: ProtocolConstants.resultOK)
            emitGinLocked(now)
        case "change_name":
            let newName = obj["new_name"]?.stringValue ?? ""
            if (1...16).contains(newName.count) {
                name = newName
                reply(conn, cmd: cmd, seq: seq, code: ProtocolConstants.resultOK)
                emitGinLocked(now)
            } else {
                reply(conn, cmd: cmd, seq: seq, code: 400)
            }
        case "power":
            reply(conn, cmd: cmd, seq: seq, code: ProtocolConstants.resultOK)
            if obj["enable"]?.boolValue == false { powerOffLocked() }
        case "paired_list":
            reply(conn, cmd: cmd, seq: seq, code: ProtocolConstants.resultOK, extra: ["clients": clientsJSON()])
        case "unpair":
            switch obj["uuid"] {
            case .string(let target): paired.removeAll { $0.uuid == target }
            case .null: paired.removeAll()
            default: break
            }
            reply(conn, cmd: cmd, seq: seq, code: ProtocolConstants.resultOK, extra: ["clients": clientsJSON()])
        case "getWifiList", "connectWifi":
            wifiLocked(cmd, obj, conn: conn, seq: seq)
        default:
            break // play_sound and anything unknown: no reply, no effect
        }
    }

    private func startActionLocked(_ mode: ActionMode, now: Duration) {
        advancePoseLocked(now)
        if mode.movesUnit {
            for other in actions.keys where other.movesUnit { actions[other] = nil }
        }
        if mode == .projector1 { actions[.projector2] = nil }
        if mode == .projector2 { actions[.projector1] = nil }
        actionOrder += 1
        actions[mode] = ActiveAction(end: now + mode.defaultDuration, order: actionOrder)
        reportedMode = mode.rawValue
        armActionTimerLocked()
    }

    private func grantLocked(_ obj: [String: JSONValue], conn: DemoConnection, seq: Int?, now: Duration) {
        let id = obj["uuid"]?.stringValue ?? ""
        let deviceName = obj["device_name"]?.stringValue ?? ""
        if id.isEmpty {
            reply(conn, cmd: "grantAccess", seq: seq, code: ProtocolConstants.resultNoUUID)
            closeLocked(conn, reason: "no uuid")
            return
        }
        let known = paired.contains { $0.uuid == id }
        let windowOpen = pairUntil.map { now < $0 } ?? false
        if faults.unauthorized || !(known || directMode || windowOpen) {
            reply(conn, cmd: "grantAccess", seq: seq, code: ProtocolConstants.resultUnauthorized)
            closeLocked(conn, reason: "unauthorized")
            return
        }
        addPairedLocked(uuid: id, deviceName: deviceName)
        if secondSocketDropsFirst {
            let older = connections.values.filter {
                $0.id != conn.id && $0.kind == .control && $0.authenticated && $0.clientUUID == id
            }
            for old in older { closeLocked(old, reason: "replaced by a newer control socket") }
        }
        conn.authenticated = true
        conn.clientUUID = id
        maxAuthenticatedControl = max(maxAuthenticatedControl, authenticatedControlLocked())
        reply(conn, cmd: "grantAccess", seq: seq, code: ProtocolConstants.resultOK,
              extra: ["robot": Self.json(freshStateLocked(now))])
    }

    private func wifiLocked(_ cmd: String, _ obj: [String: JSONValue], conn: DemoConnection, seq: Int?) {
        if cmd == "getWifiList" {
            let list: [JSONValue] = Self.wifiNetworks.map { .object(["ssid": .string($0.ssid), "rssi": .int($0.rssi)]) }
            reply(conn, cmd: cmd, seq: seq, code: ProtocolConstants.resultOK,
                  extra: ["currentSSID": .string(directMode ? "" : ssid), "wifi_list": .array(list)])
            return
        }
        let target = obj["ssid"]?.stringValue ?? ""
        let password = obj["wifi_pw"]?.stringValue ?? ""
        if !directMode {
            reply(conn, cmd: cmd, seq: seq, code: ProtocolConstants.resultNotInConnectionMode)
        } else if !Provisioning.isAcceptablePassword(password) {
            reply(conn, cmd: cmd, seq: seq, code: ProtocolConstants.resultInvalidPassword)
        } else if !Self.wifiNetworks.contains(where: { $0.ssid == target }) {
            reply(conn, cmd: cmd, seq: seq, code: ProtocolConstants.resultNetworkNotFound)
        } else {
            ssid = target
            directMode = false
            reply(conn, cmd: cmd, seq: seq, code: ProtocolConstants.resultOK)
        }
    }
}
