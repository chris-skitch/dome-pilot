import Testing
import Foundation
import DomeProtocol
@testable import DomeVideo

@Suite struct VideoFeedTests {
    @Test func connectsToVideoPortAndDeliversFrames() async {
        let h = Harness()
        #expect(h.state == .idle)
        await h.startAndSettle()
        #expect(h.state == .connecting)
        #expect(h.factory.transports.count == 1)
        #expect(h.factory.last.port == 12121)
        #expect(h.factory.last.host == "10.0.0.7")

        await h.frame(); await h.frame(); await h.frame()
        #expect(h.state == .streaming)
        #expect(h.frames.values.map(\.index) == [0, 1, 2])
        #expect(h.frames.values.allSatisfy { $0.jpeg == sampleJPEG })
        #expect(h.transitions == [.connecting, .streaming])
        await h.feed.stop()
    }

    @Test func receivedAtFollowsTheInjectedClock() async {
        let h = Harness()
        await h.startAndSettle()
        await h.frame()
        await h.advance(0.5)
        await h.frame()
        let f = h.frames.values
        #expect(f.count == 2)
        let gap = f[0].receivedAt.duration(to: f[1].receivedAt)
        #expect(gap == .milliseconds(500))
        await h.feed.stop()
    }

    @Test func slowConsumerGetsOnlyTheLatestFrame() async {
        let h = Harness()
        let slow = h.feed.frames()
        await h.startAndSettle()
        for _ in 0..<5 { await h.frame() }
        var it = slow.makeAsyncIterator()
        let first = await it.next()
        #expect(first?.index == 4)
        await h.feed.stop()
    }

    @Test func statesStartWithTheCurrentValue() async {
        let h = Harness()
        var it = h.feed.states().makeAsyncIterator()
        #expect(await it.next() == .idle)
        await h.startAndSettle()
        var late = h.feed.states().makeAsyncIterator()
        #expect(await late.next() == .connecting)
        await h.feed.stop()
    }

    @Test func nothingIsEverSentOnTheSocket() async {
        let h = Harness()
        await h.startAndSettle()
        await h.frame()
        await h.advance(30)            // stalls, drops, reconnects
        await h.frame()
        await h.advance(30)
        #expect(h.factory.transports.count > 1)
        await h.feed.stop()
        for t in h.factory.transports {
            #expect(t.sentCount == 0)
            #expect(t.pingCount == 0)
        }
    }

    @Test func refusalFrameMeansInUseElsewhereAndNoReconnect() async {
        let h = Harness()
        await h.startAndSettle()
        h.factory.last.push(.text("{\"cmd\":\"streaming\",\"resultCode\":421}\n"))
        await h.settle()
        #expect(h.state == .inUseElsewhere)
        #expect(h.factory.last.wasClosed)
        await h.advance(60)
        #expect(h.factory.transports.count == 1)
        #expect(h.state == .inUseElsewhere)

        // An explicit start() tries again.
        await h.feed.start(); await h.settle()
        #expect(h.factory.transports.count == 2)
        #expect(h.state == .connecting)
        await h.frame()
        #expect(h.state == .streaming)
        await h.feed.stop()
    }

    @Test func code423IsAlsoARefusal() async {
        let h = Harness()
        await h.startAndSettle()
        h.factory.last.push(.text("{\"cmd\":\"streaming\",\"resultCode\":423}"))
        await h.settle()
        #expect(h.state == .inUseElsewhere)
        await h.advance(10)
        #expect(h.factory.transports.count == 1)
        await h.feed.stop()
        #expect(h.state == .idle)
    }

    @Test func otherTextMessagesAreIgnored() async {
        let h = Harness()
        await h.startAndSettle()
        h.factory.last.push(.text("not json"))
        h.factory.last.push(.text("{\"cmd\":\"gin\"}\n"))
        await h.settle()
        #expect(h.state == .connecting)
        #expect(h.frames.values.isEmpty)
        await h.feed.stop()
    }

    @Test func reconnectsEveryThreeSecondsAfterADrop() async {
        let h = Harness()
        await h.startAndSettle()
        await h.frame()
        h.factory.last.drop()
        await h.settle()
        #expect(h.state == .connecting)
        await h.advance(2.9)
        #expect(h.factory.transports.count == 1)
        await h.advance(0.1)
        #expect(h.factory.transports.count == 2)

        // The second connection drops too: another 3 s.
        h.factory.last.drop()
        await h.settle()
        await h.advance(2.9)
        #expect(h.factory.transports.count == 2)
        await h.advance(0.1)
        #expect(h.factory.transports.count == 3)

        await h.frame()
        #expect(h.state == .streaming)
        #expect(h.frames.values.map(\.index) == [0, 1])   // indices keep increasing
        await h.feed.stop()
    }

    @Test func failedConnectsAreRetriedEveryThreeSeconds() async {
        let h = Harness()
        h.factory.failNextConnects(2)
        await h.startAndSettle()
        #expect(h.factory.transports.count == 1)
        #expect(h.state == .connecting)
        await h.advance(3)
        #expect(h.factory.transports.count == 2)
        await h.advance(3)
        #expect(h.factory.transports.count == 3)
        await h.advance(4.9)
        #expect(h.factory.transports.count == 3)      // third one connected and is waiting
        await h.frame()
        #expect(h.state == .streaming)
        await h.feed.stop()
    }

