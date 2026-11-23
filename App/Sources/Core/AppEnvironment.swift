import Foundation
import NetworkExtension
import DomeProtocol
import DomeDiscovery
import DomeDemo

/// How this launch talks to a unit.
///
/// Launch arguments (for UI tests, reviews and screenshots):
/// - `-simulated`       every connection goes to an in-process simulated unit that behaves
///                      like a real one, including pairing. A small on-screen panel stands
///                      in for the unit's physical buttons.
/// - `-skipOnboarding`  with `-simulated`: start already paired and connected.
/// - `-resetState`      with `-simulated`: forget everything saved before starting.
/// - `-unitHost <ip>`   offer this address as a manually entered unit (for sim/fake_r2.py).
///                      Honoured with `-simulated`, or in a debug build.
struct AppEnvironment {
    enum Mode { case real, simulated }

    let mode: Mode
    let skipOnboarding: Bool
    let resetState: Bool
    let presetHost: String?
    let defaults: UserDefaults

    /// The simulated model and every review hook exist only in debug builds.
    private static func simulatedRequested(_ args: [String]) -> Bool {
        #if DEBUG
        return args.contains("-simulated")
        #else
        return false
        #endif
    }

    static func fromProcess() -> AppEnvironment {
        let args = ProcessInfo.processInfo.arguments
        let simulated = simulatedRequested(args)
        var host: String?
        #if DEBUG
        let hostAllowed = true
        #else
        let hostAllowed = simulated
        #endif
        if hostAllowed, let i = args.firstIndex(of: "-unitHost"), i + 1 < args.count { host = args[i + 1] }
        let suite = simulated ? "me.skitch.domepilot.simulated" : nil
        let defaults = suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
        let env = AppEnvironment(
            mode: simulated ? .simulated : .real,
            skipOnboarding: args.contains("-skipOnboarding"),
            // Only ever wipes the simulated store, never the person's real data.
            resetState: simulated && args.contains("-resetState"),
            presetHost: host,
            defaults: defaults
        )
        if env.resetState {
            for key in [Persistence.Key.units, Persistence.Key.sequences, Persistence.Key.bindings,
                        Persistence.Key.settings, Persistence.Key.identity] {
                defaults.removeObject(forKey: key)
            }
        }
        return env
    }

    var isSimulated: Bool { mode == .simulated }
}

/// Joins the unit's own hotspot using the system's Wi-Fi configuration API.
/// Does nothing useful in the iOS Simulator, where it throws and the pairing flow
/// falls back to asking the person to join the network in Settings.
///
/// The configuration is persistent (`joinOnce = false`): with `joinOnce` iOS drops the
/// network once the app has been in the background for a short while, which ends a
/// direct-mode drive after a trip to Settings with nothing to bring it back. The app lets
/// go of it itself with `leaveJoinedHotspot()`: when Wi-Fi setup starts, and when a
/// direct-mode connection ends (`AppModel.disconnect`).
struct SystemHotspotJoiner: HotspotJoining {
    func join(ssidPrefix: String, passphrase: String) async throws {
        #if targetEnvironment(simulator)
        throw PairingError.hotspotUnavailable
        #else
        let configuration = NEHotspotConfiguration(ssidPrefix: ssidPrefix, passphrase: passphrase, isWEP: false)
        configuration.joinOnce = false
        do {
            try await NEHotspotConfigurationManager.shared.apply(configuration)
        } catch let error as NSError
            where error.domain == NEHotspotConfigurationErrorDomain
            && error.code == NEHotspotConfigurationError.alreadyAssociated.rawValue {
            return
        } catch let error as NSError
            where error.domain == NEHotspotConfigurationErrorDomain
            && error.code == NEHotspotConfigurationError.userDenied.rawValue {
            throw HotspotJoinDeclined()
        }
        #endif
    }

    func leaveJoinedHotspot() async {
        #if !targetEnvironment(simulator)
        // Remove what was configured under each prefix and, since it is not documented
        // which name a prefix configuration is listed under, every configured name that
        // starts with one of the prefixes too.
        let prefixes = ProtocolConstants.directModeSSIDPrefixes
        let configured = await NEHotspotConfigurationManager.shared.configuredSSIDs()
        let names = Set(prefixes + configured.filter { name in prefixes.contains { name.hasPrefix($0) } })
        for name in names {
            NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: name)
        }
        #endif
    }
}

/// Stand-in for the hotspot join in simulated mode: it works only when the simulated
/// unit has been switched to direct mode with the on-screen panel.
struct SimulatedHotspotJoiner: HotspotJoining {
    let unit: DemoUnit

    func join(ssidPrefix: String, passphrase: String) async throws {
        guard unit.beacon.apMode else { throw PairingError.hotspotUnavailable }
    }

    func leaveJoinedHotspot() async {}
}
