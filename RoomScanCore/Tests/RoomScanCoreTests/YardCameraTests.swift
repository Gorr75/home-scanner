import XCTest
@testable import RoomScanCore

final class YardCameraTests: XCTestCase {
    func testConeContainsAPointAheadAndRejectsAPointBehind() {
        let camera = YardCameraPin(
            position: Vec3(x: 0, y: 2.4, z: 0),
            heading: 0,
            fieldOfView: 80,
            range: 10
        )
        XCTAssertTrue(YardCameraCone.contains(Vec3(x: 0, y: 0, z: 6), camera: camera))
        XCTAssertFalse(YardCameraCone.contains(Vec3(x: 0, y: 0, z: -4), camera: camera))
        XCTAssertFalse(YardCameraCone.contains(Vec3(x: 0, y: 0, z: 14), camera: camera))
        XCTAssertTrue(YardCameraCone.contains(YardCameraCone.markerAnchor(camera: camera, kind: .person), camera: camera))
        XCTAssertTrue(YardCameraCone.contains(YardCameraCone.markerAnchor(camera: camera, kind: .vehicle), camera: camera))
        XCTAssertTrue(YardCameraCone.contains(YardCameraCone.markerAnchor(camera: camera, kind: .animal), camera: camera))
    }

    func testDriftStaysInsideTheCone() {
        let camera = YardCameraPin(position: Vec3(x: 2, y: 2.4, z: 3), heading: 0.4, fieldOfView: 70, range: 12)
        for step in 0..<20 {
            let point = YardCameraCone.driftedPosition(camera: camera, kind: .person, at: Double(step) * 0.7)
            XCTAssertTrue(YardCameraCone.contains(point, camera: camera), "drift left the cone at \(step)")
        }
    }

    func testHandlesSitOnTheCone() {
        let camera = YardCameraPin(position: Vec3(x: 0, y: 2.4, z: 0), heading: 0, fieldOfView: 90, range: 10)
        let range = YardCameraCone.rangeHandle(camera: camera)
        XCTAssertEqual(range.z, 10, accuracy: 0.05)
        XCTAssertEqual(YardCameraCone.range(from: camera, to: range), 10, accuracy: 0.05)
        let heading = YardCameraCone.heading(from: camera, toward: Vec3(x: 4, y: 0, z: 0))
        XCTAssertEqual(heading, .pi / 2, accuracy: 0.02)
        let fov = YardCameraCone.fieldOfView(from: camera, to: YardCameraCone.fieldOfViewHandle(camera: camera, side: 1))
        XCTAssertEqual(fov, 90, accuracy: 1)
    }

    func testSuggestionsMatchUniFiProtectPrefixes() {
        let catalog = [
            HAEntityRecord(entityId: "camera.front_door", state: "idle", domain: "camera", friendlyName: "Front Door"),
            HAEntityRecord(entityId: "binary_sensor.front_door_person_detected", state: "off", domain: "binary_sensor"),
            HAEntityRecord(entityId: "binary_sensor.front_door_vehicle_detected", state: "off", domain: "binary_sensor"),
            HAEntityRecord(entityId: "binary_sensor.front_door_animal_detected", state: "off", domain: "binary_sensor"),
            HAEntityRecord(entityId: "binary_sensor.front_door_motion", state: "off", domain: "binary_sensor"),
            HAEntityRecord(entityId: "event.front_door_person", state: "unknown", domain: "event"),
            HAEntityRecord(entityId: "binary_sensor.driveway_person_detected", state: "off", domain: "binary_sensor")
        ]
        let suggestion = YardCameraSuggest.suggestions(
            cameraEntityId: "camera.front_door",
            name: "Front door",
            catalog: catalog
        )
        XCTAssertEqual(suggestion.personEntityId, "binary_sensor.front_door_person_detected")
        XCTAssertEqual(suggestion.vehicleEntityId, "binary_sensor.front_door_vehicle_detected")
        XCTAssertEqual(suggestion.animalEntityId, "binary_sensor.front_door_animal_detected")
        XCTAssertEqual(suggestion.motionEntityId, "binary_sensor.front_door_motion")
        XCTAssertEqual(suggestion.eventEntityId, "event.front_door_person")
        XCTAssertEqual(YardCameraSuggest.prefix(from: "camera.front_door"), "front_door")
    }

