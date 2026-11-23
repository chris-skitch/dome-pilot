import Foundation
import Network
import Observation
import SwiftUI
import DomeProtocol
import DomeDiscovery
import DomeSession

/// Which step a failure happened in, because the same error means different things.
enum SetupRoute {
    /// Pairing over home Wi-Fi with the pair button.
    case pairButton
    /// Pairing in direct mode (the model's own network).
    case direct
    /// Registering after the model joined home Wi-Fi from the QR code.
    case qrCode
}

/// A failure in plain words, plus the kind of next step to offer.
struct SetupProblem: Equatable, Hashable {
    enum Kind: Hashable {
        case notAccepting, unreachable, noAnswer, refused, joinFailed
        case wifiTimeout, wifiRejected, alreadyConnected, other
    }

    var kind: Kind
    var title: String
    var message: String

    /// Nil for a cancellation, which is not a problem to report.
    @MainActor
    init?(_ error: Error, route: SetupRoute) {
        if error is CancellationError { return nil }
        let device = SetupDevice.name
        guard let pairing = error as? PairingError else {
            self.init(kind: .other,
                      title: String(localized: "Something went wrong"),
                      message: String(localized: "Try again. If it keeps happening, switch your model off and on again."))
            return
        }
        switch pairing {
        case .notAcceptingNewClients:
            switch route {
            case .pairButton:
                self.init(kind: .notAccepting,
                          title: String(localized: "Your model didn't let this \(device) in"),
                          message: String(localized: "The front light probably stopped flashing blue before we got there. It only flashes for about 30 seconds. Press the pair button again and tap the button straight away."))
            case .direct:
                self.init(kind: .notAccepting,
                          title: String(localized: "Your model isn't in direct mode yet"),
                          message: String(localized: "The back light should be yellow. Hold the mode button (button 5) for two seconds until it turns yellow, then try again."))
            case .qrCode:
                self.init(kind: .notAccepting,
                          title: String(localized: "Your model joined your Wi-Fi but didn't let this \(device) in"),
                          message: String(localized: "Press the pair button (button 4) on your model so its front light flashes blue, then try again."))
            }
        case .unitNotFound:
            switch route {
            case .direct:
                self.init(kind: .unreachable,
                          title: String(localized: "This \(device) couldn't reach your model"),
                          message: String(localized: "Open Settings › Wi-Fi and check that your model's network has a tick next to it. Then come back and try again."))
            case .pairButton, .qrCode:
                self.init(kind: .unreachable,
                          title: String(localized: "Couldn't reach your model"),
                          message: String(localized: "Check that your model is switched on and that this \(device) is on the same Wi-Fi as your model. Then try again."))
            }
        case .timedOut:
            self.init(kind: .noAnswer,
                      title: String(localized: "Your model stopped answering"),
                      message: String(localized: "Move a little closer to your model, check it's still switched on, and try again."))
        case .rejected:
            self.init(kind: .refused,
                      title: String(localized: "Your model said no"),
                      message: String(localized: "Switch your model off and on again, wait until its back light comes on, then try again."))
        case .hotspotUnavailable:
            self.init(kind: .joinFailed,
                      title: String(localized: "Couldn't join your model's Wi-Fi by itself"),
                      message: String(localized: "You can join it yourself in Settings. It takes a minute."))
        case .wifiRejected(let code):
            let message: String = switch code {
            case ProtocolConstants.resultInvalidPassword:
                String(localized: "Your model couldn't use that password. Check it (capital letters matter) and try again.")
            case 414:
                String(localized: "Your model couldn't find that Wi-Fi network. Check the name, and that your model is near your router.")
            case 410:
                String(localized: "That Wi-Fi network won't work with your model. It needs a 2.4 GHz network.")
            default:
                String(localized: "Your model couldn't join that Wi-Fi network. Check the name and password and try again.")
            }
            self.init(kind: .wifiRejected, title: String(localized: "Your model couldn't join your Wi-Fi"), message: message)
        case .unitDidNotRejoin:
            self.init(kind: .wifiTimeout,
                      title: String(localized: "Your model didn't show up on your Wi-Fi"),
                      message: String(localized: "Check the Wi-Fi name and password, and that it's a 2.4 GHz network. Then try again."))
        case .sessionActive:
            self.init(kind: .alreadyConnected,
                      title: String(localized: "Already connected"),
                      message: String(localized: "This \(device) is already connected to your model."))
        }
    }

    init(kind: Kind, title: String, message: String) {
        self.kind = kind
        self.title = title
        self.message = message
    }

    /// The QR-code wait ran out of time.
    static var qrTimeout: SetupProblem {
        SetupProblem(kind: .wifiTimeout,
                     title: String(localized: "Your model didn't join your Wi-Fi"),
                     message: String(localized: "We waited 90 seconds but it didn't appear. The usual causes are a mistyped password, a 5 GHz network, or the code being held up after the front light stopped flashing blue."))
    }

