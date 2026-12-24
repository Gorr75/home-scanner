import XCTest
@testable import RoomScanCore

final class WallTabletTests: XCTestCase {
    func testUnassignedRoomsSitOnTheGroundStoreyAndFloorsStackAtThreeMetres() throws {
        var home = SampleApartment.make()
        home.rooms[0].floor = nil
        home.rooms[1].floor = 1
        let poses = WallTabletLayout.poses(for: home)
        XCTAssertEqual(poses.count, 2)
        let kitchen = try XCTUnwrap(poses.first { $0.roomId == SampleApartment.kitchenID })
        let living = try XCTUnwrap(poses.first { $0.roomId == SampleApartment.livingRoomID })
        XCTAssertEqual(kitchen.storey, 0)
        XCTAssertEqual(living.storey, 1)
        XCTAssertEqual(kitchen.offset.y, 0, accuracy: 1e-9)
        XCTAssertEqual(living.offset.y, FloorStack.storyHeight, accuracy: 1e-9)
        XCTAssertEqual(WallTabletLayout.storey(for: home.rooms[0]), 0)
    }

    func testWholeHouseViewpointFramesEveryRoom() {
        var home = SampleApartment.make()
        home.rooms[1].floor = 1
        let poses = WallTabletLayout.poses(for: home)
        let bounds = WallTabletLayout.worldBounds(of: poses)
        XCTAssertGreaterThan(bounds.max.y, FloorStack.storyHeight)
        let camera = WallTabletLayout.wholeHouseViewpoint(for: home)
        XCTAssertGreaterThan(camera.position.y, bounds.center.y)
        XCTAssertEqual(camera.fieldOfView, 48, accuracy: 1e-9)
    }

    func testFocusUsesTheSavedViewpointWhenOneExists() throws {
        var home = SampleApartment.make()
        let saved = CameraViewpoint(
            position: Vec3(x: 1, y: 2, z: 3),
            target: Vec3(x: 1.5, y: 1, z: 1.5),
            fieldOfView: 42
        )
        home.rooms[0].viewpoint = saved
        home.rooms[0].floor = 1
        let pose = try XCTUnwrap(WallTabletLayout.poses(for: home).first { $0.roomId == SampleApartment.kitchenID })
        let focus = WallTabletLayout.focusViewpoint(for: pose)
        XCTAssertEqual(focus.position.x, saved.position.x + pose.offset.x, accuracy: 1e-9)
        XCTAssertEqual(focus.position.y, saved.position.y + pose.offset.y, accuracy: 1e-9)
        XCTAssertEqual(focus.fieldOfView, 42, accuracy: 1e-9)
    }

    func testFocusFramesTheRoomWhenNoViewpointIsSaved() throws {
        let home = SampleApartment.make()
        let pose = try XCTUnwrap(WallTabletLayout.poses(for: home).first { $0.roomId == SampleApartment.kitchenID })
        XCTAssertNil(pose.viewpoint)
        let focus = WallTabletLayout.focusViewpoint(for: pose)
        XCTAssertEqual(focus.target.x, pose.bounds.center.x, accuracy: 1e-6)
        XCTAssertGreaterThan(focus.position.z, pose.bounds.center.z)
    }

    func testSamplePinsSitInTheirRoomsAfterKioskPlacement() {
        let home = SampleApartment.make()
        let poses = WallTabletLayout.poses(for: home)
        for pin in home.pins {
            let world = WallTabletLayout.displayPosition(of: pin, poses: poses)
            XCTAssertEqual(world.x, pin.position.x, accuracy: 1e-9)
            XCTAssertEqual(world.z, pin.position.z, accuracy: 1e-9)
        }
    }

    func testPillsSummariseLightsAndTemperature() {
        let home = SampleApartment.make()
        let snapshots = Dictionary(
            uniqueKeysWithValues: MockHomeStateProvider.sampleSeed.map { ($0.entityId, $0) }
        )
        let pills = RoomStatusSummary.pills(rooms: home.rooms, pins: home.pins, snapshots: snapshots)
        let kitchen = pills.first { $0.roomId == SampleApartment.kitchenID }
        let living = pills.first { $0.roomId == SampleApartment.livingRoomID }
        XCTAssertEqual(kitchen?.text, "1 light on")
        XCTAssertEqual(kitchen?.lightsOn, 1)
        XCTAssertEqual(living?.lightsOn, 0)
        XCTAssertEqual(living?.temperature, "21.5 °C")
        XCTAssertEqual(living?.text, "0 lights on · 21.5 °C")
        XCTAssertEqual(living?.hasLinkedPins, true)
    }

    func testPillFallsBackToTheRoomNameWhenNoPinsAreLinked() {
        let room = SampleApartment.make().rooms[0]
        let pin = DevicePin.placed(in: room.id, kind: .light, x: 1, z: 1)
        let pill = RoomStatusSummary.pill(room: room, pins: [pin], snapshots: [:])
        XCTAssertEqual(pill.text, "Kitchen")
        XCTAssertFalse(pill.hasLinkedPins)
    }