    func testPersonDetectionShowsOneMarkerThenFades() {
        let camera = YardCameraPin(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000041")!,
            name: "Porch",
            position: Vec3(x: 0, y: 2.4, z: 0),
            cameraEntityId: "camera.porch",
            personEntityId: "binary_sensor.porch_person_detected"
        )
        var memory = YardDetectionMemory.empty
        let start = Date(timeIntervalSince1970: 8_000)
        let off = EntitySnapshot(entityId: "binary_sensor.porch_person_detected", state: "off", domain: "binary_sensor")
        let on = EntitySnapshot(entityId: "binary_sensor.porch_person_detected", state: "on", domain: "binary_sensor")

        var markers: [YardDetectionMarker]
        (memory, markers) = YardDetection.observe(
            memory: memory,
            cameras: [camera],
            snapshots: [off.entityId: off],
            now: start,
            paused: false
        )
        XCTAssertTrue(markers.isEmpty)

        (memory, markers) = YardDetection.observe(
            memory: memory,
            cameras: [camera],
            snapshots: [on.entityId: on],
            now: start.addingTimeInterval(1),
            paused: false
        )
        XCTAssertEqual(markers.count, 1)
        XCTAssertEqual(markers[0].kind, .person)
        XCTAssertEqual(markers[0].opacity, 1, accuracy: 0.001)
        XCTAssertTrue(YardCameraCone.contains(markers[0].position, camera: camera))

        (memory, markers) = YardDetection.observe(
            memory: memory,
            cameras: [camera],
            snapshots: [off.entityId: off],
            now: start.addingTimeInterval(2),
            paused: true
        )
        XCTAssertEqual(markers.count, 1)
        XCTAssertGreaterThan(markers[0].opacity, 0.5)

        (memory, markers) = YardDetection.observe(
            memory: memory,
            cameras: [camera],
            snapshots: [off.entityId: off],
            now: start.addingTimeInterval(2 + YardDetection.fadeDuration + 0.1),
            paused: true
        )
        XCTAssertTrue(markers.isEmpty)
    }

    func testOneMarkerPerCameraPerClass() {
        let camera = YardCameraPin(
            position: Vec3(x: 0, y: 2.4, z: 0),
            personEntityId: "binary_sensor.yard_person_detected",
            vehicleEntityId: "binary_sensor.yard_vehicle_detected"
        )
        let snapshots = [
            "binary_sensor.yard_person_detected": EntitySnapshot(
                entityId: "binary_sensor.yard_person_detected",
                state: "on",
                domain: "binary_sensor"
            ),
            "binary_sensor.yard_vehicle_detected": EntitySnapshot(
                entityId: "binary_sensor.yard_vehicle_detected",
                state: "on",
                domain: "binary_sensor"
            )
        ]
        let (_, markers) = YardDetection.observe(
            memory: .empty,
            cameras: [camera],
            snapshots: snapshots,
            now: Date(timeIntervalSince1970: 10),
            paused: true
        )
        XCTAssertEqual(Set(markers.map(\.kind)), Set([.person, .vehicle]))
        XCTAssertEqual(markers.count, 2)
    }

    func testDemoSnapshotsCycleClassesAndStayOffWithoutCameras() {
        XCTAssertTrue(YardDetection.demoSnapshots(cameras: [], now: Date()).isEmpty)
        let camera = YardCameraPin(position: Vec3(x: 1, y: 2.4, z: 1))
        let demoCameras = YardDetection.camerasForDemo([camera])
        let early = YardDetection.demoSnapshots(cameras: demoCameras, now: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(early[demoCameras[0].personEntityId!]?.state, "on")
        let later = YardDetection.demoSnapshots(cameras: demoCameras, now: Date(timeIntervalSince1970: 10))
        XCTAssertEqual(later[demoCameras[0].vehicleEntityId!]?.state, "on")
        XCTAssertEqual(later[demoCameras[0].personEntityId!]?.state, "off")
    }

    func testHomeJSONOmitsYardCamerasUntilOneExists() throws {
        let bare = try HomeLayoutDocument(home: SampleApartment.make()).encode()
        let bareText = try XCTUnwrap(String(data: bare, encoding: .utf8))
        XCTAssertFalse(bareText.contains("yard_cameras"))
        var home = SampleApartment.make()
        home.upsertYardCamera(YardCameraPin(
            name: "Porch",
            position: Vec3(x: 3, y: 2.4, z: -2),
            heading: 0.2,
            cameraEntityId: "camera.porch",
            personEntityId: "binary_sensor.porch_person_detected"
        ))
        let encoded = try HomeLayoutDocument(home: home).encode()
        let decoded = try HomeLayoutDocument.decode(encoded).home
        XCTAssertEqual(decoded.placedYardCameras.count, 1)
        XCTAssertEqual(decoded.placedYardCameras[0].cameraEntityId, "camera.porch")
        XCTAssertEqual(try HomeLayoutDocument.decode(encoded).version, 1)
    }
}
