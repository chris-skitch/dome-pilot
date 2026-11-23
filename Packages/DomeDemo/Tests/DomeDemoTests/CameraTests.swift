import Foundation
import CoreGraphics
import Testing
import DomeProtocol
@testable import DomeDemo

@Suite("Camera")
struct CameraTests {
    @Test func tenFramesASecondAsJPEGsOfTheDocumentedSize() async throws {
        let rig = Rig()
        let cam = try await Client.camera(rig.unit)
        await rig.advance(.seconds(1))
        #expect(await eventually { await cam.inbox.frames.count == 10 })
        await rig.advance(.milliseconds(2500))
        #expect(await eventually { await cam.inbox.frames.count == 35 })
        let frames = await cam.inbox.frames
        for frame in [frames[0], frames[34]] {
            let image = try #require(decodeJPEG(frame), "frame is not a JPEG")
            // As transmitted (pre-rotated): portrait. Rotated clockwise it is 480 x 360.
            #expect(image.width == 360)
            #expect(image.height == 480)
            #expect(DemoCamera.uprightWidth == 480 && DemoCamera.uprightHeight == 360)
        }
        #expect(await cam.inbox.texts.isEmpty)
        #expect(await rig.unit.cameraFramesGenerated() == 35)
        #expect(await rig.unit.receivedOnCamera().isEmpty) // the unit never needs anything from the viewer
    }

    @Test func noFramesAreGeneratedWithoutAViewer() async throws {
        let rig = Rig()
        await rig.advance(.seconds(5))
        #expect(await rig.unit.cameraFramesGenerated() == 0)
        // A control client does not count as a viewer.
        let c = try await rig.loggedInClient()
        await rig.advance(.seconds(5))
        #expect(await rig.unit.cameraFramesGenerated() == 0)
        _ = c
    }

    @Test func framesStopWhenTheViewerLeavesAndResumeForTheNextOne() async throws {
        let rig = Rig()
        let cam = try await Client.camera(rig.unit)
        await rig.advance(.milliseconds(500))
        #expect(await eventually { await cam.inbox.frames.count == 5 })
        await cam.close()
        let generated = await rig.unit.cameraFramesGenerated()
        await rig.advance(.seconds(3))
        #expect(await rig.unit.cameraFramesGenerated() == generated)
        #expect(rig.clock.sleeperCount == 0) // no timer left running

        let next = try await Client.camera(rig.unit)
        await rig.advance(.milliseconds(300))
        #expect(await eventually { await next.inbox.frames.count == 3 })
    }

    @Test func aSecondViewerGetsTheStreamingTextFrameThenIsClosed() async throws {
        let rig = Rig()
        let first = try await Client.camera(rig.unit)
        let second = try await Client.camera(rig.unit) // the socket opens...
        #expect(await eventually { await second.inbox.endError != nil }) // ...and is then closed
        let texts = await second.inbox.texts
        #expect(texts == ["{\"cmd\":\"streaming\",\"resultCode\":421}"])
        #expect(await second.inbox.parsed == [.streamingRefused(resultCode: 421)])
        #expect(await second.inbox.frames.isEmpty)
        await #expect(throws: TransportError.self) { _ = try await second.transport.receive() }

        // The first viewer is undisturbed.
        await rig.advance(.milliseconds(200))
        #expect(await eventually { await first.inbox.frames.count == 2 })
        #expect(await first.inbox.endError == nil)
        #expect(await rig.unit.connectionCounts().camera == 1)

        // Once it leaves, the camera is free again.
        await first.close()
        let third = try await Client.camera(rig.unit)
        await rig.advance(.milliseconds(100))
        #expect(await eventually { await third.inbox.frames.count == 1 })
        #expect(await third.inbox.texts.isEmpty)
    }

    @Test func videoInUseFaultRefusesEvenTheFirstViewer() async throws {
        let rig = Rig()
        await rig.unit.inject(.videoInUse)
        let cam = try await Client.camera(rig.unit)
        #expect(await eventually { await cam.inbox.endError != nil })
        #expect(await cam.inbox.parsed == [.streamingRefused(resultCode: 421)])
        await rig.advance(.seconds(1))
        #expect(await rig.unit.cameraFramesGenerated() == 0)
        await rig.unit.clearFaults()
        let ok = try await Client.camera(rig.unit)
        await rig.advance(.milliseconds(100))
        #expect(await eventually { await ok.inbox.frames.count == 1 })
    }