    /// Pairing succeeded but the model never said who it is.
    static var noIdentity: SetupProblem {
        SetupProblem(kind: .other,
                     title: String(localized: "Your model didn't say who it is"),
                     message: String(localized: "Switch your model off and on again, then try again."))
    }
}

// MARK: - Local network permission

/// Whether this app may talk to devices on the local network.
enum SetupNetworkAccess: Equatable {
    case allowed
    case denied
    /// Not on any Wi-Fi network.
    case noWiFi
}

enum SetupNetworkCheck {
    /// Checks the local network permission without bothering the person. Opening a
    /// connection to the router also makes iOS show its permission prompt the first time.
    @MainActor
    static func check(model: AppModel) async -> SetupNetworkAccess {
        if model.environment.isSimulated {
            return SetupTestHooks.denyNetwork ? .denied : .allowed
        }
        guard let host = LocalNetwork.currentSweepHosts().first else { return .noWiFi }
        return await probe(host: host)
    }

    /// One TCP attempt to a local address. iOS reports a refused local-network permission
    /// as an unsatisfied path with the reason `.localNetworkDenied`.
    private static func probe(host: String) async -> SetupNetworkAccess {
        await withCheckedContinuation { (continuation: CheckedContinuation<SetupNetworkAccess, Never>) in
            let port = NWEndpoint.Port(rawValue: UInt16(ProtocolConstants.controlPort)) ?? 8887
            let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
            let queue = DispatchQueue(label: "onboarding.network-check")
            let once = SetupOnce()
            let finish: @Sendable (SetupNetworkAccess) -> Void = { result in
                guard once.claim() else { return }
                connection.cancel()
                continuation.resume(returning: result)
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .waiting:
                    let denied = connection.currentPath?.unsatisfiedReason == .localNetworkDenied
                    finish(denied ? .denied : .allowed)
                case .ready, .failed:
                    finish(.allowed)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 3) { finish(.allowed) }
        }
    }
}

/// Lets exactly one caller through.
private final class SetupOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}

/// Opens this app's page in the Settings app.
@MainActor
func setupOpenAppSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url)
    }
}

// MARK: - Models that need pairing again

/// Remembers which saved models refused this device as no longer paired, so the list of
/// models can offer "Pair again". It watches the live connection: `.unauthorized` marks
/// the model, a successful connection clears it.
@MainActor
@Observable
final class SetupPairingNeeds {
    static let shared = SetupPairingNeeds()

    private(set) var uuids: Set<String> = []
    /// The list of models connects to the last one by itself only once per launch, so a
    /// deliberate disconnect is not undone.
    var autoConnectDone = false
    /// Models whose last connection attempt in this launch ended without connecting (the
    /// person gave up, or it failed). Not saved: a new launch starts clean.
    private(set) var failedThisLaunch: Set<String> = []

    @ObservationIgnored private var watchedUUID: String?
    @ObservationIgnored private var watchedConnected = false

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private let key = "onboarding.needsPairing.v1"

    func attach(_ model: AppModel) {
        guard self.model !== model else { return }
        self.model = model
        if model.environment.resetState { model.environment.defaults.removeObject(forKey: key) }
        uuids = Set(model.environment.defaults.stringArray(forKey: key) ?? [])
        if model.environment.isSimulated, SetupTestHooks.needsPairing {
            uuids.formUnion(model.units.filter { !$0.isDemo }.map(\.uuid))
        }
        observe()
    }

    func needsPairing(_ unit: SavedUnit) -> Bool { uuids.contains(unit.uuid) }

    func clear(_ uuid: String) {
        guard uuids.contains(uuid) else { return }
        uuids.remove(uuid)
        save()
    }

    private func mark(_ uuid: String) {
        guard !uuids.contains(uuid) else { return }
        uuids.insert(uuid)
        save()
    }

    private func save() {
        model?.environment.defaults.set(Array(uuids), forKey: key)
    }

    private func observe() {
        guard let model else { return }
        let seen = withObservationTracking { () -> (String, ConnectionState)? in
            guard let active = model.active, !active.isDemo else { return nil }
            return (active.unit.uuid, active.connection)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        guard let (uuid, state) = seen else {
            // The connection ended: remember whether it ever got through.
            if let watchedUUID, !watchedConnected { failedThisLaunch.insert(watchedUUID) }
            watchedUUID = nil
            watchedConnected = false
            return
        }
        if watchedUUID != uuid {
            if let watchedUUID, !watchedConnected { failedThisLaunch.insert(watchedUUID) }
            watchedUUID = uuid
            watchedConnected = false
        }
        if state == .connected {
            watchedConnected = true
            failedThisLaunch.remove(uuid)
        }
        switch state {
        // With a stand-in identity (the keychain could not be read this launch) every model
        // refuses; that says nothing about whether it needs pairing again.
        case .unauthorized: if !model.identityIsTemporary { mark(uuid) }
        case .connected: clear(uuid)
        default: break
        }
    }
}
