import Foundation

/// Fixed numbers of the unit's network protocol. See docs/PROTOCOL.md.
public enum ProtocolConstants {
    public static let controlPort = 8887
    public static let videoPort = 12121
    public static let beaconPort = 8090
    public static let beaconCommand = "updBroadcast"
    /// The unit's own address when it is acting as a hotspot (direct mode).
    public static let directModeHost = "192.168.43.1"
    /// Hotspot name prefixes to try, in order. A real unit was seen as "R2D2-Router R2D2-678"
    /// (May 2026); the maker's instructions spell it "R2-D2-Router R2-D2-xxx". Unresolved,
    /// so try both and fall back to asking the person to join in Settings.
    public static let directModeSSIDPrefixes = ["R2D2-Router", "R2-D2-Router"]
    /// From the maker's instructions. Never exercised by us.
    public static let directModePassphrase = "00000000"
    /// After the pair button is pressed in local mode the unit accepts new clients for about this long.
    public static let pairWindow: Duration = .seconds(30)

    /// While a direction is held, `move` is re-sent at this interval. Silence stops the motors.
    public static let moveInterval: Duration = .milliseconds(300)
    /// While the dome is turning, `head-dir` is re-sent at this interval.
    public static let headInterval: Duration = .milliseconds(200)
    /// `user_control: true` is re-sent at this interval for as long as the session is driving-capable.
    public static let userControlInterval: Duration = .seconds(3)
    /// The unit drops manual control about this long after the last `user_control: true`.
    public static let userControlTimeout: Duration = .seconds(12)
    /// WebSocket ping interval. The unit resets silent connections after about 20 s.
    public static let pingInterval: Duration = .seconds(4)
    public static let pingTimeout: Duration = .seconds(20)

    /// Default wait for a reply. `connectWifi` uses the long one.
    public static let requestTimeout: Duration = .seconds(10)
    public static let longRequestTimeout: Duration = .seconds(30)

    public static let resultOK = 0
    public static let resultNoUUID = 301
    public static let resultUnauthorized = 401
    public static let resultUnsupportedNetwork = 410
    public static let resultNotInConnectionMode = 411
    public static let resultInvalidPassword = 412
    public static let resultNetworkNotFound = 414
    /// Sent as a text frame on the VIDEO socket when another viewer has the camera.
    public static let resultStreamingInUse: Set<Int> = [421, 423]

    /// Commands that must never be sent: debug commands that bypass the drive path
    /// or reset the motor controller.
    public static let forbiddenRawCommands: Set<String> = [
        "reset_mcu", "d-head-power", "d-leg-power", "move-head", "head-shift", "reset-wdt",
    ]
}

/// A command sent to the unit on the control socket.
public enum RobotCommand: Sendable, Equatable {
    case grantAccess(uuid: String, deviceName: String)
    case userControl(enable: Bool)
    /// `power` 0...100. `angle` in degrees, 0 = forward, 90 = right, 180 = back, -90 = left.
    case move(power: Int, angle: Int)
    /// -1 = left, 0 = stop, 1 = right.
    case headDir(Int)
    case mode(Int)
    case playSound(id: Int, interrupt: Bool)
    case mute(enable: Bool)
    case powerOff
    case faceDetection(enable: Bool)
    case voiceRecognition(enable: Bool)
    case changeName(String)
    case getWifiList
    case connectWifi(ssid: String, password: String)
    case pairedList
    /// `nil` sends an explicit JSON null, as the maker's app does.
    case unpair(uuid: String?)
    case raw([String: JSONValue])

    public static let stop = RobotCommand.move(power: 0, angle: 0)
    public static let headStop = RobotCommand.headDir(0)
    /// Cancels whatever built-in action (patrol, dance, ...) is running. The maker's app's stop button sends this.
    public static let stopAction = RobotCommand.mode(0)