    @Test func stallVideoKeepsTheSocketOpenButStopsFramesUntilCleared() async throws {
        let rig = Rig()
        let cam = try await Client.camera(rig.unit)
        await rig.advance(.seconds(1))
        #expect(await eventually { await cam.inbox.frames.count == 10 })
        await rig.unit.inject(.stallVideo)
        await rig.advance(.seconds(3))
        await ManualClock.settle()
        #expect(await cam.inbox.frames.count == 10)
        #expect(await cam.inbox.endError == nil)
        try await cam.transport.ping() // still connected
        await rig.unit.clearFaults()
        await rig.advance(.milliseconds(500))
        #expect(await eventually { await cam.inbox.frames.count == 15 })
    }

    @Test func aSlowCameraConsumerNeverBuildsAnUnboundedBacklog() async throws {
        let channel = DemoChannel(limit: 100)
        for i in 0..<150 { channel.push(.data(Data([UInt8(i)]))) }
        // Latest wins: the oldest 50 were dropped.
        #expect(try await channel.next() == .data(Data([50])))
        channel.closeFromServer(reason: "done")
        var remaining = 0
        while (try? await channel.next()) != nil { remaining += 1 }
        #expect(remaining == 99)
    }

    @Test func theTestCardIsUprightAfterRotatingClockwise() throws {
        let upright = try renderedPixels(pose: DemoPose(), frame: 0)
        #expect(upright.width == 480 && upright.height == 360)
        // Sky is blue at the top, ground is brown at the bottom.
        let sky = upright.rgb(450, 8)
        #expect(sky.b > 180 && sky.b > sky.r + 40, "sky \(sky)")
        let ground = upright.rgb(450, 350)
        #expect(ground.r > ground.b + 30 && ground.r < 200, "ground \(ground)")
        // The red landmark straight ahead stands on the horizon, left-right centred.
        let tower = upright.rgb(250, 120)
        #expect(tower.r > 170 && tower.g < 110 && tower.b < 110, "tower \(tower)")
        // The frame counter sits at the top left.
        let counter = (0..<60).contains { x in (0..<40).contains { y in
            let p = upright.rgb(8 + x, 8 + y)
            return p.r > 200 && p.g > 170 && p.b < 120 // counter yellow
        } }
        #expect(counter)
    }

    @Test func theDomeTurningPansTheLandmarks() throws {
        func towerIsAt(_ x: Int, _ pose: DemoPose) throws -> Bool {
            let p = try renderedPixels(pose: pose).rgb(x, 120)
            return p.r > 170 && p.g < 110 && p.b < 110
        }
        #expect(try towerIsAt(250, DemoPose()))
        // Dome turned 10 degrees right: the scene moves left by 80 pixels.
        #expect(try towerIsAt(170, DemoPose(domeDegrees: 10)))
        #expect(try !towerIsAt(250, DemoPose(domeDegrees: 10)))
        #expect(try towerIsAt(330, DemoPose(domeDegrees: -10)))
    }

    @Test func drivingChangesTheGroundAndLandmarkSize() throws {
        let still = try #require(DemoCamera.jpeg(pose: DemoPose(), frame: 1))
        let moved = try #require(DemoCamera.jpeg(pose: DemoPose(forward: 2.3), frame: 1))
        #expect(still != moved)
        let a = try uprightPixels(still)
        let b = try uprightPixels(moved)
        // Close to the horizon the tower grows as the unit drives forwards.
        func towerTop(_ p: Pixels) -> Int {
            (0..<p.height).first { y in let c = p.rgb(250, y); return c.r > 170 && c.g < 110 && c.b < 110 } ?? p.height
        }
        #expect(towerTop(b) < towerTop(a))
    }

    @Test func eachFrameDiffersBecauseOfTheCounter() throws {
        let a = try #require(DemoCamera.jpeg(pose: DemoPose(), frame: 1))
        let b = try #require(DemoCamera.jpeg(pose: DemoPose(), frame: 2))
        #expect(a != b)
    }

