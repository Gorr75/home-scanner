import XCTest
@testable import RoomScanCore

final class PhotogrammetryTests: XCTestCase {
    func testSWEREFAndUTMRoundTrip() {
        let stockholm = SWEREF99TM.toGrid(latitude: 59.3293, longitude: 18.0686)
        let back = SWEREF99TM.toGeographic(easting: stockholm.easting, northing: stockholm.northing)
        XCTAssertEqual(back.latitude, 59.3293, accuracy: 1e-6)
        XCTAssertEqual(back.longitude, 18.0686, accuracy: 1e-6)

        let epsg = ProjectedCRS.utmEPSG(longitude: 18.0686, latitude: 59.3293)
        XCTAssertEqual(epsg, 32634)
        let grid = ProjectedCRS.toGrid(epsg: epsg, latitude: 59.3293, longitude: 18.0686)!
        let geo = ProjectedCRS.toGeographic(epsg: epsg, easting: grid.easting, northing: grid.northing)!
        XCTAssertEqual(geo.latitude, 59.3293, accuracy: 1e-5)
        XCTAssertEqual(geo.longitude, 18.0686, accuracy: 1e-5)
    }

    func testGeoTIFFSWEREFPlacesTheOrthophoto() throws {
        let tiff = TIFFFixture.geotiff(width: 100, height: 80, scale: 0.25, tieEasting: 500_000, tieNorthing: 6_600_000)
        let placement = try XCTUnwrap(RasterGeoreference.geotiff(data: tiff, pixelWidth: 100, pixelHeight: 80))
        XCTAssertEqual(placement.epsg, 3006)
        XCTAssertEqual(placement.widthMeters, 25, accuracy: 1e-6)
        XCTAssertNotNil(placement.georeference)
    }

    func testOBJImportAndYUpBox() throws {
        let obj = """
        v 0 0 0
        v 2 0 0
        v 2 0 2
        v 0 1 0
        f 1 2 3
        f 1 2 4
        """
        let result = try PhotogrammetryImport.load(PhotogrammetryImportRequest(
            modelName: "house.obj",
            modelData: Data(obj.utf8)
        ))
        XCTAssertEqual(result.mesh.format, .obj)
        XCTAssertEqual(result.mesh.triangleCount, 2)
        XCTAssertEqual(result.mesh.axis, .yUp)
    }

    func testGeoOBJConvertsSWEREFToLocalMeters() throws {
        let grid = SWEREF99TM.toGrid(latitude: 59.33, longitude: 18.07)
        let obj = """
        v \(grid.easting) \(grid.northing) 12
        v \(grid.easting + 4) \(grid.northing) 12
        v \(grid.easting + 4) \(grid.northing + 3) 12
        f 1 2 3
        """
        var files: [String: Data] = [:]
        files["coords.txt"] = Data("EPSG:3006\n".utf8)
        let result = try PhotogrammetryImport.load(PhotogrammetryImportRequest(
            modelName: "odm_textured_model_geo.obj",
            modelData: Data(obj.utf8),
            companions: files
        ))
        XCTAssertEqual(result.georeference?.epsg, 3006)
        XCTAssertTrue(result.georeference?.projectedVertices == true)
        let bounds = try XCTUnwrap(result.mesh.bounds)
        XCTAssertLessThan(abs(bounds.center.x), 20)
        XCTAssertLessThan(abs(bounds.center.z), 20)
        XCTAssertEqual(result.mesh.axis, .yUp)
    }

    func testGLBRoundTripFromExporter() throws {
        let mesh = PhotogrammetryMesh(
            format: .glb,
            axis: .yUp,
            submeshes: [
                PhotogrammetrySubmesh(
                    vertices: [Vec3(x: 0, y: 0, z: 0), Vec3(x: 1, y: 0, z: 0), Vec3(x: 0, y: 1, z: 0)],
                    indices: [0, 1, 2]
                )
            ],
            sourceName: "tiny.glb"
        )
        let glb = PhotogrammetryExport.glb(mesh: mesh, transform: .identity)
        XCTAssertEqual(glb.prefix(4), Data("glTF".utf8))
        let loaded = try PhotogrammetryImport.load(PhotogrammetryImportRequest(modelName: "tiny.glb", modelData: glb))
        XCTAssertEqual(loaded.mesh.triangleCount, 1)
        XCTAssertEqual(loaded.mesh.submeshes[0].vertices.count, 3)
    }

