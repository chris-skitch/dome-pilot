import Foundation
import Observation
import Security
import SwiftUI
import UIKit
import DomeProtocol
import DomeSession
import DomeDiscovery
import DomeDemo

/// The app's single source of truth: saved units, what is nearby, the live connection,
/// settings, sequences and controller bindings. Injected into the environment.
@MainActor
@Observable
final class AppModel {
    let environment: AppEnvironment

    /// This app's identity on every unit it pairs with.
    private(set) var identity: ClientIdentity
    /// True when the saved identity could not be read from the keychain at launch and
    /// `identity` is a stand-in for now. Models will not recognise it, so a refusal must
    /// not be taken to mean "needs pairing again". Retried when the app comes back to the
    /// foreground.
    private(set) var identityIsTemporary = false
    private(set) var units: [SavedUnit] {
        didSet {
            persistence.save(units, key: Persistence.Key.units)
            // Siri phrases can include a model's name; tell it when names change.
            if units.map(\.name) != oldValue.map(\.name) { DomePilotShortcuts.updateAppShortcutParameters() }
        }
    }
    var sequences: [SavedSequence] { didSet { persistence.save(sequences, key: Persistence.Key.sequences) } }
    var bindings: ControllerBindings { didSet { persistence.save(bindings, key: Persistence.Key.bindings) } }
    var settings: AppSettings {
        didSet {
            persistence.save(settings, key: Persistence.Key.settings)
            active?.setSpeedLimit(settings.effectiveSpeedLimit)
        }
    }

    /// Units seen on the network right now (paired or not).
    private(set) var discovered: [DiscoveredUnit] = []
    /// False when the automatic "listen for units" method is unavailable (it needs a
    /// permission from Apple on real devices); the slower network sweep still runs.
    private(set) var beaconAvailable = true
    /// The live connection, nil when not connected to any unit.
    private(set) var active: UnitConnection?
    /// Set by the Wi-Fi setup flow while a QR code is on screen, so the simulated unit's
    /// panel can "scan" it.
    var pendingProvisioningKey: String?
    /// The name of the connected game controller, nil when none.
    var controllerName: String?

    /// The in-process simulated unit when launched with `-simulated`, else nil.
    @ObservationIgnored let simulatedUnit: DemoUnit?
    /// The unit behind "Try the demo". Created on first use.
    @ObservationIgnored private var demoUnit: DemoUnit?
    @ObservationIgnored private let persistence: Persistence
    /// Battery widget and connection Live Activity.
    @ObservationIgnored private let batteryReporter = BatteryReporter()
    @ObservationIgnored private let manualSource = ManualUnitSource()
    @ObservationIgnored private let liveHosts = LatestValue<Set<String>>([])
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var availabilityTask: Task<Void, Never>?
    @ObservationIgnored private var scanUsers = 0
    /// While connected: listens for the connected model's announcements so a new address
    /// is followed. Separate from screen scanning; it never changes `discovered`.
    @ObservationIgnored private var followTask: Task<Void, Never>?
    /// While the connection is reconnecting or failed: a slow network sweep, for when the
    /// announcements cannot be heard.
    @ObservationIgnored private var followSweepTask: Task<Void, Never>?

    static let demoUnitUUID = "demo-unit"
    /// The running app's model, for App Intents (which are created outside the view tree).
    static private(set) weak var current: AppModel?

