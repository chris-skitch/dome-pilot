import Foundation

/// Charging state as reported in the unit's state frame.
public enum ChargingState: Int, Sendable, Codable, Equatable {
    case notCharging = 0
    case charging = 1
    case full = 2
}

/// The unit's state object (the `robot` member of a `gin` frame or a `grantAccess` reply).
///
/// Decoding is deliberately tolerant: every field is optional, and a field with an
/// unexpected type is ignored rather than failing the whole frame. Firmware versions differ.
public struct RobotState: Sendable, Equatable, Codable {
    public var name: String?
    public var uuid: String?
    public var ip: String?
    public var ssid: String?
    public var apMode: Bool?
    public var battery: Int?
    public var charging: ChargingState?
    public var firmwareVersion: Int?
    public var selfUpdate: Int?
    public var updateDownloadProgress: Int?
    public var mode: Int?
    public var error: String?
    /// Milliseconds since the epoch, by the unit's own clock.
    public var timestamp: Int?
    public var arm: Bool?
    public var lightsaber: Bool?
    public var shortLCD: Bool?
    public var longLCD: Bool?
    /// 0 = off, 1 = projector 1, 2 = projector 2.
    public var projector: Int?
    public var mute: Bool?
    public var faceDetection: Bool?
    public var voiceRecognition: Bool?

    public init() {}

    enum CodingKeys: String, CodingKey {
        case name, uuid, ip, ssid
        case apMode = "ap_mode"
        case battery, charging
        case firmwareVersion = "version"
        case selfUpdate = "self_update"
        case updateDownloadProgress = "update_dl_progress"
        case mode, error, timestamp, arm, lightsaber
        case shortLCD = "lcd_s"
        case longLCD = "lcd_l"
        case projector, mute
        case faceDetection = "face_detection"
        case voiceRecognition = "voice_recognition"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func opt<T: Decodable>(_ key: CodingKeys, _ type: T.Type = T.self) -> T? {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? nil
        }
        name = opt(.name)
        uuid = opt(.uuid)
        ip = opt(.ip)
        ssid = opt(.ssid)
        apMode = opt(.apMode)
        battery = opt(.battery)
        if let raw: Int = opt(.charging) { charging = ChargingState(rawValue: raw) }
        firmwareVersion = opt(.firmwareVersion)
        selfUpdate = opt(.selfUpdate)
        updateDownloadProgress = opt(.updateDownloadProgress)
        mode = opt(.mode)
        error = opt(.error)
        timestamp = opt(.timestamp)
        arm = opt(.arm)
        lightsaber = opt(.lightsaber)
        shortLCD = opt(.shortLCD)
        longLCD = opt(.longLCD)
        projector = opt(.projector)
        mute = opt(.mute)
        faceDetection = opt(.faceDetection)
        voiceRecognition = opt(.voiceRecognition)
    }

    /// The unit reports `"NO ERROR"` when healthy.
    public var hasError: Bool {
        guard let error, !error.isEmpty else { return false }
        return error.uppercased() != "NO ERROR"
    }

    /// Returns a copy with every non-nil field of `other` applied on top of this state.
    public func merging(_ other: RobotState) -> RobotState {
        var s = self
        s.name = other.name ?? name
        s.uuid = other.uuid ?? uuid
        s.ip = other.ip ?? ip
        s.ssid = other.ssid ?? ssid
        s.apMode = other.apMode ?? apMode
        s.battery = other.battery ?? battery
        s.charging = other.charging ?? charging
        s.firmwareVersion = other.firmwareVersion ?? firmwareVersion
        s.selfUpdate = other.selfUpdate ?? selfUpdate
        s.updateDownloadProgress = other.updateDownloadProgress ?? updateDownloadProgress
        s.mode = other.mode ?? mode
        s.error = other.error ?? error
        s.timestamp = other.timestamp ?? timestamp
        s.arm = other.arm ?? arm
        s.lightsaber = other.lightsaber ?? lightsaber
        s.shortLCD = other.shortLCD ?? shortLCD
        s.longLCD = other.longLCD ?? longLCD
        s.projector = other.projector ?? projector
        s.mute = other.mute ?? mute
        s.faceDetection = other.faceDetection ?? faceDetection
        s.voiceRecognition = other.voiceRecognition ?? voiceRecognition
        return s
    }
}

/// The discovery beacon the unit broadcasts on UDP 8090 roughly every 1.5 s.
public struct Beacon: Sendable, Equatable, Codable {
    public var uuid: String
    public var name: String
    public var ip: String
    public var apMode: Bool
    /// Present after QR provisioning: echoes the number the app put in the QR code.
    public var key: String?

    public init(uuid: String, name: String, ip: String, apMode: Bool, key: String? = nil) {
        self.uuid = uuid
        self.name = name
        self.ip = ip
        self.apMode = apMode
        self.key = key
    }

    enum CodingKeys: String, CodingKey {
        case uuid, name, ip, key
        case apMode = "ap_mode"
    }

    /// Parses a beacon datagram. Returns nil for anything that is not a `updBroadcast` frame.
    public static func parse(datagram: Data) -> Beacon? {
        guard
            let obj = try? JSONDecoder().decode([String: JSONValue].self, from: datagram),
            obj["cmd"]?.stringValue == ProtocolConstants.beaconCommand,
            let uuid = obj["uuid"]?.stringValue,
            let ip = obj["ip"]?.stringValue
        else { return nil }
        return Beacon(
            uuid: uuid,
            name: obj["name"]?.stringValue ?? "",
            ip: ip,
            apMode: obj["ap_mode"]?.boolValue ?? false,
            key: obj["key"]?.stringValue ?? obj["key"]?.intValue.map(String.init)
        )
    }
}
