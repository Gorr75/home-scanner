import XCTest
@testable import RoomScanCore

final class PointCloudTests: XCTestCase {
    func testVoxelKeepsTheFirstSampleAndDropsItsNeighbour() {
        let first = ColoredPoint(position: Vec3(x: 0, y: 1, z: 0), color: PointColor(red: 10, green: 0, blue: 0))
        let neighbour = ColoredPoint(position: Vec3(x: 0.005, y: 1.004, z: 0.003), color: PointColor(red: 0, green: 200, blue: 0))
        let apart = ColoredPoint(position: Vec3(x: 0.05, y: 1, z: 0), color: PointColor(red: 0, green: 0, blue: 30))
        let cloud = PointCloudSampling.downsample(
            [first, neighbour, apart],
            budget: PointCloudBudget(voxelSize: 0.02, maxPoints: 100)
        )
        XCTAssertEqual(cloud.points.count, 2)
        XCTAssertEqual(cloud.points[0].color.red, 10)
        XCTAssertEqual(cloud.points[1].color.blue, 30)
    }

    func testCapStopsOnceTheGridCannotCoarsenFurther() {
        let points = (0..<30).map { index in
            ColoredPoint(
                position: Vec3(x: Double(index), y: 0, z: 0),
                color: PointColor(red: UInt8(index), green: 0, blue: 0)
            )
        }
        var accumulator = PointCloudAccumulator(budget: PointCloudBudget(voxelSize: 0.02, maxPoints: 4))
        accumulator.insert(points)
        accumulator.insert(points)
        XCTAssertEqual(accumulator.count, 4)
        XCTAssertEqual(accumulator.cloud().points.map(\.color.red), [0, 1, 2, 3])
        XCTAssertGreaterThan(accumulator.voxelSize, 0.02)
    }

    func testNonFiniteSamplesAreDropped() {
        let cloud = PointCloudSampling.downsample([
            ColoredPoint(position: Vec3(x: .nan, y: 0, z: 0), color: .neutral),
            ColoredPoint(position: Vec3(x: 1, y: 2, z: 3), color: PointColor(red: 1, green: 2, blue: 3))
        ])
        XCTAssertEqual(cloud.points.count, 1)
        XCTAssertEqual(cloud.points[0].position, Vec3(x: 1, y: 2, z: 3))
    }

    func testBinaryPLYRoundTripPreservesPositionAndColour() throws {
        let cloud = ColoredPointCloud(points: [
            ColoredPoint(position: Vec3(x: 1.5, y: -2, z: 0.25), color: PointColor(red: 10, green: 20, blue: 30)),
            ColoredPoint(position: Vec3(x: 0, y: 0, z: 0), color: PointColor(red: 255, green: 128, blue: 0))
        ])
        let data = PointCloudPLY.encode(cloud, format: .binaryLittleEndian)
        let text = String(decoding: data.prefix(64), as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("ply\nformat binary_little_endian 1.0\n"))
        let decoded = try PointCloudPLY.decode(data)
        XCTAssertEqual(decoded.points.count, 2)
        XCTAssertEqual(decoded.points[0].color, cloud.points[0].color)
        XCTAssertEqual(decoded.points[1].position.y, 0, accuracy: 1e-5)
        XCTAssertEqual(decoded.points[0].position.x, 1.5, accuracy: 1e-5)
        XCTAssertEqual(decoded.points[0].position.z, 0.25, accuracy: 1e-5)
    }

    func testASCIIRoundTripAndReorderedProperties() throws {
        let cloud = ColoredPointCloud(points: [
            ColoredPoint(position: Vec3(x: -1.25, y: 2.5, z: 3), color: PointColor(red: 4, green: 5, blue: 6))
        ])
        let decoded = try PointCloudPLY.decode(PointCloudPLY.encode(cloud, format: .ascii))
        XCTAssertEqual(decoded.points.count, 1)
        XCTAssertEqual(decoded.points[0].color, PointColor(red: 4, green: 5, blue: 6))
        XCTAssertEqual(decoded.points[0].position.x, -1.25, accuracy: 1e-5)

        let reordered = """
        ply
        format ascii 1.0
        element vertex 1
        property float z
        property uchar blue
        property float y
        property uchar red
        property float x
        property uchar green
        end_header
        3.5 6 2.5 4 -1.25 5
        """
        let swapped = try PointCloudPLY.decode(Data(reordered.utf8))
        XCTAssertEqual(swapped.points[0].position.x, -1.25, accuracy: 1e-6)
        XCTAssertEqual(swapped.points[0].position.y, 2.5, accuracy: 1e-6)
        XCTAssertEqual(swapped.points[0].position.z, 3.5, accuracy: 1e-6)
        XCTAssertEqual(swapped.points[0].color, PointColor(red: 4, green: 5, blue: 6))
    }