    func testPLYPointCloudAndSplatCloud() throws {
        let ply = """
        ply
        format ascii 1.0
        element vertex 2
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        end_header
        0 0 0 255 0 0
        1 0 0 0 255 0
        """
        let cloud = try PhotogrammetryImport.load(PhotogrammetryImportRequest(
            modelName: "cloud.ply",
            modelData: Data(ply.utf8)
        ))
        XCTAssertEqual(cloud.mesh.points.count, 2)
        XCTAssertEqual(cloud.mesh.format, .ply)

        let splat = """
        ply
        format ascii 1.0
        element vertex 1
        property float x
        property float y
        property float z
        property float f_dc_0
        property float f_dc_1
        property float f_dc_2
        property float scale_0
        end_header
        0 1 0 0.5 0 0 0.1
        """
        let loaded = try PhotogrammetryImport.load(PhotogrammetryImportRequest(
            modelName: "house.ply",
            modelData: Data(splat.utf8)
        ))
        XCTAssertTrue(loaded.mesh.splatCloudOnly)
        XCTAssertEqual(loaded.mesh.format, .splat)
    }

    func testThreePointAlignmentReportsCentimeters() throws {
        let source = [Vec3(x: 0, y: 0, z: 0), Vec3(x: 2, y: 0, z: 0), Vec3(x: 0, y: 0, z: 2)]
        let target = [Vec3(x: 5, y: 0, z: 1), Vec3(x: 7, y: 0, z: 1), Vec3(x: 5, y: 0, z: 3)]
        let result = try XCTUnwrap(PhotogrammetryAlign.threePoint(source: source, target: target))
        XCTAssertEqual(result.method, .threePoint)
        XCTAssertLessThan(result.errorCentimeters, 1)
        let moved = result.transform.applying(source[0])
        XCTAssertEqual(moved.x, 5, accuracy: 0.02)
        XCTAssertEqual(moved.z, 1, accuracy: 0.02)
    }

    func testICPMovesACloudOntoTheExterior() {
        let source = [
            Vec3(x: 10, y: 0, z: 4),
            Vec3(x: 12, y: 0, z: 4),
            Vec3(x: 12, y: 0, z: 6),
            Vec3(x: 10, y: 1, z: 4)
        ]
        let target = source.map { Vec3(x: $0.x - 10, y: $0.y, z: $0.z - 4) }
        let fitted = PhotogrammetryAlign.icp(source: source, target: target, allowScale: false)
        XCTAssertLessThan(fitted.errorMeters, 0.05)
        let moved = fitted.transform.applying(source[0])
        XCTAssertEqual(moved.x, 0, accuracy: 0.08)
        XCTAssertEqual(moved.z, 0, accuracy: 0.08)
    }

    func testStoredZipRoundTrip() throws {
        let archive = StoredZip.archive(files: [
            ("model.obj", Data("v 0 0 0\n".utf8)),
            ("texture.jpg", Data([0xFF, 0xD8, 0xFF]))
        ])
        let files = try ZipReader.files(in: archive)
        XCTAssertEqual(files.count, 2)
        XCTAssertEqual(files.first { $0.path == "model.obj" }?.data, Data("v 0 0 0\n".utf8))
    }

