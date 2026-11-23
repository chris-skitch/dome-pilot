import Foundation
import DomeProtocol

/// One received beacon, with the address it came from.
public struct BeaconSighting: Sendable, Equatable {
    public var beacon: Beacon
    /// Source address of the datagram, when known.
    public var senderHost: String?
    /// How the sighting should be labelled in a `DiscoveredUnit`.
    public var source: DiscoveredUnit.Source

    public init(beacon: Beacon, senderHost: String? = nil, source: DiscoveredUnit.Source = .beacon) {
        self.beacon = beacon
        self.senderHost = senderHost
        self.source = source
    }
}

/// Anything that produces beacon sightings: the UDP listener, or the app's demo unit.
public protocol BeaconSource: Sendable {
    /// Every sighting as it arrives (an event stream: nothing is replayed). Listening
    /// starts with the first iteration and stops when the stream is dropped.
    func sightings() -> AsyncStream<BeaconSighting>
    /// Whether sightings can currently be received. Yields the current value first.
    func availability() -> AsyncStream<Bool>
}

extension BeaconSource {
    public func availability() -> AsyncStream<Bool> {
        AsyncStream { $0.yield(true) }
    }
}

/// Adapts a stream of `Beacon` values (for example `DemoUnit.beacons()`) into a `BeaconSource`.
public struct BeaconStreamSource: BeaconSource {
    private let make: @Sendable () -> AsyncStream<Beacon>
    private let source: DiscoveredUnit.Source

    public init(source: DiscoveredUnit.Source = .demo, _ make: @escaping @Sendable () -> AsyncStream<Beacon>) {
        self.make = make
        self.source = source
    }

    public func sightings() -> AsyncStream<BeaconSighting> {
        let upstream = make()
        let source = self.source
        return AsyncStream { continuation in
            let task = Task {
                for await beacon in upstream {
                    continuation.yield(BeaconSighting(beacon: beacon, source: source))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Listens for the unit's discovery beacons on UDP port 8090.
///
/// One socket is shared by every stream of the same scanner value (and its copies); it is
/// opened when the first stream starts and closed when the last one ends. Receiving
/// broadcasts on a real iPhone needs Apple's multicast entitlement: without it binding
/// may fail, or broadcasts may simply never arrive. A bind or receive failure is reported
/// through `beaconAvailability` (false) and retried every `retryInterval`; it is never
/// thrown and never ends a stream. Silent non-delivery cannot be detected, so the app
/// should run the subnet sweep alongside (`CombinedScanner` does).
public struct BeaconScanner: UnitScanner, BeaconSource {
    private let hub: BeaconHub
    private let clock: any Clock<Duration>
    private let expiry: Duration

    /// - Parameters:
    ///   - port: UDP port to listen on (8090 on the real unit).
    ///   - bindAddress: IPv4 address to bind; `0.0.0.0` receives broadcasts. Tests use `127.0.0.1`.
    ///   - expiry: a unit not heard from for this long leaves `units()`.
    ///   - retryInterval: wait before trying to open the socket again after a failure.
    public init(port: Int = ProtocolConstants.beaconPort, bindAddress: String = "0.0.0.0",
                clock: any Clock<Duration> = ContinuousClock(),
                expiry: Duration = .seconds(10), retryInterval: Duration = .seconds(10)) {
        self.hub = BeaconHub(bindAddress: bindAddress, port: UInt16(clamping: port),
                             time: TimeSource(clock), retryInterval: retryInterval)
        self.clock = clock
        self.expiry = expiry
    }

    /// Units heard from in the last `expiry`, de-duplicated by uuid.
    public func units() -> AsyncStream<[DiscoveredUnit]> {
        CombinedScanner(beacons: self, sources: [], clock: clock, beaconExpiry: expiry).units()
    }

    /// Every parsed beacon as it arrives. Datagrams that are not beacons are dropped.
    public func sightings() -> AsyncStream<BeaconSighting> {
        let hub = self.hub
        return AsyncStream(bufferingPolicy: .bufferingNewest(64)) { continuation in
            let id = hub.subscribe { sighting in continuation.yield(sighting) }
            continuation.onTermination = { _ in hub.unsubscribe(id) }
        }
    }

    public func availability() -> AsyncStream<Bool> { hub.availability.stream() }

    /// False after the socket could not be opened or stopped receiving. True before the
    /// first attempt and after a successful bind.
    public var beaconAvailability: AsyncStream<Bool> { hub.availability.stream() }

    public var isAvailable: Bool { hub.availability.current }
}

/// The shared socket behind a `BeaconScanner`.
final class BeaconHub: @unchecked Sendable {
    let availability = StateBroadcaster<Bool>(true)
    private let bindAddress: String
    private let port: UInt16
    private let time: TimeSource
    private let retryInterval: Duration
    private let lock = NSLock()
    private var subscribers: [UUID: @Sendable (BeaconSighting) -> Void] = [:]
    private var listener: UDPListener?
    private var retryTask: Task<Void, Never>?
    private var generation = 0

    init(bindAddress: String, port: UInt16, time: TimeSource, retryInterval: Duration) {
        self.bindAddress = bindAddress
        self.port = port
        self.time = time
        self.retryInterval = retryInterval
    }

    func subscribe(_ handler: @escaping @Sendable (BeaconSighting) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        subscribers[id] = handler
        let first = subscribers.count == 1
        lock.unlock()
        if first { open() }
        return id
    }

    func unsubscribe(_ id: UUID) {
        lock.lock()
        subscribers[id] = nil
        let last = subscribers.isEmpty
        let listener = last ? self.listener : nil
        let retry = last ? self.retryTask : nil
        if last {
            self.listener = nil
            self.retryTask = nil
            generation += 1
        }
        lock.unlock()
        listener?.stop()
        retry?.cancel()
    }

    private func open() {
        lock.lock()
        guard !subscribers.isEmpty, listener == nil else { lock.unlock(); return }
        generation += 1
        let myGeneration = generation
        let listener = UDPListener(
            bindAddress: bindAddress, port: port,
            onDatagram: { [weak self] data, sender in self?.deliver(data, sender: sender) },
            onFailure: { [weak self] _ in self?.failed(generation: myGeneration) })
        self.listener = listener
        lock.unlock()
        if listener.start() {
            availability.send(true)
        }
    }

    private func deliver(_ data: Data, sender: String?) {
        guard let beacon = Beacon.parse(datagram: data) else { return }
        let sighting = BeaconSighting(beacon: beacon, senderHost: sender, source: .beacon)
        lock.lock()
        let targets = Array(subscribers.values)
        lock.unlock()
        for target in targets { target(sighting) }
    }

    private func failed(generation failedGeneration: Int) {
        lock.lock()
        guard failedGeneration == generation, !subscribers.isEmpty else { lock.unlock(); return }
        let old = listener
        listener = nil
        let time = self.time
        let interval = retryInterval
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            do { try await time.sleep(interval) } catch { return }
            self?.open()
        }
        lock.unlock()
        old?.stop()
        availability.send(false)
    }
}
