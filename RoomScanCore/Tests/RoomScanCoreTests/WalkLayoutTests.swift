import XCTest
@testable import RoomScanCore

final class WalkLayoutTests: XCTestCase {
    func testStartInTheEnteredRoomLooksIntoIt() throws {
        let home = SampleApartment.make()
        let pose = WalkLayout.startPose(in: home, roomID: SampleApartment.kitchenID)
        XCTAssertEqual(pose.storey, 0)
        XCTAssertEqual(pose.eyeHeight, WalkCollision.defaultEyeHeight, accuracy: 1e-9)
        XCTAssertGreaterThan(pose.x, 0.3)
        XCTAssertLessThan(pose.x, 3.4)
        XCTAssertGreaterThan(pose.z, 0.3)
        XCTAssertLessThan(pose.z, 2.9)
        let world = WalkLayout.world(for: home)
        XCTAssertFalse(WalkCollision.hits(pose.point, solids: world.solids(on: 0)))
        let room = try XCTUnwrap(WalkLayout.room(containing: pose, in: world))
        XCTAssertEqual(room.roomId, SampleApartment.kitchenID)
        XCTAssertEqual(pose.position.y, WalkCollision.defaultEyeHeight, accuracy: 1e-9)
    }

    func testStartWithoutARoomUsesTheLargestRoom() throws {
        let home = SampleApartment.make()
        let world = WalkLayout.world(for: home)
        let largest = try XCTUnwrap(WalkLayout.largestRoom(in: world))
        XCTAssertEqual(largest.roomId, SampleApartment.livingRoomID)
        let pose = WalkLayout.startPose(in: home)
        let room = try XCTUnwrap(WalkLayout.room(containing: pose, in: world))
        XCTAssertEqual(room.roomId, SampleApartment.livingRoomID)
    }

    func testFloorSwitchKeepsXYAndChangesStoreyHeight() throws {
        var home = SampleApartment.make()
        home.rooms[0].floor = 0
        home.rooms[1].floor = 1
        let world = WalkLayout.world(for: home)
        XCTAssertEqual(world.storeys, [0, 1])
        let start = WalkLayout.startPose(in: home, roomID: SampleApartment.kitchenID, eyeHeight: 1.7)
        XCTAssertEqual(start.storey, 0)
        let upstairs = WalkLayout.switched(start, to: 1, world: world)
        XCTAssertEqual(upstairs.storey, 1)
        XCTAssertEqual(upstairs.x, start.x, accuracy: 0.05)
        XCTAssertEqual(upstairs.z, start.z, accuracy: 0.05)
        XCTAssertEqual(upstairs.position.y, FloorStack.storyHeight + 1.7, accuracy: 1e-9)
        XCTAssertFalse(WalkCollision.hits(upstairs.point, solids: world.solids(on: 1)))
    }

    func testUnassignedRoomsWalkOnTheGroundStorey() {
        var home = SampleApartment.make()
        home.rooms[0].floor = nil
        home.rooms[1].floor = nil
        let world = WalkLayout.world(for: home)
        XCTAssertEqual(world.storeys, [0])
        XCTAssertFalse(world.solids(on: 0).isEmpty)
    }

    func testLookTargetFollowsYawAndClampedPitch() {
        var pose = WalkPose(x: 1, z: 2, storey: 0, yaw: 0, pitch: 0, eyeHeight: 1.6)
        let ahead = pose.lookTarget
        XCTAssertEqual(ahead.x, 1, accuracy: 1e-6)
        XCTAssertGreaterThan(ahead.z, 2)
        pose.pitch = 4
        XCTAssertEqual(pose.pitch, WalkCollision.maxPitch, accuracy: 1e-9)
        pose.yaw = .pi / 2
        pose.pitch = 0
        let east = pose.lookTarget
        XCTAssertGreaterThan(east.x, 1)
        XCTAssertEqual(east.z, 2, accuracy: 1e-6)
    }
}