    @Test func stallsAfterOneSecondAndRecovers() async {
        let h = Harness()
        await h.startAndSettle()
        await h.frame()
        await h.advance(0.9)
        #expect(h.state == .streaming)
        await h.advance(0.1)
        #expect(h.state == .stalled)
        await h.frame()
        #expect(h.state == .streaming)
        #expect(h.factory.transports.count == 1)
        #expect(h.transitions == [.connecting, .streaming, .stalled, .streaming])
        await h.feed.stop()
    }

    @Test func stallIsMeasuredFromTheLatestFrame() async {
        let h = Harness()
        await h.startAndSettle()
        await h.frame()
        await h.advance(0.8)
        await h.frame()
        await h.advance(0.9)
        #expect(h.state == .streaming)
        await h.advance(0.1)
        #expect(h.state == .stalled)
        await h.feed.stop()
    }

    @Test func noStallBeforeTheFirstFrame() async {
        let h = Harness()
        await h.startAndSettle()
        await h.advance(4.9)
        #expect(h.state == .connecting)
        #expect(h.factory.transports.count == 1)
        #expect(h.transitions == [.connecting])
        await h.feed.stop()
    }

    @Test func connectedSocketWithNoFirstFrameIsDroppedAfterFiveSecondsAndRetried() async {
        let h = Harness()
        await h.startAndSettle()
        let first = h.factory.last
        await h.advance(4.9)
        #expect(!first.wasClosed)
        await h.advance(0.1)
        #expect(first.wasClosed)
        #expect(h.state == .connecting)
        #expect(h.factory.transports.count == 1)
        await h.advance(2.9)
        #expect(h.factory.transports.count == 1)
        await h.advance(0.1)
        #expect(h.factory.transports.count == 2)
        #expect(h.transitions == [.connecting])            // never streamed: no .stalled
        await h.frame()
        #expect(h.state == .streaming)
        await h.advance(4.5)                               // the first-frame timer died with the first frame
        #expect(h.factory.transports.count == 2)
        #expect(!h.factory.last.wasClosed)
        await h.feed.stop()
    }

    @Test func lossOfAStreamingSocketPassesThroughStalled() async {
        let h = Harness()
        await h.startAndSettle()
        await h.frame()
        #expect(h.state == .streaming)
        h.factory.last.drop()                              // the unit closes the socket
        await h.settle()
        #expect(h.transitions == [.connecting, .streaming, .stalled, .connecting])
        await h.advance(3)
        #expect(h.factory.transports.count == 2)
        await h.feed.stop()
    }

    @Test func lossOfAStalledSocketDoesNotRepeatStalled() async {
        let h = Harness()
        await h.startAndSettle()
        await h.frame()
        await h.advance(1)
        #expect(h.state == .stalled)
        h.factory.last.drop()
        await h.settle()
        #expect(h.transitions == [.connecting, .streaming, .stalled, .connecting])
        await h.feed.stop()
    }

    @Test func fiveSecondStallDropsAndReconnects() async {
        let h = Harness()
        await h.startAndSettle()
        await h.frame()
        let first = h.factory.last
        await h.advance(4.9)
        #expect(h.state == .stalled)
        #expect(!first.wasClosed)
        await h.advance(0.1)
        #expect(first.wasClosed)
        #expect(h.state == .connecting)
        #expect(h.factory.transports.count == 1)
        await h.advance(3)
        #expect(h.factory.transports.count == 2)
        await h.frame()
        #expect(h.state == .streaming)
        await h.feed.stop()
    }

    @Test func stopAndStartAgain() async {
        let h = Harness()
        await h.feed.start(); await h.feed.start()     // idempotent
        await h.settle()
        #expect(h.factory.transports.count == 1)
        await h.frame()
        let first = h.factory.last

        await h.feed.stop(); await h.feed.stop()       // safe twice
        #expect(h.state == .idle)
        #expect(first.wasClosed)
        await h.advance(60)
        #expect(h.factory.transports.count == 1)
        #expect(h.state == .idle)

        await h.startAndSettle()
        #expect(h.factory.transports.count == 2)
        #expect(h.state == .connecting)
        await h.frame()
        #expect(h.state == .streaming)
        #expect(h.frames.values.map(\.index) == [0, 1])
        await h.feed.stop()
        #expect(h.state == .idle)
    }

    @Test func stopDuringReconnectWaitCancelsTheRetry() async {
        let h = Harness()
        await h.startAndSettle()
        h.factory.last.drop()
        await h.settle()
        await h.feed.stop()
        await h.advance(10)
        #expect(h.factory.transports.count == 1)
        #expect(h.state == .idle)
    }

    @Test func junkBinaryMessagesAreIgnored() async {
        let h = Harness()
        await h.startAndSettle()
        let t = h.factory.last
        t.push(.data(Data()))
        t.push(.data(Data([0x00, 0x01, 0x02, 0x03, 0x04])))
        t.push(.data(Data([0xFF])))
        await h.settle()
        #expect(h.state == .connecting)
        #expect(h.frames.values.isEmpty)
        await h.frame()
        #expect(h.state == .streaming)
        #expect(h.frames.values.map(\.index) == [0])
        await h.feed.stop()
    }

    @Test func junkDoesNotResetTheStallTimer() async {
        let h = Harness()
        await h.startAndSettle()
        await h.frame()
        await h.advance(0.5)
        h.factory.last.push(.data(Data([1, 2, 3, 4])))
        await h.settle()
        await h.advance(0.5)
        #expect(h.state == .stalled)
        await h.feed.stop()
    }
}
