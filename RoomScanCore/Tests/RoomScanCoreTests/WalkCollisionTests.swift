import XCTest
@testable import RoomScanCore

final class WalkCollisionTests: XCTestCase {
    func testCircleFarFromWallIsUnchanged() {
        let solids = [southWall()]
        let start = WalkPoint(x: 2, z: 1.5)
        XCTAssertFalse(WalkCollision.hits(start, solids: solids))
        let moved = WalkCollision.moved(from: start, deltaX: 0.2, deltaZ: 0, solids: solids)
        XCTAssertEqual(moved.x, 2.2, accuracy: 1e-6)
        XCTAssertEqual(moved.z, 1.5, accuracy: 1e-6)
    }

    func testCircleIsPushedOutOfAWall() {
        let solids = [southWall()]
        let inside = WalkPoint(x: 2, z: 0)
        XCTAssertTrue(WalkCollision.hits(inside, solids: solids))
        let pushed = WalkCollision.separated(inside, solids: solids)
        XCTAssertFalse(WalkCollision.hits(pushed, solids: solids))
        XCTAssertGreaterThan(abs(pushed.z), 0.2)
    }

    func testWalkingIntoAWallStopsAndSlides() {
        let solids = [southWall()]
        let start = WalkPoint(x: 2, z: 0.4)
        let blocked = WalkCollision.moved(from: start, deltaX: 0, deltaZ: -0.5, solids: solids)
        XCTAssertFalse(WalkCollision.hits(blocked, solids: solids))
        XCTAssertGreaterThan(blocked.z, 0.2)
        XCTAssertLessThan(blocked.z, 0.4)

        let slide = WalkCollision.moved(from: start, deltaX: 0.4, deltaZ: -0.4, solids: solids)
        XCTAssertFalse(WalkCollision.hits(slide, solids: solids))
        XCTAssertGreaterThan(slide.x, start.x + 0.15)
        XCTAssertGreaterThan(slide.z, 0.2)
    }

    func testDoorGapLetsTheCircleThrough() {
        let wall = WallSegment(
            id: UUID(),
            start: Vec3(x: 0, y: 0, z: 0),
            end: Vec3(x: 4, y: 0, z: 0),
            height: 2.4,
            thickness: 0.12
        )
        let door = Opening(
            id: UUID(),
            kind: .door,
            center: Vec3(x: 2, y: 1.05, z: 0),
            width: 0.9,
            height: 2.1,
            yaw: 0
        )
        let solids = WalkCollision.solids(wall: wall, openings: [door])
        XCTAssertEqual(solids.count, 2)
        let start = WalkPoint(x: 2, z: 0.5)
        let through = WalkCollision.moved(from: start, deltaX: 0, deltaZ: -1.0, solids: solids)
        XCTAssertLessThan(through.z, 0)
        XCTAssertFalse(WalkCollision.hits(through, solids: solids))
    }

    func testWindowDoesNotCutAGap() {
        let wall = WallSegment(
            id: UUID(),
            start: Vec3(x: 0, y: 0, z: 0),
            end: Vec3(x: 4, y: 0, z: 0),
            height: 2.4,
            thickness: 0.12
        )
        let window = Opening(
            id: UUID(),
            kind: .window,
            center: Vec3(x: 2, y: 1.5, z: 0),
            width: 1.8,
            height: 1.3,
            yaw: 0
        )
        let solids = WalkCollision.solids(wall: wall, openings: [window])
        XCTAssertEqual(solids.count, 1)
        XCTAssertEqual(solids[0].length, 4, accuracy: 1e-6)
        let start = WalkPoint(x: 2, z: 0.5)
        let blocked = WalkCollision.moved(from: start, deltaX: 0, deltaZ: -1.0, solids: solids)
        XCTAssertGreaterThan(blocked.z, 0.2)
    }