    func testRoomPanelListsTogglesThenReadOnlyClimate() {
        let home = SampleApartment.make()
        let snapshots = Dictionary(
            uniqueKeysWithValues: MockHomeStateProvider.sampleSeed.map { ($0.entityId, $0) }
        )
        let livingPins = home.pins(in: SampleApartment.livingRoomID)
        let items = RoomPanelModel.items(pins: livingPins, snapshots: snapshots)
        XCTAssertEqual(items.filter(\.isToggleable).map(\.name), ["Living room light", "Living room switch"])
        XCTAssertTrue(items.contains { $0.name == "Living room temperature" && !$0.isToggleable })
        let light = items.first { $0.name == "Living room light" }
        XCTAssertEqual(light?.showsBrightness, true)
        XCTAssertEqual(light?.isOn, false)
        let kitchenLight = RoomPanelModel.item(
            pin: home.pins(in: SampleApartment.kitchenID)[0],
            snapshot: snapshots["light.kitchen"]
        )
        XCTAssertEqual(kitchenLight.brightness ?? 0, 0.8, accuracy: 1e-9)
        XCTAssertEqual(kitchenLight.red ?? 0, 1, accuracy: 1e-9)
    }

    func testIdleStaysAwakeUntilTheIntervalThenDimsAndShifts() {
        let start = Date(timeIntervalSince1970: 1_000)
        let awake = KioskIdle.snapshot(now: start.addingTimeInterval(59), lastInteraction: start, idleInterval: 60)
        XCTAssertEqual(awake, .awake)
        let dimmed = KioskIdle.snapshot(now: start.addingTimeInterval(60), lastInteraction: start, idleInterval: 60)
        XCTAssertTrue(dimmed.dimmed)
        XCTAssertTrue(dimmed.renderingPaused)
        XCTAssertEqual(dimmed.overlayOpacity, KioskIdle.dimOverlayOpacity, accuracy: 1e-9)
        XCTAssertNotEqual(dimmed.shift, .zero)
        let later = KioskIdle.snapshot(now: start.addingTimeInterval(60 + 12), lastInteraction: start, idleInterval: 60)
        XCTAssertNotEqual(later.shift, dimmed.shift)
        let restored = KioskIdle.snapshot(now: start.addingTimeInterval(80), lastInteraction: start.addingTimeInterval(80), idleInterval: 60)
        XCTAssertEqual(restored, .awake)
        XCTAssertEqual(restored.shift, .zero)
    }

    func testIdleIntervalIsClampedAndDefaultIsOneMinute() {
        XCTAssertEqual(KioskIdle.defaultInterval, 60)
        XCTAssertEqual(KioskIdle.clampedInterval(5), 15)
        XCTAssertEqual(KioskIdle.clampedInterval(900), 600)
        XCTAssertTrue(KioskIdle.intervalChoices.contains(60))
    }

    func testReconnectBackoffDoublesAndCaps() {
        XCTAssertEqual(SocketReconnectMachine.delay(forAttempt: 1), 1)
        XCTAssertEqual(SocketReconnectMachine.delay(forAttempt: 2), 2)
        XCTAssertEqual(SocketReconnectMachine.delay(forAttempt: 3), 4)
        XCTAssertEqual(SocketReconnectMachine.delay(forAttempt: 4), 8)
        XCTAssertEqual(SocketReconnectMachine.delay(forAttempt: 5), 16)
        XCTAssertEqual(SocketReconnectMachine.delay(forAttempt: 6), 30)
        XCTAssertEqual(SocketReconnectMachine.delay(forAttempt: 12), 30)
    }

    func testReconnectMachineConnectsDropsAndResetsAfterSuccess() {
        var machine = SocketReconnectMachine()
        XCTAssertEqual(machine.phase, .idle)
        machine.start()
        XCTAssertEqual(machine.phase, .connecting)
        machine.markConnected()
        XCTAssertTrue(machine.isConnected)
        XCTAssertEqual(machine.failedAttempts, 0)

        let first = machine.markDropped()
        XCTAssertEqual(first, 1)
        XCTAssertEqual(machine.phase, .waiting(attempt: 1, delay: 1))
        machine.markRetryDue()
        XCTAssertEqual(machine.phase, .connecting)
        let second = machine.markDropped()
        XCTAssertEqual(second, 2)

        machine.markRetryDue()
        machine.markConnected()
        XCTAssertEqual(machine.failedAttempts, 0)
        XCTAssertEqual(machine.markDropped(), 1)
    }

    func testUnauthorizedStopsReconnects() {
        var machine = SocketReconnectMachine()
        machine.start()
        machine.markUnauthorized()
        XCTAssertTrue(machine.isStopped)
        XCTAssertEqual(machine.markDropped(), 0)
        machine.start()
        XCTAssertEqual(machine.phase, .stopped)
        machine.markConnected()
        XCTAssertEqual(machine.phase, .stopped)
    }

    func testConnectionStatusLabels() {
        XCTAssertEqual(KioskConnectionStatus.mock.label, "Sample")
        XCTAssertEqual(KioskConnectionStatus.live.label, "Live")
        XCTAssertEqual(KioskConnectionStatus.reconnecting.label, "Reconnecting")
        XCTAssertEqual(KioskConnectionStatus.polling.label, "Polling")
    }
}