    @Test func framesFollowTheUnitsPoseWhileConnected() async throws {
        let rig = Rig()
        let c = try await rig.loggedInClient()
        let cam = try await Client.camera(rig.unit)
        for _ in 0..<5 {
            try await c.send(.headDir(1))
            await rig.advance(.milliseconds(200))
        }
        try await c.send(.headStop)
        #expect(await eventually { await cam.inbox.frames.count == 10 })
        let frames = await cam.inbox.frames
        let first = try uprightPixels(frames[0])
        let last = try uprightPixels(frames[9])
        // The dome turned 45 degrees in the second: the red tower (bearing 0) left the centre.
        func red(_ p: Pixels, _ x: Int) -> Bool { let c = p.rgb(x, 120); return c.r > 170 && c.g < 110 && c.b < 110 }
        #expect(red(first, 214)) // frame 1 is 100 ms in: the dome has turned 4.5 degrees, 36 px
        #expect(!red(last, 250))
        let pose = await rig.unit.cameraPose()
        #expect(abs(pose.domeDegrees - 45) < 0.5)
    }
}

@Suite("Beacons and provisioning")
struct BeaconTests {
    actor Collected {
        var beacons: [Beacon] = []
        func add(_ b: Beacon) { beacons.append(b) }
    }

    @Test func beaconStreamEmitsOneAtOnceThenEveryOneAndAHalfSeconds() async throws {
        let rig = Rig(directMode: false)
        let stream = rig.unit.beacons()
        let got = Collected()
        let task = Task { for await b in stream { await got.add(b) } }
        await rig.advance(.milliseconds(4500))
        #expect(await eventually { await got.beacons.count == 4 })
        await rig.advance(.milliseconds(1499))
        await ManualClock.settle()
        #expect(await got.beacons.count == 4)
        await rig.advance(.milliseconds(1))
        #expect(await eventually { await got.beacons.count == 5 })
        let b = try #require(await got.beacons.first)
        #expect(b == rig.unit.beacon)
        #expect(b.uuid == DemoUnit.defaultUUID)
        #expect(b.name == "Demo unit")
        #expect(b.apMode == false)
        #expect(b.key == nil)
        task.cancel()
        await task.value
        #expect(rig.clock.sleeperCount == 0) // the producer stops with the stream
    }

    @Test func beaconFollowsProvisioningDirectModeAndRenames() async throws {
        let rig = Rig(directMode: true)
        #expect(rig.unit.beacon.apMode == true)
        #expect(rig.unit.beacon.ip == ProtocolConstants.directModeHost)
        await rig.unit.simulateProvisioning(key: "417")
        var b = rig.unit.beacon
        #expect(b.key == "417")
        #expect(b.apMode == false)
        #expect(b.ip == "192.168.1.50")
        // The wire form parses back as a real beacon datagram.
        let data = try JSONEncoder().encode(b).prefix(0) + Data(
            "{\"cmd\":\"updBroadcast\",\"uuid\":\"\(b.uuid)\",\"ap_mode\":false,\"name\":\"\(b.name)\",\"ip\":\"\(b.ip)\",\"key\":\"417\"}".utf8)
        #expect(Beacon.parse(datagram: data) == b)
        await rig.unit.setDirectMode(true)
        b = rig.unit.beacon
        #expect(b.apMode == true && b.key == nil)
    }

    @Test func provisionedUnitAcceptsTheOwnerWhoPairedInTheWindow() async throws {
        let rig = Rig(directMode: false)
        await rig.unit.inject(.openPairWindow)
        await rig.unit.simulateProvisioning(key: "7")
        let c = try await Client.control(rig.unit, host: rig.unit.beacon.ip)
        #expect(try await c.login().isOK)
    }

    @Test func noBeaconsWhilePoweredOff() async throws {
        let rig = Rig()
        await rig.unit.powerOff()
        let stream = rig.unit.beacons()
        let got = Collected()
        let task = Task { for await b in stream { await got.add(b) } }
        await rig.advance(.seconds(10))
        await ManualClock.settle()
        #expect(await got.beacons.isEmpty)
        await rig.unit.powerOn()
        await rig.advance(.milliseconds(1500))
        #expect(await eventually { await got.beacons.isEmpty == false })
        task.cancel()
    }
}
