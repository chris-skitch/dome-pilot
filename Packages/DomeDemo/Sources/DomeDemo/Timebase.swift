import Foundation

/// Turns any `Clock<Duration>` into "elapsed time since the unit was created", so the
/// simulated unit can keep all its bookkeeping in plain `Duration`s and never has to name
/// the clock's instant type. Deadlines are absolute offsets, which makes periodic work
/// (frames, beacons, `gin`) catch up deterministically when a test clock jumps.
struct Timebase: Sendable {
    let now: @Sendable () -> Duration
    let sleepUntil: @Sendable (Duration) async throws -> Void

    init<C: Clock>(_ clock: C) where C.Duration == Duration {
        let origin = clock.now
        now = { origin.duration(to: clock.now) }
        sleepUntil = { offset in try await clock.sleep(until: origin.advanced(by: offset), tolerance: nil) }
    }
}

extension Duration {
    /// The duration in (fractional) seconds.
    var inSeconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