    /// True for commands that move the wheels or dome directly. These go through the
    /// session's drive API only, never through `send`.
    public var isDriveCommand: Bool {
        switch self {
        case .move, .headDir: true
        case .raw(let obj): ["move", "head-dir"].contains(obj["cmd"]?.stringValue ?? "")
        default: false
        }
    }

    /// True for raw commands on the never-send list.
    public var isForbidden: Bool {
        if case .raw(let obj) = self { return ProtocolConstants.forbiddenRawCommands.contains(obj["cmd"]?.stringValue ?? "") }
        return false
    }

    /// The wire value of the `cmd` field.
    public var name: String {
        switch self {
        case .grantAccess: "grantAccess"
        case .userControl: "user_control"
        case .move: "move"
        case .headDir: "head-dir"
        case .mode: "mode"
        case .playSound: "play_sound"
        case .mute: "mute"
        case .powerOff: "power"
        case .faceDetection: "face_detection"
        case .voiceRecognition: "voice_recognition"
        case .changeName: "change_name"
        case .getWifiList: "getWifiList"
        case .connectWifi: "connectWifi"
        case .pairedList: "paired_list"
        case .unpair: "unpair"
        case .raw(let obj): obj["cmd"]?.stringValue ?? ""
        }
    }

    /// `move` and `head-dir` are streamed WITHOUT a `seq` field. Adding one makes the
    /// unit queue them and stutter. Everything else carries `seq`.
    public var carriesSeq: Bool {
        switch self {
        case .move, .headDir: false
        default: true
        }
    }

    /// Whether the unit answers with a frame carrying `resultCode` and the same `seq`.
    public var expectsResponse: Bool {
        switch self {
        case .grantAccess, .getWifiList, .connectWifi, .mute, .powerOff,
             .faceDetection, .voiceRecognition, .changeName, .pairedList, .unpair:
            true
        default:
            false
        }
    }

    public var fields: [String: JSONValue] {
        switch self {
        case .grantAccess(let uuid, let deviceName):
            ["cmd": .string(name), "uuid": .string(uuid), "device_name": .string(deviceName)]
        case .userControl(let enable):
            ["cmd": .string(name), "enable": .bool(enable)]
        case .move(let power, let angle):
            ["cmd": .string(name), "power": .int(min(100, max(0, power))), "angle": .int(angle)]
        case .headDir(let dir):
            ["cmd": .string(name), "dir": .int(dir.signum())]
        case .mode(let mode):
            ["cmd": .string(name), "mode": .int(mode)]
        case .playSound(let id, let interrupt):
            ["cmd": .string(name), "sound_id": .int(id), "interrupt": .int(interrupt ? 1 : 0)]
        case .mute(let enable), .faceDetection(let enable), .voiceRecognition(let enable):
            ["cmd": .string(name), "enable": .bool(enable)]
        case .powerOff:
            ["cmd": .string(name), "enable": .bool(false)]
        case .changeName(let newName):
            ["cmd": .string(name), "new_name": .string(newName)]
        case .getWifiList, .pairedList:
            ["cmd": .string(name)]
        case .connectWifi(let ssid, let password):
            ["cmd": .string(name), "ssid": .string(ssid), "wifi_pw": .string(password)]
        case .unpair(let uuid):
            ["cmd": .string(name), "uuid": uuid.map(JSONValue.string) ?? .null]
        case .raw(let obj):
            obj
        }
    }