    func testEmptyCloudAndRejectedBytes() throws {
        let empty = try PointCloudPLY.decode(PointCloudPLY.encode(.empty, format: .ascii))
        XCTAssertTrue(empty.isEmpty)
        XCTAssertThrowsError(try PointCloudPLY.decode(Data("not a cloud".utf8))) { error in
            XCTAssertEqual(error as? PointCloudPLYError, .missingHeader)
        }
        let missing = """
        ply
        format ascii 1.0
        element vertex 1
        property float x
        property float y
        end_header
        1 2
        """
        XCTAssertThrowsError(try PointCloudPLY.decode(Data(missing.utf8))) { error in
            XCTAssertEqual(error as? PointCloudPLYError, .missingPosition)
        }
        var truncated = PointCloudPLY.encode(
            ColoredPointCloud(points: [ColoredPoint(position: .zero, color: .neutral)]),
            format: .binaryLittleEndian
        )
        truncated.removeLast(4)
        XCTAssertThrowsError(try PointCloudPLY.decode(truncated)) { error in
            XCTAssertEqual(error as? PointCloudPLYError, .truncated)
        }
    }

    func testVideoRangeNeutralBecomesWhiteAndBlack() {
        let white = CameraColor.rgb(y: 235, cb: 128, cr: 128, range: .video)
        XCTAssertEqual(white, PointColor(red: 255, green: 255, blue: 255))
        let black = CameraColor.rgb(y: 16, cb: 128, cr: 128, range: .video)
        XCTAssertEqual(black, PointColor(red: 0, green: 0, blue: 0))
        let full = CameraColor.rgb(y: 255, cb: 128, cr: 128, range: .full)
        XCTAssertEqual(full.red, 255)
        XCTAssertEqual(full.blue, 255)
    }

    func testDepthPixelUnprojectsThroughTheCamera() throws {
        let camera = DepthCamera(
            imageWidth: 200,
            imageHeight: 100,
            depthWidth: 100,
            depthHeight: 50,
            fx: 100,
            fy: 100,
            cx: 100,
            cy: 50,
            cameraToWorld: [
                1, 0, 0, 0,
                0, 1, 0, 0,
                0, 0, 1, 0,
                1, 2, 3, 1
            ]
        )
        let center = DepthUnprojection.unproject(DepthPixel(x: 49, y: 24, meters: 2), camera: camera)
        let point = try XCTUnwrap(center)
        XCTAssertEqual(point.position.x, 1 - 0.02, accuracy: 1e-6)
        XCTAssertEqual(point.position.y, 2 + 0.02, accuracy: 1e-6)
        XCTAssertEqual(point.position.z, 3 - 2, accuracy: 1e-6)
        XCTAssertEqual(point.image.x, 0.495, accuracy: 1e-6)
        XCTAssertNil(DepthUnprojection.unproject(DepthPixel(x: 49, y: 24, meters: 0), camera: camera))

        let right = try XCTUnwrap(DepthUnprojection.unproject(DepthPixel(x: 60, y: 24, meters: 2), camera: camera))
        XCTAssertGreaterThan(right.position.x, point.position.x)
    }

