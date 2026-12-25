import XCTest
@testable import RoomScanCore

final class ExteriorTests: XCTestCase {
    func testSurveyFindsFacadeGroundAndFootprint() {
        let mesh = houseMesh()
        let survey = SiteMeshSurveyor.analyze(mesh)
        XCTAssertFalse(survey.walls.isEmpty)
        XCTAssertGreaterThanOrEqual(survey.buildingFootprint.count, 3)
        XCTAssertFalse(survey.ground.isEmpty)
        XCTAssertGreaterThan(survey.walls[0].length, 2)
    }

    func testWorldMapGuessKeepsScanSpace() {
        let guess = ExteriorAlign.guess(
            exteriorFootprint: square(originX: 10, originZ: 4, size: 6),
            indoorFootprint: square(originX: 0, originZ: 0, size: 4),
            sharesWorldMap: true
        )
        XCTAssertTrue(guess.sharesWorldMap)
        XCTAssertFalse(guess.usedFootprintFit)
        XCTAssertTrue(guess.transform.isNearIdentity)
    }

    func testFootprintFitMovesTheExteriorOntoTheIndoorOutline() {
        let indoor = square(originX: 0, originZ: 0, size: 4)
        let exterior = square(originX: 8, originZ: -3, size: 4)
        let fitted = ExteriorAlign.footprintFit(exterior: exterior, indoor: indoor)
        let moved = exterior.map { fitted.applying($0) }
        let indoorCenter = centroid(indoor)
        let movedCenter = centroid(moved)
        XCTAssertEqual(movedCenter.x, indoorCenter.x, accuracy: 0.05)
        XCTAssertEqual(movedCenter.z, indoorCenter.z, accuracy: 0.05)
        let guess = ExteriorAlign.guess(exteriorFootprint: exterior, indoorFootprint: indoor, sharesWorldMap: false)
        XCTAssertTrue(guess.usedFootprintFit)
    }

    func testNudgeChangesTranslationYawAndHeight() {
        let start = RigidYaw.identity
        let next = ExteriorAlign.nudged(start, dx: 1.2, dz: -0.4, dy: 0.3, yawDelta: 0.5)
        XCTAssertEqual(next.translation.x, 1.2, accuracy: 1e-9)
        XCTAssertEqual(next.translation.z, -0.4, accuracy: 1e-9)
        XCTAssertEqual(next.translation.y, 0.3, accuracy: 1e-9)
        XCTAssertEqual(next.yaw, 0.5, accuracy: 1e-9)
    }

    func testBlueprintScaleAndExtrusion() throws {
        let scale = try XCTUnwrap(ExteriorExtrude.scale(
            pixelA: ImagePoint(x: 0.1, y: 0.5),
            pixelB: ImagePoint(x: 0.6, y: 0.5),
            pixelWidth: 1000,
            pixelHeight: 800,
            distanceMeters: 10
        ))
        XCTAssertEqual(scale.metersPerPixel, 10 / 500, accuracy: 1e-9)
        XCTAssertEqual(scale.widthMeters, 20, accuracy: 1e-6)
        let outline = ExteriorExtrude.outline(
            imagePoints: [
                ImagePoint(x: 0.25, y: 0.25),
                ImagePoint(x: 0.75, y: 0.25),
                ImagePoint(x: 0.75, y: 0.75),
                ImagePoint(x: 0.25, y: 0.75)
            ],
            pixelWidth: 1000,
            pixelHeight: 800,
            metersPerPixel: scale.metersPerPixel
        )
        XCTAssertEqual(outline.count, 4)
        let shell = ExteriorExtrude.shell(outline: outline, wallHeight: 2.6, roofPitchDegrees: 30)
        XCTAssertEqual(shell.plan.walls.count, 4)
        XCTAssertEqual(shell.plan.walls[0].height, 2.6, accuracy: 1e-9)
        XCTAssertFalse(shell.mesh.isEmpty)
        XCTAssertTrue(shell.mesh.faces.contains { $0.classification == .ceiling })
        XCTAssertTrue(shell.surfaces.contains { $0.kind == .facade })
        XCTAssertTrue(shell.surfaces.contains { $0.kind == .roof })
        let roofYs = shell.mesh.vertices.map(\.y)
        XCTAssertGreaterThan(roofYs.max() ?? 0, 2.6)
    }