    func testPhotogrammetryStaysOutOfLayoutAndUploadByDefault() throws {
        let home = SampleApartment.make()
        let encoded = try HomeLayoutDocument(home: home).encode()
        let text = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(text.contains("photogrammetry"))
        let mesh = PhotogrammetryMesh(
            format: .obj,
            axis: .yUp,
            submeshes: [
                PhotogrammetrySubmesh(
                    vertices: [Vec3(x: 0, y: 0, z: 0), Vec3(x: 1, y: 0, z: 0), Vec3(x: 0, y: 0, z: 1)],
                    indices: [0, 1, 2]
                )
            ],
            sourceName: "secret.obj"
        )
        let packages = try HomeExport.packages(for: home, photogrammetry: mesh, includePhotogrammetryInGLB: false)
        let homePackage = try XCTUnwrap(packages.first)
        XCTAssertFalse(homePackage.modelGLB.contains(Data("photogrammetry".utf8)))
        XCTAssertFalse(String(decoding: homePackage.layoutJSON, as: UTF8.self).contains("photogrammetry"))
        let zip = try HomeExport.zip(for: home, photogrammetry: mesh, includePhotogrammetryInGLB: false)
        XCTAssertFalse(zip.contains(Data("photogrammetry.json".utf8)))
        XCTAssertFalse(zip.contains(Data("photogrammetry/".utf8)))

        let included = try HomeExport.packages(for: home, photogrammetry: mesh, includePhotogrammetryInGLB: true)
        XCTAssertTrue(included[0].modelGLB.contains(Data("photogrammetry".utf8)))
        XCTAssertTrue(PhotogrammetryPrivacy.isPrivatePath("photogrammetry/display.json"))
    }
}

private enum TIFFFixture {
    static func geotiff(width: Int, height: Int, scale: Double, tieEasting: Double, tieNorthing: Double) -> Data {
        var keys: [UInt16] = [1, 1, 0, 3]
        keys += [1024, 0, 1, 1]
        keys += [1025, 0, 1, 1]
        keys += [3072, 0, 1, 3006]
        return classic(entries: [
            .short(256, [UInt16(width)]),
            .short(257, [UInt16(height)]),
            .double(33550, [scale, scale, 0]),
            .double(33922, [0, 0, 0, tieEasting, tieNorthing, 0]),
            .short(34735, keys)
        ])
    }

    private enum Entry {
        case short(UInt16, [UInt16])
        case double(UInt16, [Double])
    }

    private static func classic(entries: [Entry]) -> Data {
        var external = Data()
        var prepared: [(tag: UInt16, type: UInt16, count: UInt32, inline: UInt32, external: Data?)] = []
        for entry in entries {
            switch entry {
            case .short(let tag, let values):
                if values.count == 1 {
                    prepared.append((tag, 3, 1, UInt32(values[0]), nil))
                } else {
                    var bytes = Data()
                    for value in values { bytes.append(u16(value)) }
                    prepared.append((tag, 3, UInt32(values.count), 0, bytes))
                }
            case .double(let tag, let values):
                var bytes = Data()
                for value in values { bytes.append(double(value)) }
                prepared.append((tag, 12, UInt32(values.count), 0, bytes))
            }
        }
        let ifdCount = 2 + prepared.count * 12 + 4
        var cursor = 8 + ifdCount
        var valueOffsets: [Int] = []
        for item in prepared {
            if let bytes = item.external {
                valueOffsets.append(cursor)
                external.append(bytes)
                cursor += bytes.count
            } else {
                valueOffsets.append(0)
            }
        }
        var data = Data()
        data.append(contentsOf: [0x49, 0x49, 0x2A, 0x00])
        data.append(u32(8))
        data.append(u16(UInt16(prepared.count)))
        for (index, item) in prepared.enumerated() {
            data.append(u16(item.tag))
            data.append(u16(item.type))
            data.append(u32(item.count))
            if item.external != nil {
                data.append(u32(UInt32(valueOffsets[index])))
            } else {
                data.append(u32(item.inline))
            }
        }
        data.append(u32(0))
        data.append(external)
        return data
    }

    private static func u16(_ value: UInt16) -> Data {
        var le = value.littleEndian
        return Data(bytes: &le, count: 2)
    }

    private static func u32(_ value: UInt32) -> Data {
        var le = value.littleEndian
        return Data(bytes: &le, count: 4)
    }

    private static func double(_ value: Double) -> Data {
        var le = value.bitPattern.littleEndian
        return Data(bytes: &le, count: 8)
    }
}