    /// The exact text frame to send: one JSON object followed by a newline.
    /// `seq` is included only when `carriesSeq` is true and a value is supplied.
    public func wireText(seq: Int?) -> String {
        var obj = fields
        if carriesSeq, let seq { obj["seq"] = .int(seq) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? encoder.encode(obj)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}

/// A reply that carries `resultCode`.
public struct CommandResponse: Sendable, Equatable {
    public var cmd: String
    public var seq: Int?
    public var resultCode: Int
    /// Present on a successful `grantAccess` and on some other replies.
    public var robot: RobotState?
    /// The whole frame, for fields we do not model (Wi-Fi list, paired list).
    public var body: [String: JSONValue]

    public var isOK: Bool { resultCode == ProtocolConstants.resultOK }
    public var isUnauthorized: Bool { resultCode == ProtocolConstants.resultUnauthorized }

    public init(cmd: String, seq: Int?, resultCode: Int, robot: RobotState?, body: [String: JSONValue]) {
        self.cmd = cmd
        self.seq = seq
        self.resultCode = resultCode
        self.robot = robot
        self.body = body
    }
}

/// One parsed line received from the unit on the control socket.
public enum InboundMessage: Sendable, Equatable {
    /// A `gin` state frame.
    case state(RobotState)
    case response(CommandResponse)
    /// `{"cmd":"streaming","resultCode":421}`: sent on the video socket when the camera is in use elsewhere.
    case streamingRefused(resultCode: Int)
    case other([String: JSONValue])

    /// Parses a received text frame. The unit terminates each JSON object with a newline
    /// and may put several in one frame; lines that are not JSON objects are skipped.
    public static func parse(frame: String) -> [InboundMessage] {
        frame.split(whereSeparator: \.isNewline).compactMap { line in
            let data = Data(line.utf8)
            guard let obj = try? JSONDecoder().decode([String: JSONValue].self, from: data) else { return nil }
            let cmd = obj["cmd"]?.stringValue ?? ""
            let robot: RobotState? = obj["robot"].flatMap { value in
                guard let d = try? JSONEncoder().encode(value) else { return nil }
                return try? JSONDecoder().decode(RobotState.self, from: d)
            }
            if cmd == "gin", let robot {
                return .state(robot)
            }
            if let code = obj["resultCode"]?.intValue {
                if cmd == "streaming", ProtocolConstants.resultStreamingInUse.contains(code) {
                    return .streamingRefused(resultCode: code)
                }
                return .response(CommandResponse(cmd: cmd, seq: obj["seq"]?.intValue, resultCode: code, robot: robot, body: obj))
            }
            return .other(obj)
        }
    }
}

/// One client on the unit's paired list.
public struct PairedClient: Sendable, Equatable, Codable, Identifiable {
    public var uuid: String
    public var deviceName: String
    public var id: String { uuid }

    public init(uuid: String, deviceName: String) {
        self.uuid = uuid
        self.deviceName = deviceName
    }

    enum CodingKeys: String, CodingKey {
        case uuid
        case deviceName = "device_name"
    }
}

/// One entry of a `getWifiList` reply.
public struct WifiScanEntry: Sendable, Equatable, Identifiable {
    public var ssid: String
    public var rssi: Int
    public var id: String { ssid }

    public init(ssid: String, rssi: Int) {
        self.ssid = ssid
        self.rssi = rssi
    }

    /// 1 (weak) ... 4 (strong), using the usual thresholds.
    public var signalLevel: Int {
        if rssi >= -50 { return 4 }
        if rssi >= -60 { return 3 }
        if rssi >= -70 { return 2 }
        return 1
    }
}

extension CommandResponse {
    /// `clients` of an authenticated `paired_list` or `unpair` reply.
    public var pairedClients: [PairedClient]? {
        body["clients"]?.arrayValue?.compactMap { item in
            guard let obj = item.objectValue, let uuid = obj["uuid"]?.stringValue else { return nil }
            return PairedClient(uuid: uuid, deviceName: obj["device_name"]?.stringValue ?? "")
        }
    }

    /// `wifi_list` of a `getWifiList` reply.
    public var wifiList: [WifiScanEntry]? {
        body["wifi_list"]?.arrayValue?.compactMap { item in
            guard let obj = item.objectValue, let ssid = obj["ssid"]?.stringValue else { return nil }
            return WifiScanEntry(ssid: ssid, rssi: obj["rssi"]?.intValue ?? -100)
        }
    }

    public var currentSSID: String? { body["currentSSID"]?.stringValue }
}