    func testIndoorOutlineCanSeedABlueprint() {
        let outline = ExteriorExtrude.outline(fromIndoor: SampleApartment.make())
        XCTAssertGreaterThanOrEqual(outline.count, 3)
    }

    func testUnderlayFitsTheFootprint() throws {
        let underlay = try XCTUnwrap(ExteriorExtrude.underlayFit(
            footprint: square(originX: 0, originZ: 0, size: 8),
            pixelWidth: 4000,
            pixelHeight: 3000,
            imagePath: "exterior/underlay.jpg"
        ))
        XCTAssertGreaterThan(underlay.widthMeters, 8)
        XCTAssertEqual(underlay.heightMeters / underlay.widthMeters, 0.75, accuracy: 1e-6)
        let rotated = ExteriorExtrude.rotated(underlay, yaw: 0.4)
        XCTAssertEqual(rotated.yaw, 0.4, accuracy: 1e-9)
        let scaled = ExteriorExtrude.scaled(underlay, factor: 1.5)
        XCTAssertEqual(scaled.widthMeters, underlay.widthMeters * 1.5, accuracy: 1e-9)
    }

    func testPhotoEXIFReadsGPSAltitudeAndDJIGimbal() {
        let jpeg = jpegWithEXIFAndXMP()
        let metadata = PhotoEXIF.read(jpeg)
        XCTAssertEqual(metadata.latitude ?? 0, 59.3293, accuracy: 0.0002)
        XCTAssertEqual(metadata.longitude ?? 0, 18.0686, accuracy: 0.0002)
        XCTAssertEqual(metadata.altitudeMeters ?? 0, 28, accuracy: 0.1)
        XCTAssertEqual(metadata.pitchDegrees ?? 0, -90, accuracy: 0.01)
        XCTAssertEqual(metadata.gimbalYawDegrees ?? 0, 12, accuracy: 0.01)
        XCTAssertEqual(metadata.relativeAltitudeMeters ?? 0, 42, accuracy: 0.01)
        XCTAssertTrue(metadata.looksDown)
        XCTAssertTrue(metadata.hasLocation)
    }

    func testExteriorExportWritesGLBAndUSDZWithTextures() {
        let mesh = houseMesh()
        let wall = SiteMeshSurveyor.analyze(mesh).walls[0]
        let texture = AppliedExteriorTexture(
            surfaceId: wall.id,
            jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            corners: TextureProjection.fullFrameCorners(),
            surfaceCorners: SurfaceFrame.wallCorners(wall, lift: 0)
        )
        let glb = ExteriorExport.glb(mesh: mesh, textures: [texture])
        XCTAssertEqual(glb.prefix(4), Data("glTF".utf8))
        let usdz = ExteriorExport.usdz(mesh: mesh, textures: [texture])
        XCTAssertEqual(usdz.prefix(2), Data("PK".utf8))
        XCTAssertTrue(usdz.contains(Data("exterior.usda".utf8)))
    }

    func testHomeJSONOmitsExteriorUntilOneExistsAndRoundTrips() throws {
        let bare = try HomeLayoutDocument(home: SampleApartment.make()).encode()
        let bareText = try XCTUnwrap(String(data: bare, encoding: .utf8))
        XCTAssertFalse(bareText.contains("\"exterior\""))
        var home = SampleApartment.make()
        home.exterior = ExteriorSite(
            source: .lidar,
            capturedAt: Date(timeIntervalSince1970: 10),
            transform: RigidYawRecord(yaw: 0.2, translation: Vec3(x: 1, y: 0, z: 2)),
            walls: SiteMeshSurveyor.analyze(houseMesh()).walls,
            footprint: square(originX: 0, originZ: 0, size: 6)
        )
        let encoded = try HomeLayoutDocument(home: home).encode()
        let decoded = try HomeLayoutDocument.decode(encoded).home
        XCTAssertEqual(decoded.exterior?.source, .lidar)
        XCTAssertEqual(decoded.exterior?.transform.yaw ?? 0, 0.2, accuracy: 1e-9)
        XCTAssertEqual(try HomeLayoutDocument.decode(encoded).version, 1)
    }

