import XCTest
@testable import RoomScanCore

final class WalkPathTests: XCTestCase {
    func testSampleInterpolatesBetweenRecordedPoses() throws {
        let samples = [
            WalkPathSample(time: 0, x: 0, y: 1.6, z: 0, yaw: 0, pitch: 0),
            WalkPathSample(time: 2, x: 2, y: 1.6, z: 4, yaw: .pi / 2, pitch: 0.2)
        ]
        let mid = try XCTUnwrap(WalkPathMath.sample(samples, at: 1))
        XCTAssertEqual(mid.x, 1, accuracy: 1e-9)
        XCTAssertEqual(mid.z, 2, accuracy: 1e-9)
        XCTAssertEqual(mid.yaw, .pi / 4, accuracy: 1e-9)
        XCTAssertEqual(mid.pitch, 0.1, accuracy: 1e-9)
        XCTAssertEqual(WalkPathMath.duration(of: samples), 2, accuracy: 1e-9)
    }

    func testSampleClampsToTheEndsAndTakesTheShortYawTurn() throws {
        let samples = [
            WalkPathSample(time: 1, x: 0, y: 1.6, z: 0, yaw: 3.0, pitch: 0),
            WalkPathSample(time: 3, x: 1, y: 1.6, z: 0, yaw: -3.0, pitch: 0)
        ]
        let before = try XCTUnwrap(WalkPathMath.sample(samples, at: 0))
        XCTAssertEqual(before.time, 1, accuracy: 1e-9)
        let after = try XCTUnwrap(WalkPathMath.sample(samples, at: 9))
        XCTAssertEqual(after.x, 1, accuracy: 1e-9)
        let mid = try XCTUnwrap(WalkPathMath.sample(samples, at: 2))
        XCTAssertGreaterThan(abs(mid.yaw), 3.0)
    }

    func testEmptyPathHasNoSample() {
        XCTAssertNil(WalkPathMath.sample([], at: 0))
        XCTAssertEqual(WalkPathMath.duration(of: []), 0, accuracy: 1e-9)
    }
}
