import Foundation
import DomeProtocol

/// Default limits for a probe.
public enum ProbeDefaults {
    public static let connectTimeout: Duration = .seconds(1)
    /// A real model does not answer an unpaired `paired_list`; it sends its state to every
    /// connection once every 5 s, so the wait has to cover one full interval.
    public static let replyTimeout: Duration = .seconds(7)
}

/// One unauthenticated `paired_list` → `gin`. Used by the sweeper and by manual entry.
///
/// Opens one socket to port 8887, sends `paired_list`, waits for the `gin` frame the unit
/// answers with, and closes. Returns nil on anything else: connect failure or timeout, a
/// reply that is not a state frame, binary data, the socket closing first, or no reply
/// within the timeout. Never retries (the unit rate-limits connections).
/// The returned unit has `source == .manual`; the sweeper uses the longer overload.
public func probeUnit(host: String, transportFactory: any TransportFactory) async -> DiscoveredUnit? {
    await probeUnit(host: host, transportFactory: transportFactory, source: .manual)
}

/// `probeUnit` with explicit port, limits, clock and source.
public func probeUnit(
    host: String,
    port: Int = ProtocolConstants.controlPort,
    transportFactory: any TransportFactory,
    clock: any Clock<Duration> = ContinuousClock(),
    connectTimeout: Duration = ProbeDefaults.connectTimeout,
    replyTimeout: Duration = ProbeDefaults.replyTimeout,
    source: DiscoveredUnit.Source = .manual
) async -> DiscoveredUnit? {
    await probe(host: host, port: port, transportFactory: transportFactory, time: TimeSource(clock),
                connectTimeout: connectTimeout, replyTimeout: replyTimeout, source: source)
}

func probe(
    host: String, port: Int, transportFactory: any TransportFactory, time: TimeSource,
    connectTimeout: Duration, replyTimeout: Duration, source: DiscoveredUnit.Source
) async -> DiscoveredUnit? {
    let transport = transportFactory.makeTransport(host: host, port: port)
    let closeIt: @Sendable () async -> Void = { await transport.close() }
    do {
        guard try await withDeadline(connectTimeout, on: time, onTimeout: closeIt, operation: {
            try await transport.connect()
            return true
        }) != nil else {
            await transport.close()
            return nil
        }
        let robot = try await withDeadline(replyTimeout, on: time, onTimeout: closeIt) { () async throws -> RobotState? in
            try await transport.send(.text(RobotCommand.pairedList.wireText(seq: 1)))
            while true {
                guard case .text(let frame) = try await transport.receive() else { return nil }
                for message in InboundMessage.parse(frame: frame) {
                    switch message {
                    case .state(let state): return state
                    case .response, .streamingRefused: return nil
                    case .other: continue
                    }
                }
            }
        }
        await transport.close()
        guard let robot, let robot else { return nil }
        let name = robot.name.flatMap { $0.isEmpty ? nil : $0 } ?? host
        return DiscoveredUnit(uuid: robot.uuid.flatMap { $0.isEmpty ? nil : $0 }, name: name, host: host,
                              // The direct-mode address always means direct mode: a real model
                              // has been seen answering there without saying so.
                              directMode: host == ProtocolConstants.directModeHost || (robot.apMode ?? false),
                              source: source)
    } catch {
        await transport.close()
        return nil
    }
}