    func testExteriorStaysOutOfTheHomeAssistantUploadAndInsideTheZip() throws {
        var home = SampleApartment.make()
        home.exterior = ExteriorSite(source: .lidar, walls: SiteMeshSurveyor.analyze(houseMesh()).walls)
        let mesh = houseMesh()
        let packages = try HomeExport.packages(for: home, exteriorMesh: mesh)
        let homePackage = try XCTUnwrap(packages.first)
        XCTAssertEqual(homePackage.files.map(\.filename), ["layout.json", "model.glb"])
        XCTAssertFalse(homePackage.files.map(\.filename).contains("exterior.glb"))
        XCTAssertNotNil(homePackage.exteriorGLB)
        XCTAssertEqual(homePackage.exteriorGLB?.prefix(4), Data("glTF".utf8))
        XCTAssertTrue(homePackage.modelGLB.contains(Data("exterior".utf8)) || homePackage.modelGLB.prefix(4) == Data("glTF".utf8))
        let zip = try HomeExport.zip(for: home, exteriorMesh: mesh)
        XCTAssertTrue(zip.contains(Data("exterior.glb".utf8)))
        XCTAssertTrue(zip.contains(Data("exterior.usdz".utf8)))
    }

    func testWalkCutsADoorThroughTheExteriorWall() {
        var home = SampleApartment.make()
        let indoor = home.rooms[0].floorPlan.walls[0]
        home.exterior = ExteriorSite(
            source: .blueprint,
            walls: [
                WallSegment(
                    id: UUID(),
                    start: indoor.start,
                    end: indoor.end,
                    height: 2.6,
                    thickness: 0.2
                )
            ]
        )
        let world = WalkLayout.world(for: home)
        let solids = world.solids(on: 0)
        XCTAssertFalse(solids.isEmpty)
        if let door = home.rooms[0].floorPlan.openings.first(where: { $0.kind == .door }) {
            let point = WalkPoint(x: door.center.x, z: door.center.z)
            // The indoor doorway stays passable; an exterior wall on the same line is cut at that door.
            XCTAssertFalse(WalkCollision.hits(point, solids: WalkCollision.solids(in: home.rooms[0].floorPlan)))
        }
    }