    init(environment: AppEnvironment = .fromProcess()) {
        self.environment = environment
        persistence = Persistence(defaults: environment.defaults)
        let savedUnits = persistence.loadList(SavedUnit.self, key: Persistence.Key.units) ?? []
        units = savedUnits
        sequences = persistence.loadList(SavedSequence.self, key: Persistence.Key.sequences) ?? []
        bindings = persistence.load(ControllerBindings.self, key: Persistence.Key.bindings) ?? .standard
        settings = persistence.load(AppSettings.self, key: Persistence.Key.settings) ?? AppSettings()

        let deviceName = String(UIDevice.current.name.prefix(24))
        if environment.isSimulated {
            let saved = persistence.load(ClientIdentity.self, key: Persistence.Key.identity)
            let identity = saved ?? ClientIdentity.generate(deviceName: deviceName)
            persistence.save(identity, key: Persistence.Key.identity)
            self.identity = identity
            // A simulated unit forgets its paired list between launches, so re-pair it
            // with us whenever the app remembers having paired.
            let alreadyPaired = savedUnits.contains { !$0.isDemo } || environment.skipOnboarding
            simulatedUnit = DemoUnit(name: "Model 042", paired: alreadyPaired ? [identity] : [])
        } else {
            if let stored = Self.loadKeychainIdentity(deviceName: deviceName) {
                identity = stored
            } else {
                // The keychain could not be read just now. Use a stand-in for this launch,
                // never save it over the real one, and try again on the next foreground.
                identity = ClientIdentity.generate(deviceName: deviceName)
                identityIsTemporary = true
            }
            simulatedUnit = nil
        }

        Self.current = self
        // Model names in Siri phrases come from `units`, which only `current` can answer.
        DomePilotShortcuts.updateAppShortcutParameters()
        DemoCamera.showsFrameCounter.set(false)
        if environment.isSimulated, environment.skipOnboarding, let simulatedUnit {
            let unit = SavedUnit(uuid: simulatedUnit.beacon.uuid, name: simulatedUnit.beacon.name,
                                 lastHost: simulatedUnit.beacon.ip)
            if !units.contains(where: { $0.uuid == unit.uuid }) { units.append(unit) }
            connect(to: unit)
        }
    }

    // MARK: Factories

    /// Connections to real (or simulated) units.
    var transportFactory: any TransportFactory {
        simulatedUnit ?? WebSocketTransportFactory()
    }

    private func transportFactory(for unit: SavedUnit) -> any TransportFactory {
        if unit.isDemo {
            if demoUnit == nil { demoUnit = DemoUnit(name: String(localized: "Demo model"), paired: [identity]) }
            return demoUnit!
        }
        return transportFactory
    }

    private func makeScanner() -> any UnitScanner {
        if let simulatedUnit {
            let beacons = BeaconStreamSource(source: .beacon) { simulatedUnit.beacons() }
            return CombinedScanner(beacons: beacons, sources: [manualSource])
        }
        let liveHosts = liveHosts
        let sweeper = SubnetSweeper(transportFactory: WebSocketTransportFactory(connectTimeout: .seconds(1)),
                                    exclude: { liveHosts.get() })
        return CombinedScanner(beacons: BeaconScanner(), sources: [sweeper, manualSource])
    }

    /// A coordinator for the pairing and Wi-Fi setup screens.
    func makePairingCoordinator() -> PairingCoordinator {
        let hotspot: any HotspotJoining = simulatedUnit.map { SimulatedHotspotJoiner(unit: $0) } ?? SystemHotspotJoiner()
        return PairingCoordinator(identity: identity, transportFactory: transportFactory,
                                  hotspot: hotspot, scanner: makeScanner())
    }

    // MARK: Scanning

    /// Call from a screen's `task`/`onAppear`; balance with `stopScanning()`.
    func startScanning() {
        scanUsers += 1
        guard scanTask == nil else { return }
        let scanner = makeScanner()
        scanTask = Task { [weak self] in
            for await list in scanner.units() {
                await self?.discoveredChanged(list)
            }
        }
        if let combined = scanner as? CombinedScanner {
            availabilityTask = Task { [weak self] in
                for await available in combined.beaconAvailability { self?.beaconAvailable = available }
            }
        }
        if let host = environment.presetHost { Task { await addManualUnit(host: host) } }
    }

    func stopScanning() {
        scanUsers = max(0, scanUsers - 1)
        guard scanUsers == 0 else { return }
        scanTask?.cancel(); scanTask = nil
        availabilityTask?.cancel(); availabilityTask = nil
        discovered = []
    }

    private func discoveredChanged(_ list: [DiscoveredUnit]) async {
        discovered = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        await followAddresses(in: list)
    }

    /// Follows paired models to a new address, including the connected one.
    private func followAddresses(in list: [DiscoveredUnit]) async {
        for seen in list {
            guard let uuid = seen.uuid, let index = units.firstIndex(where: { $0.uuid == uuid }),
                  !seen.directMode, units[index].lastHost != seen.host else { continue }
            units[index].lastHost = seen.host
            if let active, active.unit.uuid == uuid {
                liveHosts.set([seen.host])
                await active.updateHost(seen.host)
            }
        }
    }

    // MARK: Following the connected model (PROTOCOL.md Quirks: a new address in a beacon)

