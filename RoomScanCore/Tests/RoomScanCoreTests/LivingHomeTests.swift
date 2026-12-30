import XCTest
@testable import RoomScanCore

final class LivingHomeTests: XCTestCase {
    func testKelvinAndBrightnessBecomeASceneLight() {
        let snapshot = EntitySnapshot(
            entityId: "light.kitchen",
            state: "on",
            domain: "light",
            brightness: 0.5,
            colorTempKelvin: 2700
        )
        let pin = DevicePin(
            id: UUID(),
            roomId: nil,
            name: "Kitchen",
            kind: .light,
            entityId: "light.kitchen",
            position: Vec3(x: 1, y: 2.35, z: 1)
        )
        let sample = SceneLightMapping.sample(from: snapshot, pin: pin, daylightKey: 0.2)
        XCTAssertEqual(sample?.isOn, true)
        XCTAssertEqual(sample?.brightness ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertEqual(sample?.kelvin ?? -1, 2700, accuracy: 0.1)
        XCTAssertEqual(sample?.shape, .spot)
        XCTAssertGreaterThan(sample?.intensity ?? 0, 400)
        XCTAssertGreaterThan(sample?.red ?? 0, sample?.blue ?? 1)
    }

    func testOffLightHasZeroIntensityAndLowPinsStayPointLights() {
        let snapshot = EntitySnapshot(entityId: "light.lamp", state: "off", domain: "light")
        let pin = DevicePin(
            id: UUID(),
            roomId: nil,
            name: "Lamp",
            kind: .light,
            entityId: "light.lamp",
            position: Vec3(x: 0, y: 1.1, z: 0)
        )
        let sample = SceneLightMapping.sample(from: snapshot, pin: pin)
        XCTAssertEqual(sample?.isOn, false)
        XCTAssertEqual(sample?.intensity ?? -1, 0, accuracy: 0.0001)
        XCTAssertEqual(sample?.shape, .point)
    }

    func testLightCapKeepsTheBrightestAndWarmsAmbientWhenSeveralAreOn() {
        let samples = (0..<10).map { index in
            SceneLightSample(
                entityId: "light.n\(index)",
                isOn: true,
                brightness: Double(index) / 10,
                kelvin: 2700,
                red: 1,
                green: 0.8,
                blue: 0.5,
                intensity: 500,
                shape: .point,
                attenuationEnd: 4
            )
        }
        let allocated = SceneLightMapping.allocate(samples, cap: 8)
        XCTAssertEqual(allocated.lit.count, 8)
        XCTAssertEqual(allocated.glowOnly.count, 2)
        XCTAssertEqual(allocated.lit.first?.entityId, "light.n9")
        XCTAssertGreaterThan(allocated.ambient.intensity, 0)
        XCTAssertEqual(SceneLightMapping.ambientWarmShift(onCount: 2).intensity, 0)
    }

    func testCoverPositionMapsToOpenFractionAndProxyPose() {
        let half = EntitySnapshot(
            entityId: "cover.kitchen_window",
            state: "open",
            domain: "cover",
            coverPosition: 62,
            deviceClass: "window"
        )
        XCTAssertEqual(CoverMotion.openFraction(snapshot: half) ?? -1, 0.62, accuracy: 0.0001)
        let pose = CoverMotion.pose(kind: .hinged, openFraction: 0.62, size: OpeningProxySize(width: 1.1, height: 1.2, depth: 0.05))
        XCTAssertEqual(pose.hingeRadians, CoverMotion.hingeOpenRadians * 0.62, accuracy: 0.0001)

        let closed = EntitySnapshot(entityId: "cover.blind", state: "closed", domain: "cover")
        XCTAssertEqual(CoverMotion.coverFraction(closed) ?? -1, 0, accuracy: 0.0001)

        let door = EntitySnapshot(
            entityId: "binary_sensor.front_door",
            state: "on",
            domain: "binary_sensor",
            deviceClass: "door"
        )
        XCTAssertEqual(CoverMotion.openFraction(snapshot: door) ?? -1, 1, accuracy: 0.0001)

        let rolling = CoverMotion.pose(kind: .rolling, openFraction: 0.62)
        XCTAssertEqual(rolling.remainingHeight, 0.38, accuracy: 0.0001)
        let sliding = CoverMotion.pose(kind: .sliding, openFraction: 0.5, size: OpeningProxySize(width: 2, height: 1.4, depth: 0.08))
        XCTAssertEqual(sliding.slideMeters, 1, accuracy: 0.0001)
    }

    func testInferredProxyFollowsThePinName() {
        let pin = DevicePin(
            id: UUID(),
            roomId: nil,
            name: "Driveway gate",
            kind: .cover,
            entityId: "cover.driveway_gate",
            position: Vec3(x: 0, y: 1, z: 0)
        )
        XCTAssertEqual(CoverMotion.inferredKind(pin: pin, snapshot: nil), .sliding)
        var stored = pin
        stored.proxyKind = .slats
        XCTAssertEqual(CoverMotion.inferredKind(pin: stored, snapshot: nil), .slats)
    }

    func testSuggestionRulesFireForClimateOpeningGateAndEmptyRoom() {
        let home = SampleApartment.make()
        var snapshots: [String: EntitySnapshot] = [:]
        for item in MockHomeStateProvider.sampleSeed {
            snapshots[item.entityId] = item
        }
        let cards = SuggestionEngine.suggestions(
            pins: home.pins,
            rooms: home.rooms,
            snapshots: snapshots,
            now: Date()
        )
        XCTAssertTrue(cards.contains { $0.actionTitle == "Turn off heating" })
        XCTAssertTrue(cards.contains { $0.actionTitle == "Close" && $0.requiresHold })
        XCTAssertTrue(cards.contains { $0.actionTitle == "Turn off" && $0.title.contains("Kitchen") })

        var quiet = SuggestionRuleSettings.default
        quiet.climateWithOpening = false
        quiet.gateOpenEnabled = false
        quiet.emptyRoomLightsEnabled = false
        XCTAssertTrue(SuggestionEngine.suggestions(pins: home.pins, rooms: home.rooms, snapshots: snapshots, settings: quiet).isEmpty)
    }

    func testDecodingReadsCoverPositionKelvinAndLastChanged() throws {
        let data = Data(#"""
        {"entity_id":"cover.kitchen_window","state":"open","last_changed":"2026-12-30T12:00:00Z","attributes":{"current_position":62,"device_class":"window","friendly_name":"Kitchen window"}}
        """#.utf8)
        let record = try XCTUnwrap(try HomeAssistantDecoding.records(from: data).first)
        XCTAssertEqual(record.coverPosition ?? -1, 62, accuracy: 0.001)
        XCTAssertEqual(record.deviceClass, "window")
        XCTAssertNotNil(record.lastChanged)

        let light = Data(#"""
        {"entity_id":"light.kitchen","state":"on","attributes":{"brightness":128,"color_temp_kelvin":2700}}
        """#.utf8)
        let lamp = try XCTUnwrap(try HomeAssistantDecoding.records(from: light).first)
        XCTAssertEqual(lamp.colorTempKelvin ?? -1, 2700, accuracy: 0.1)
        XCTAssertEqual(lamp.snapshot.colorTempKelvin ?? -1, 2700, accuracy: 0.1)
    }

    func testMockCloseAndAllOffStayLocal() async throws {
        let provider = MockHomeStateProvider()
        try await provider.callService(domain: "cover", service: "close_cover", entityIds: ["cover.kitchen_window"], data: [:])
        let window = try await provider.snapshot(for: "cover.kitchen_window")
        XCTAssertEqual(window.coverPosition ?? -1, 0, accuracy: 0.001)
        try await provider.callService(domain: "light", service: "turn_off", entityIds: ["light.kitchen"], data: [:])
        let light = try await provider.snapshot(for: "light.kitchen")
        XCTAssertEqual(light.state, "off")
        try await provider.callService(domain: "climate", service: "turn_off", entityIds: ["climate.living_room"], data: [:])
        let climate = try await provider.snapshot(for: "climate.living_room")
        XCTAssertEqual(climate.state, "off")
    }

    func testBookmarkAndProxyRoundTripOnTheHome() throws {
        var home = SampleApartment.make()
        home.upsertBookmark(CameraBookmark(name: "Kitchen", viewpoint: CameraViewpoint.framed(on: home.rooms[0].floorPlan)))
        home.upsertShortcut(SceneShortcut(name: "Movie", entityId: "scene.movie"))
        let decoded = try HomeLayoutDocument.decode(try HomeLayoutDocument(home: home).encode())
        XCTAssertEqual(decoded.home.placedCameraBookmarks.map(\.name), ["Kitchen"])
        XCTAssertEqual(decoded.home.placedSceneShortcuts.map(\.entityId), ["scene.movie"])
        XCTAssertEqual(decoded.home.pins.first { $0.entityId == "cover.kitchen_window" }?.proxyKind, .hinged)
    }
}