    func testWallFitFlagsTheDriftedPatchAndIgnoresTheOpening() {
        let wallID = UUID()
        let wall = FloorPlanGeometry.wall(
            center: Vec3(x: 0.5, y: 0.5, z: 0),
            axisX: Vec3(x: 1, y: 0, z: 0),
            width: 1,
            height: 1,
            thickness: 0.1,
            id: wallID
        )
        var points: [ColoredPoint] = []
        for column in 0..<4 {
            for row in 0..<4 {
                for sample in 0..<4 {
                    let along = Double(column) * 0.25 + 0.04 + Double(sample) * 0.04
                    let height = Double(row) * 0.25 + 0.08
                    let drift = (column == 3 && row == 3) ? 0.012 : 0
                    points.append(ColoredPoint(
                        position: Vec3(x: along, y: height, z: drift),
                        color: .neutral
                    ))
                }
            }
        }
        points.append(ColoredPoint(position: Vec3(x: 0.2, y: 0.2, z: 0.2), color: .neutral))
        points.append(ColoredPoint(position: Vec3(x: 8, y: 0.2, z: 0), color: .neutral))
        let plan = FloorPlan(walls: [wall])
        let report = WallFitCheck.evaluate(plan: plan, cloud: ColoredPointCloud(points: points))
        let tight = report.summary(toleranceMillimeters: 10)
        XCTAssertEqual(tight.coveredPatchCount, 16)
        XCTAssertEqual(tight.flaggedPatchCount, 1)
        XCTAssertEqual(tight.coverage, 1, accuracy: 1e-6)
        XCTAssertEqual(tight.worst?.wallID, wallID)
        XCTAssertEqual(tight.worst?.patch.column, 3)
        XCTAssertEqual(tight.worst?.patch.row, 3)
        XCTAssertEqual(tight.worst?.patch.medianOffsetMillimeters ?? 0, 12, accuracy: 0.2)
        XCTAssertEqual(tight.worst?.patch.corners.count, 4)
        XCTAssertTrue(tight.headline.contains("1 patch over 10 mm"))
        XCTAssertTrue(tight.detail.contains("Worst wall 1"))

        let loose = report.summary(toleranceMillimeters: 60)
        XCTAssertEqual(loose.flaggedPatchCount, 0)
        XCTAssertTrue(loose.headline.contains("within 60 mm"))
        XCTAssertEqual(WallFitCheck.clampTolerance(0), 1)
        XCTAssertEqual(WallFitCheck.clampTolerance(90), 60)

        let door = Opening(
            id: UUID(),
            kind: .door,
            center: Vec3(x: 0.125, y: 0.125, z: 0),
            width: 0.2,
            height: 0.2,
            yaw: 0
        )
        let withDoor = WallFitCheck.evaluate(
            plan: FloorPlan(walls: [wall], openings: [door]),
            cloud: ColoredPointCloud(points: points)
        ).summary(toleranceMillimeters: 10)
        XCTAssertEqual(withDoor.expectedPatchCount, 15)
        XCTAssertEqual(withDoor.coveredPatchCount, 15)
        XCTAssertEqual(withDoor.flaggedPatchCount, 1)
    }

    func testBoundaryOffsetIsNotFlaggedAndAFarCloudSaysSo() {
        let wall = FloorPlanGeometry.wall(
            center: Vec3(x: 0.5, y: 0.5, z: 0),
            axisX: Vec3(x: 1, y: 0, z: 0),
            width: 1,
            height: 1,
            thickness: 0.08,
            id: UUID()
        )
        var points: [ColoredPoint] = []
        for column in 0..<4 {
            for row in 0..<4 {
                for sample in 0..<4 {
                    points.append(ColoredPoint(
                        position: Vec3(
                            x: Double(column) * 0.25 + 0.05 + Double(sample) * 0.03,
                            y: Double(row) * 0.25 + 0.08,
                            z: 0.010
                        ),
                        color: .neutral
                    ))
                }
            }
        }
        let onTolerance = WallFitCheck.evaluate(
            plan: FloorPlan(walls: [wall]),
            cloud: ColoredPointCloud(points: points)
        ).summary(toleranceMillimeters: 10)
        XCTAssertEqual(onTolerance.flaggedPatchCount, 0)

        let empty = WallFitCheck.evaluate(plan: FloorPlan(walls: [wall]), cloud: .empty)
            .summary(toleranceMillimeters: 10)
        XCTAssertEqual(empty.coveredPatchCount, 0)
        XCTAssertTrue(empty.headline.contains("60 mm"))
        XCTAssertNil(empty.worst)
    }