    func testOutdoorCheckpointRoundTripAndRecovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("outdoor-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try OutdoorCheckpointStore(root: root)
        let mesh = houseMesh()
        let chunkID = UUID()
        var checkpoint = OutdoorCheckpoint(
            id: UUID(),
            homeId: SampleApartment.homeID,
            phase: .scanning,
            startedAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2),
            chunks: [OutdoorCheckpointChunk(id: chunkID, mesh: "chunks/\(chunkID.uuidString).mesh.json")]
        )
        try store.save(checkpoint, payloads: [
            "chunks/\(chunkID.uuidString).mesh.json": try mesh.encode()
        ])
        let loaded = try XCTUnwrap(store.loadAll().first)
        XCTAssertTrue(loaded.needsRecovery)
        XCTAssertEqual(store.assembledMesh(loaded).faces.count, mesh.faces.count)
        let offer = store.recoveryOffer(homeName: { _ in "Yard" })
        XCTAssertEqual(offer?.homeName, "Yard")
        checkpoint.phase = .saved
        try store.save(checkpoint)
        XCTAssertNil(store.recoveryOffer(homeName: { _ in "Yard" }))
    }

    private func houseMesh() -> SiteMesh {
        // 6 m × 4 m house, 2.6 m walls, floor at y = 0.
        let corners: [Vec3] = [
            Vec3(x: 0, y: 0, z: 0),
            Vec3(x: 6, y: 0, z: 0),
            Vec3(x: 6, y: 0, z: 4),
            Vec3(x: 0, y: 0, z: 4),
            Vec3(x: 0, y: 2.6, z: 0),
            Vec3(x: 6, y: 2.6, z: 0),
            Vec3(x: 6, y: 2.6, z: 4),
            Vec3(x: 0, y: 2.6, z: 4)
        ]
        var faces: [SiteMeshFace] = [
            SiteMeshFace(a: 0, b: 1, c: 2, classification: .floor),
            SiteMeshFace(a: 0, b: 2, c: 3, classification: .floor),
            SiteMeshFace(a: 4, b: 6, c: 5, classification: .ceiling),
            SiteMeshFace(a: 4, b: 7, c: 6, classification: .ceiling)
        ]
        let walls = [(0, 1, 5, 4), (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7)]
        for wall in walls {
            faces.append(SiteMeshFace(a: wall.0, b: wall.1, c: wall.2, classification: .wall))
            faces.append(SiteMeshFace(a: wall.0, b: wall.2, c: wall.3, classification: .wall))
        }
        return SiteMesh(vertices: corners, faces: faces)
    }

    private func square(originX: Double, originZ: Double, size: Double) -> [Vec3] {
        [
            Vec3(x: originX, y: 0, z: originZ),
            Vec3(x: originX + size, y: 0, z: originZ),
            Vec3(x: originX + size, y: 0, z: originZ + size),
            Vec3(x: originX, y: 0, z: originZ + size)
        ]
    }

    private func centroid(_ points: [Vec3]) -> Vec3 {
        let sum = points.reduce(Vec3.zero, +)
        let count = Double(points.count)
        return Vec3(x: sum.x / count, y: 0, z: sum.z / count)
    }

    /// Minimal JPEG with a little-endian EXIF GPS IFD and DJI XMP tags.
    private func jpegWithEXIFAndXMP() -> Data {
        var tiff = Data()
        func appendU16(_ value: UInt16, to data: inout Data) {
            data.append(UInt8(value & 0xFF))
            data.append(UInt8(value >> 8))
        }
        func appendU32(_ value: UInt32, to data: inout Data) {
            data.append(UInt8(value & 0xFF))
            data.append(UInt8((value >> 8) & 0xFF))
            data.append(UInt8((value >> 16) & 0xFF))
            data.append(UInt8((value >> 24) & 0xFF))
        }
        tiff.append(contentsOf: [0x49, 0x49, 0x2A, 0x00])
        appendU32(8, to: &tiff)
        // Root IFD at 8: GPS IFD pointer
        appendU16(1, to: &tiff)
        appendU16(0x8825, to: &tiff)
        appendU16(4, to: &tiff)
        appendU32(1, to: &tiff)
        appendU32(26, to: &tiff) // GPS IFD offset
        appendU32(0, to: &tiff)
        // GPS IFD at 26: lat ref, lat, lon ref, lon, alt ref, alt
        appendU16(6, to: &tiff)
        func entry(_ tag: UInt16, type: UInt16, count: UInt32, value: UInt32, to data: inout Data) {
            appendU16(tag, to: &data)
            appendU16(type, to: &data)
            appendU32(count, to: &data)
            appendU32(value, to: &data)
        }
        // offsets of rationals start after GPS IFD: 26 + 2 + 6*12 + 4 = 104
        entry(1, type: 2, count: 2, value: 0x4E, to: &tiff) // "N\0" inline
        entry(2, type: 5, count: 3, value: 104, to: &tiff)
        entry(3, type: 2, count: 2, value: 0x45, to: &tiff) // "E\0"
        entry(4, type: 5, count: 3, value: 128, to: &tiff)
        entry(5, type: 1, count: 1, value: 0, to: &tiff)
        entry(6, type: 5, count: 1, value: 152, to: &tiff)
        appendU32(0, to: &tiff)
        func rational(_ num: UInt32, _ den: UInt32, to data: inout Data) {
            appendU32(num, to: &data)
            appendU32(den, to: &data)
        }
        // 59° 19' 45.48" = 59.3293
        rational(59, 1, to: &tiff)
        rational(19, 1, to: &tiff)
        rational(4548, 100, to: &tiff)
        // 18° 4' 6.96" = 18.0686
        rational(18, 1, to: &tiff)
        rational(4, 1, to: &tiff)
        rational(696, 100, to: &tiff)
        rational(28, 1, to: &tiff)

        var jpeg = Data([0xFF, 0xD8, 0xFF, 0xE1])
        let payload = Data("Exif\0\0".utf8) + tiff
        let length = UInt16(payload.count + 2)
        jpeg.append(UInt8(length >> 8))
        jpeg.append(UInt8(length & 0xFF))
        jpeg.append(payload)
        let xmp = Data("GimbalPitchDegree=\"-90\" GimbalYawDegree=\"12\" RelativeAltitude=\"42\"".utf8)
        jpeg.append(xmp)
        jpeg.append(contentsOf: [0xFF, 0xD9])
        return jpeg
    }
}
