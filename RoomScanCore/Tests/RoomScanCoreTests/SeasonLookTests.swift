import XCTest
@testable import RoomScanCore

final class SeasonLookTests: XCTestCase {
    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)!
    }

    func testNorthernWinterAndSouthernSummerShareDecember() {
        let december = date("2026-12-25T12:00:00Z")
        XCTAssertEqual(SeasonMath.season(on: december, latitude: 59, calendar: utc), .winter)
        XCTAssertEqual(SeasonMath.season(on: december, latitude: -33, calendar: utc), .summer)
        XCTAssertEqual(SeasonMath.season(on: date("2026-04-10T12:00:00Z"), latitude: 40, calendar: utc), .spring)
        XCTAssertEqual(SeasonMath.season(on: date("2026-07-10T12:00:00Z"), latitude: 40, calendar: utc), .summer)
        XCTAssertEqual(SeasonMath.season(on: date("2026-10-10T12:00:00Z"), latitude: 40, calendar: utc), .autumn)
        XCTAssertEqual(SeasonMath.season(on: date("2026-10-10T12:00:00Z"), latitude: -40, calendar: utc), .spring)
    }

    func testForcedSeasonIgnoresTheDate() {
        let december = date("2026-12-25T12:00:00Z")
        XCTAssertEqual(
            SeasonMath.resolvedSeason(on: december, latitude: 59, choice: .summer, calendar: utc),
            .summer
        )
        XCTAssertEqual(
            SeasonMath.resolvedSeason(on: december, latitude: 59, choice: .automatic, calendar: utc),
            .winter
        )
    }

    func testSnowCoverNeedsSnowAndColdThenLingers() {
        XCTAssertFalse(SeasonMath.snowIsFalling(condition: "snowy", temperatureC: 3))
        XCTAssertTrue(SeasonMath.snowIsFalling(condition: "snowy", temperatureC: 0.4))
        XCTAssertFalse(SeasonMath.snowIsFalling(condition: "rainy", temperatureC: -2))
        XCTAssertEqual(SeasonMath.temperatureCelsius(32, unit: "°F") ?? 99, 0, accuracy: 0.01)

        var memory = SnowCoverMemory.empty
        let start = Date(timeIntervalSince1970: 1_000)
        let linger = SeasonMath.clampedLinger(60)
        XCTAssertEqual(linger, 5 * 60, accuracy: 0.001)
        var cover: Double
        (memory, cover) = SeasonMath.observeSnow(
            memory: memory,
            condition: "snowy",
            temperatureC: -1,
            now: start,
            linger: linger,
            connected: true
        )
        XCTAssertEqual(cover, 1, accuracy: 0.001)

        (memory, cover) = SeasonMath.observeSnow(
            memory: memory,
            condition: "cloudy",
            temperatureC: -1,
            now: start.addingTimeInterval(linger / 2),
            linger: linger,
            connected: true
        )
        XCTAssertEqual(cover, 0.5, accuracy: 0.02)

        (memory, cover) = SeasonMath.observeSnow(
            memory: memory,
            condition: "cloudy",
            temperatureC: 4,
            now: start.addingTimeInterval(linger + 1),
            linger: linger,
            connected: true
        )
        XCTAssertEqual(cover, 0, accuracy: 0.001)
    }

    func testStandaloneSnowDoesNotStartWithoutAConnection() {
        let (_, cover) = SeasonMath.observeSnow(
            memory: .empty,
            condition: "snowy",
            temperatureC: -4,
            now: Date(),
            linger: SeasonMath.defaultLinger,
            connected: false
        )
        XCTAssertEqual(cover, 0, accuracy: 0.001)
    }

    func testSeasonLookShiftsLawnColourAndWinterIsCooler() {
        let summer = SeasonMath.look(season: .summer, snowCover: 0, paused: false)
        let winter = SeasonMath.look(season: .winter, snowCover: 0, paused: false)
        XCTAssertGreaterThan(summer.vegetationGreen, winter.vegetationGreen)
        XCTAssertLessThan(winter.warmth, summer.warmth)
        let snowy = SeasonMath.look(season: .winter, snowCover: 1, paused: true)
        XCTAssertGreaterThan(snowy.groundRed, winter.groundRed)
        XCTAssertEqual(snowy.snowCover, 1, accuracy: 0.001)
        XCTAssertTrue(snowy.paused)

        let tint = DaylightTint.studio
        let warmed = SeasonMath.warmed(tint, look: summer)
        XCTAssertGreaterThan(warmed.red, tint.red - 0.001)
        XCTAssertLessThan(warmed.blue, tint.blue + 0.001)
    }

    func testMeshSubsetKeepsVegetationFaces() {
        let mesh = SiteMesh(
            vertices: [
                Vec3(x: 0, y: 0, z: 0),
                Vec3(x: 1, y: 0, z: 0),
                Vec3(x: 0, y: 0, z: 1),
                Vec3(x: 0, y: 1, z: 0)
            ],
            faces: [
                SiteMeshFace(a: 0, b: 1, c: 2, classification: .floor),
                SiteMeshFace(a: 0, b: 2, c: 3, classification: .vegetation)
            ]
        )
        let vegetation = mesh.faces(classifiedAs: [.vegetation])
        XCTAssertEqual(vegetation.faces.count, 1)
        XCTAssertEqual(vegetation.faces[0].classification, .vegetation)
        XCTAssertEqual(mesh.faces(classifiedAs: [.floor]).faces.count, 1)
    }
}