    /// Runs for the life of a connection: announcements are listened to all along (passive,
    /// nothing is sent); the network sweep runs only while the connection is reconnecting
    /// or failed, and never contacts the host the session is using (`liveHosts`).
    private func startFollowing(_ connection: UnitConnection) {
        stopFollowing()
        guard !connection.isDemo else { return }
        let beacons: any UnitScanner
        if let simulatedUnit {
            beacons = CombinedScanner(beacons: BeaconStreamSource(source: .beacon) { simulatedUnit.beacons() })
        } else {
            beacons = BeaconScanner()
        }
        followTask = Task { [weak self] in
            for await list in beacons.units() {
                await self?.followAddresses(in: list)
            }
        }
        watchFollowedConnection(connection)
    }

    private func stopFollowing() {
        followTask?.cancel(); followTask = nil
        followSweepTask?.cancel(); followSweepTask = nil
    }

    /// Starts or stops the sweep as the connection state changes.
    private func watchFollowedConnection(_ connection: UnitConnection) {
        guard active === connection, followTask != nil else { return }
        let state = withObservationTracking { connection.connection } onChange: { [weak self, weak connection] in
            Task { @MainActor in
                guard let self, let connection else { return }
                self.watchFollowedConnection(connection)
            }
        }
        let lost: Bool = switch state {
        case .reconnecting, .failed: true
        default: false
        }
        if !lost {
            followSweepTask?.cancel(); followSweepTask = nil
            return
        }
        // The simulated model always announces itself; no sweep needed.
        guard followSweepTask == nil, simulatedUnit == nil else { return }
        let liveHosts = liveHosts
        let sweeper = SubnetSweeper(transportFactory: WebSocketTransportFactory(connectTimeout: .seconds(1)),
                                    exclude: { liveHosts.get() })
        followSweepTask = Task { [weak self] in
            // A short Wi-Fi blip usually recovers by itself; only sweep if it lasts.
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            for await list in sweeper.units() {
                await self?.followAddresses(in: list)
            }
        }
    }

    /// Checks a typed address and, if a unit answers there, lists it. Returns nil when
    /// the text is not an address or nothing answered.
    @discardableResult
    func addManualUnit(host text: String) async -> DiscoveredUnit? {
        guard let host = ManualEntry.normalizedHost(text) else { return nil }
        guard !liveHosts.get().contains(host) else { return nil }
        guard let unit = await probeUnit(host: host, transportFactory: transportFactory) else { return nil }
        manualSource.add(unit)
        return unit
    }

    func isPaired(_ unit: DiscoveredUnit) -> Bool {
        guard let uuid = unit.uuid else { return false }
        return units.contains { $0.uuid == uuid }
    }

    // MARK: Saved units

    /// Remembers a unit after a successful pairing and returns the saved record.
    @discardableResult
    func savePairedUnit(uuid: String, name: String, host: String) -> SavedUnit {
        let unit = SavedUnit(uuid: uuid, name: name.isEmpty ? String(localized: "My model") : name, lastHost: host)
        if let index = units.firstIndex(where: { $0.uuid == uuid }) {
            units[index].name = unit.name
            units[index].lastHost = host
            return units[index]
        }
        units.append(unit)
        return unit
    }

    func forget(_ unit: SavedUnit) async {
        if active?.unit.uuid == unit.uuid { await disconnect() }
        units.removeAll { $0.uuid == unit.uuid }
        if settings.lastUnitUUID == unit.uuid { settings.lastUnitUUID = nil }
    }

    /// The unit to offer first: the one used last, if it is still saved.
    var lastUsedUnit: SavedUnit? {
        units.first { $0.uuid == settings.lastUnitUUID } ?? units.first { !$0.isDemo }
    }

    // MARK: Connecting

    /// - Parameter host: connect to exactly this address, whatever was last seen on the
    ///   network. Used for "Connect directly", where an older sighting on home Wi-Fi may
    ///   still be listed for a few seconds after the model changed mode.
    func connect(to unit: SavedUnit, at host: String? = nil) {
        if let active {
            guard active.unit.uuid != unit.uuid else { return }
            Task { await disconnect(); connect(to: unit, at: host) }
            return
        }
        var unit = unit
        if let host {
            unit.lastHost = host
        } else if let seen = discovered.first(where: { $0.uuid == unit.uuid && !$0.directMode })
            ?? discovered.first(where: { $0.uuid == unit.uuid }) {
            // Go where the model was last seen: its home Wi-Fi address if it is there, its
            // own network's address if it is only seen in direct mode.
            unit.lastHost = seen.host
        }
        let connection = UnitConnection(unit: unit, identity: identity,
                                        transportFactory: transportFactory(for: unit),
                                        speedLimit: settings.effectiveSpeedLimit)
        active = connection
        liveHosts.set(unit.isDemo ? [] : [unit.lastHost])
        if let index = units.firstIndex(where: { $0.uuid == unit.uuid }) {
            units[index].lastConnected = Date()
            units[index].lastHost = unit.lastHost
        }
        if !unit.isDemo { settings.lastUnitUUID = unit.uuid }
        connection.start()
        startFollowing(connection)
        batteryReporter.watch(connection)
    }