    func testPlainOpeningIsPassable() {
        let wall = WallSegment(
            id: UUID(),
            start: Vec3(x: 0, y: 0, z: 0),
            end: Vec3(x: 4, y: 0, z: 0),
            height: 2.4,
            thickness: 0.12
        )
        let opening = Opening(
            id: UUID(),
            kind: .opening,
            center: Vec3(x: 2, y: 1.05, z: 0),
            width: 1.0,
            height: 2.1,
            yaw: 0
        )
        XCTAssertTrue(WalkCollision.isPassable(opening))
        let solids = WalkCollision.solids(wall: wall, openings: [opening])
        let through = WalkCollision.moved(
            from: WalkPoint(x: 2, z: 0.45),
            deltaX: 0,
            deltaZ: -0.9,
            solids: solids
        )
        XCTAssertLessThan(through.z, 0)
    }

    func testSampleApartmentDoorConnectsKitchenAndLivingRoom() {
        let home = SampleApartment.make()
        let world = WalkLayout.world(for: home)
        let solids = world.solids(on: 0)
        XCTAssertFalse(solids.isEmpty)
        let kitchen = WalkPoint(x: 1.8, z: 1.6)
        XCTAssertFalse(WalkCollision.hits(kitchen, solids: solids))
        var current = kitchen
        for _ in 0..<40 {
            current = WalkCollision.moved(from: current, deltaX: 0.08, deltaZ: 0, solids: solids)
        }
        XCTAssertGreaterThan(current.x, 3.7)
        XCTAssertFalse(WalkCollision.hits(current, solids: solids))
    }

    func testSampleApartmentWestWallAndWindowStaySolid() {
        let home = SampleApartment.make()
        let solids = WalkLayout.world(for: home).solids(on: 0)
        var west = WalkPoint(x: 0.5, z: 1.6)
        for _ in 0..<20 {
            west = WalkCollision.moved(from: west, deltaX: -0.08, deltaZ: 0, solids: solids)
        }
        XCTAssertGreaterThan(west.x, 0.15)

        var window = WalkPoint(x: 6.2, z: 0.5)
        for _ in 0..<20 {
            window = WalkCollision.moved(from: window, deltaX: 0, deltaZ: -0.08, solids: solids)
        }
        XCTAssertGreaterThan(window.z, 0.15)
    }

    func testWalkPathStopsAtAWall() {
        let solids = [southWall()]
        let path = WalkCollision.walkPath(
            from: WalkPoint(x: 2, z: 1.2),
            to: WalkPoint(x: 2, z: -1),
            solids: solids
        )
        XCTAssertGreaterThan(path.count, 1)
        let end = path.last!
        XCTAssertGreaterThan(end.z, 0.2)
        XCTAssertFalse(WalkCollision.hits(end, solids: solids))
    }

    func testDrawnPiecesLeaveADoorHoleAndALintel() {
        let wall = WallSegment(
            id: UUID(),
            start: Vec3(x: 0, y: 0, z: 0),
            end: Vec3(x: 4, y: 0, z: 0),
            height: 2.4,
            thickness: 0.12
        )
        let door = Opening(
            id: UUID(),
            kind: .door,
            center: Vec3(x: 2, y: 1.05, z: 0),
            width: 0.9,
            height: 2.1,
            yaw: 0
        )
        let pieces = WalkCollision.drawnPieces(wall: wall, openings: [door])
        XCTAssertEqual(pieces.filter { $0.kind == .solid }.count, 2)
        XCTAssertEqual(pieces.filter { $0.kind == .lintel }.count, 1)
        let lintel = pieces.first { $0.kind == .lintel }!
        XCTAssertEqual(lintel.baseY, 2.1, accuracy: 1e-6)
        XCTAssertEqual(lintel.height, 0.3, accuracy: 1e-6)
    }

    func testPitchAndEyeHeightClamp() {
        XCTAssertEqual(WalkCollision.clampPitch(3), WalkCollision.maxPitch, accuracy: 1e-9)
        XCTAssertEqual(WalkCollision.clampPitch(-3), WalkCollision.minPitch, accuracy: 1e-9)
        XCTAssertEqual(WalkCollision.clampEyeHeight(0.4), WalkCollision.minEyeHeight, accuracy: 1e-9)
        XCTAssertEqual(WalkCollision.clampEyeHeight(3), WalkCollision.maxEyeHeight, accuracy: 1e-9)
    }

    private func southWall() -> WalkSolid {
        WalkSolid(
            start: WalkPoint(x: 0, z: 0),
            end: WalkPoint(x: 4, z: 0),
            thickness: 0.12
        )
    }
}