    func testPointCloudFileSurvivesReloadAndARescanReplacesIt() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("ply-repo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = try HomeRepository(root: root)
        let home = try repo.createHome(named: "Loft")
        let ply = PointCloudPLY.encode(ColoredPointCloud(points: [
            ColoredPoint(position: Vec3(x: 1, y: 2, z: 3), color: PointColor(red: 9, green: 8, blue: 7))
        ]))
        let saved = try repo.addRooms(
            homeId: home.id,
            drafts: [
                CapturedRoomDraft(
                    id: UUID(),
                    name: "Studio",
                    floor: 0,
                    floorPlan: .empty,
                    capturedJSON: Data("room".utf8),
                    usdz: Data("model".utf8),
                    pointCloud: ply
                )
            ]
        )
        let room = try XCTUnwrap(saved.rooms.first)
        let relative = try XCTUnwrap(room.assets.pointCloud)
        XCTAssertTrue(relative.hasSuffix(".ply"))
        let stored = try Data(contentsOf: repo.fileURL(homeId: home.id, relative: relative))
        let decoded = try PointCloudPLY.decode(stored)
        XCTAssertEqual(decoded.points[0].color.red, 9)

        let reloaded = try HomeRepository(root: root)
        XCTAssertEqual(reloaded.homes.first?.rooms.first?.assets.pointCloud, relative)

        let replacement = Data("next-cloud".utf8)
        let replaced = try repo.replaceRoom(
            homeId: home.id,
            roomId: room.id,
            floorPlan: .empty,
            capturedJSON: Data("new".utf8),
            usdz: Data("new-model".utf8),
            pointCloud: replacement
        )
        let updated = try XCTUnwrap(replaced.room(id: room.id))
        let bytes = try Data(contentsOf: repo.fileURL(homeId: home.id, relative: try XCTUnwrap(updated.assets.pointCloud)))
        XCTAssertEqual(bytes, replacement)

        let cleared = try repo.replaceRoom(
            homeId: home.id,
            roomId: room.id,
            floorPlan: .empty,
            capturedJSON: Data("newer".utf8),
            usdz: Data("newer-model".utf8)
        )
        XCTAssertNil(cleared.room(id: room.id)?.assets.pointCloud)
        let removed = try repo.fileURL(homeId: home.id, relative: relative)
        XCTAssertFalse(FileManager.default.fileExists(atPath: removed.path))

        let legacy = """
        {"usdz":"rooms/a.usdz","capturedRoom":"rooms/a.captured.json"}
        """
        let assets = try JSONDecoder().decode(RoomAssets.self, from: Data(legacy.utf8))
        XCTAssertEqual(assets.usdz, "rooms/a.usdz")
        XCTAssertNil(assets.pointCloud)
        let encoded = String(decoding: try JSONEncoder().encode(RoomAssets(usdz: "rooms/a.usdz")), as: UTF8.self)
        XCTAssertFalse(encoded.contains("pointCloud"))
        let homeJSON = String(decoding: try HomeLayoutDocument(home: SampleApartment.make()).encode(), as: UTF8.self)
        XCTAssertFalse(homeJSON.contains("pointCloud"))
    }

    func testCheckpointSectionWithoutACloudStillDecodes() throws {
        let section = ScanCheckpointSection(
            id: UUID(),
            name: "Kitchen",
            capturedRoom: "sections/room.captured.json",
            finished: true,
            spaceId: UUID()
        )
        let data = try JSONEncoder().encode(section)
        let decoded = try JSONDecoder().decode(ScanCheckpointSection.self, from: data)
        XCTAssertNil(decoded.pointCloud)
        XCTAssertEqual(decoded.name, "Kitchen")
        var withCloud = section
        withCloud.pointCloud = "sections/\(section.id.uuidString).ply"
        let roundTrip = try JSONDecoder().decode(ScanCheckpointSection.self, from: JSONEncoder().encode(withCloud))
        XCTAssertEqual(roundTrip.pointCloud, withCloud.pointCloud)
    }
}