    /// Connects to the built-in demo model. Nothing leaves the device.
    func connectDemo() {
        let unit = SavedUnit(uuid: Self.demoUnitUUID, name: String(localized: "Demo model"),
                             lastHost: "demo.local", isDemo: true)
        connect(to: unit)
    }

    func disconnect() async {
        guard let connection = active else { return }
        active = nil
        stopFollowing()
        liveHosts.set([])
        await batteryReporter.ended(connection)
        await connection.shutDown()
        if !environment.isSimulated, !connection.isDemo,
           connection.unit.lastHost == ProtocolConstants.directModeHost {
            leaveHotspotUnlessReconnected()
        }
    }

    /// After a connection to a model's own network (direct mode) ends, hand Wi-Fi back to
    /// the home network. The hotspot is joined persistently (see `SystemHotspotJoiner`), so
    /// this is where it is let go. Skipped when a direct-mode connection was started again
    /// straight away ("Try again" disconnects and reconnects).
    private func leaveHotspotUnlessReconnected() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, self.active?.unit.lastHost != ProtocolConstants.directModeHost else { return }
            await SystemHotspotJoiner().leaveJoinedHotspot()
        }
    }

    /// Updates the saved name after a successful rename on the unit.
    func renamed(_ unit: SavedUnit, to name: String) {
        if let index = units.firstIndex(where: { $0.uuid == unit.uuid }) { units[index].name = name }
    }

    // MARK: App lifecycle (safety rule 1)

    /// Anything other than `.active` (Control Centre, a call, Slide Over, background)
    /// takes control away from the person, so the unit is stopped.
    func scenePhaseChanged(_ phase: ScenePhase) {
        if phase == .active {
            retryKeychainIdentity()
            return
        }
        guard let active else { return }
        Task { await active.stop(for: .appBackgrounded) }
    }

    // MARK: Identity

    /// Reads the saved identity, distinguishing "none saved yet" (create and save one) from
    /// "could not read it" (nil: the caller must not create a replacement, which would
    /// overwrite or shadow the identity every model knows).
    private static func loadKeychainIdentity(deviceName: String) -> ClientIdentity? {
        let store = KeychainIdentityStore()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: store.service,
            kSecAttrAccount as String: store.account,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        switch SecItemCopyMatching(query as CFDictionary, nil) {
        case errSecSuccess:
            // The item exists: use it, or nothing (never `loadOrCreate`, which would save a
            // new identity over one it merely failed to read).
            return store.load()
        case errSecItemNotFound:
            return try? store.loadOrCreate(deviceName: deviceName)
        default:
            return nil
        }
    }

    /// After a launch whose identity could not be read: try again, and switch to the real
    /// identity when it is safe (nothing connected that the stand-in was accepted by).
    private func retryKeychainIdentity() {
        guard identityIsTemporary, !environment.isSimulated else { return }
        guard let stored = Self.loadKeychainIdentity(deviceName: identity.deviceName) else { return }
        // The demo model was made knowing the stand-in; switch once it is no longer in use.
        if let active {
            guard !active.isDemo, active.connection == .unauthorized else { return }
            let unit = active.unit
            adopt(stored)
            Task { await disconnect(); connect(to: unit) }
            return
        }
        adopt(stored)
    }

    private func adopt(_ stored: ClientIdentity) {
        identity = stored
        identityIsTemporary = false
        demoUnit = nil
    }

    // MARK: Sequences

    func upsert(_ sequence: SavedSequence) {
        if let index = sequences.firstIndex(where: { $0.id == sequence.id }) {
            sequences[index] = sequence
        } else {
            sequences.append(sequence)
        }
    }

    func delete(_ sequence: SavedSequence) {
        sequences.removeAll { $0.id == sequence.id }
    }
}
