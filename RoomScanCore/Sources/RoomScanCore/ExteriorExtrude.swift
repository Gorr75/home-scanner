import Foundation

public struct BlueprintScale: Equatable, Sendable {
    public var metersPerPixel: Double
    public var widthMeters: Double
    public var heightMeters: Double

    public init(metersPerPixel: Double, widthMeters: Double, heightMeters: Double) {
        self.metersPerPixel = metersPerPixel
        self.widthMeters = widthMeters
        self.heightMeters = heightMeters
    }
}

/// Scale from two image points and a known distance, then extrude a traced outline.
public enum ExteriorExtrude {
    public static let defaultWallHeight = 2.6
    public static let defaultRoofPitchDegrees = 25.0

    /// Two pixels and the real distance between them. Aspect is unchanged.
    public static func scale(
        pixelA: ImagePoint,
        pixelB: ImagePoint,
        pixelWidth: Int,
        pixelHeight: Int,
        distanceMeters: Double
    ) -> BlueprintScale? {
        let ax = pixelA.x * Double(max(pixelWidth, 1))
        let ay = pixelA.y * Double(max(pixelHeight, 1))
        let bx = pixelB.x * Double(max(pixelWidth, 1))
        let by = pixelB.y * Double(max(pixelHeight, 1))
        let span = ((bx - ax) * (bx - ax) + (by - ay) * (by - ay)).squareRoot()
        guard span >= 1, distanceMeters > 0, pixelWidth > 0, pixelHeight > 0 else { return nil }
        let metersPerPixel = distanceMeters / span
        return BlueprintScale(
            metersPerPixel: metersPerPixel,
            widthMeters: metersPerPixel * Double(pixelWidth),
            heightMeters: metersPerPixel * Double(pixelHeight)
        )
    }

    /// Image points (origin top-left, 0...1) become a ground outline in meters, origin at the image centre.
    public static func outline(
        imagePoints: [ImagePoint],
        pixelWidth: Int,
        pixelHeight: Int,
        metersPerPixel: Double
    ) -> [Vec3] {
        imagePoints.map { point in
            let x = (point.x - 0.5) * Double(pixelWidth) * metersPerPixel
            let z = (0.5 - point.y) * Double(pixelHeight) * metersPerPixel
            return Vec3(x: x, y: 0, z: z)
        }
    }

    /// Reuse indoor room outlines when the person does not trace a new one.
    public static func outline(fromIndoor home: Home) -> [Vec3] {
        ExteriorAlign.indoorFootprint(for: home)
    }

    /// Walls around `outline`, a floor, and a gable roof at `roofPitchDegrees`.
    public static func shell(
        outline: [Vec3],
        wallHeight: Double,
        roofPitchDegrees: Double
    ) -> (plan: FloorPlan, mesh: SiteMesh, surfaces: [ExteriorSurface]) {
        let ring = closed(outline)
        guard ring.count >= 3 else {
            return (FloorPlan(), .empty, [])
        }
        let height = max(wallHeight, 0.5)
        var walls: [WallSegment] = []
        for index in 0..<(ring.count - 1) {
            walls.append(WallSegment(
                id: UUID(),
                start: ring[index],
                end: ring[index + 1],
                height: height,
                thickness: 0.2,
                confidence: nil
            ))
        }
        let floor = FloorPolygon(id: UUID(), corners: Array(ring.dropLast()))
        let plan = FloorPlan(walls: walls, openings: [], floors: [floor], objects: [])
        let mesh = extrudedMesh(outline: Array(ring.dropLast()), wallHeight: height, roofPitchDegrees: roofPitchDegrees)
        let roof = SiteMeshSurveyor.analyze(mesh).roof
        let surfaces = ExteriorSite.surfaces(walls: walls, roof: roof, footprint: Array(ring.dropLast()))
        return (plan, mesh, surfaces)
    }

    public static func extrudedMesh(outline: [Vec3], wallHeight: Double, roofPitchDegrees: Double) -> SiteMesh {
        let ring = outline
        guard ring.count >= 3 else { return .empty }
        var vertices: [Vec3] = []
        var faces: [SiteMeshFace] = []
        let height = max(wallHeight, 0.5)
        let pitch = max(0, min(roofPitchDegrees, 60)) * Double.pi / 180

        func addVertex(_ point: Vec3) -> Int {
            vertices.append(point)
            return vertices.count - 1
        }

        // Ground
        let ground = ring.map { addVertex(Vec3(x: $0.x, y: 0, z: $0.z)) }
        for index in 1..<(ground.count - 1) {
            faces.append(SiteMeshFace(a: ground[0], b: ground[index], c: ground[index + 1], classification: .floor))
        }

        // Walls
        for index in ring.indices {
            let next = (index + 1) % ring.count
            let a = addVertex(Vec3(x: ring[index].x, y: 0, z: ring[index].z))
            let b = addVertex(Vec3(x: ring[next].x, y: 0, z: ring[next].z))
            let c = addVertex(Vec3(x: ring[next].x, y: height, z: ring[next].z))
            let d = addVertex(Vec3(x: ring[index].x, y: height, z: ring[index].z))
            faces.append(SiteMeshFace(a: a, b: b, c: c, classification: .wall))
            faces.append(SiteMeshFace(a: a, b: c, c: d, classification: .wall))
        }

        // Gable roof: ridge along the longest axis of the bounding box.
        let minX = ring.map(\.x).min() ?? 0
        let maxX = ring.map(\.x).max() ?? 0
        let minZ = ring.map(\.z).min() ?? 0
        let maxZ = ring.map(\.z).max() ?? 0
        let spanX = maxX - minX
        let spanZ = maxZ - minZ
        let rise: Double
        let ridgeA: Vec3
        let ridgeB: Vec3
        if spanX >= spanZ {
            rise = (spanZ / 2) * Trig.tan(pitch)
            let midZ = (minZ + maxZ) / 2
            ridgeA = Vec3(x: minX, y: height + rise, z: midZ)
            ridgeB = Vec3(x: maxX, y: height + rise, z: midZ)
            let eaveSW = addVertex(Vec3(x: minX, y: height, z: minZ))
            let eaveSE = addVertex(Vec3(x: maxX, y: height, z: minZ))
            let eaveNW = addVertex(Vec3(x: minX, y: height, z: maxZ))
            let eaveNE = addVertex(Vec3(x: maxX, y: height, z: maxZ))
            let r0 = addVertex(ridgeA)
            let r1 = addVertex(ridgeB)
            faces.append(SiteMeshFace(a: eaveSW, b: eaveSE, c: r1, classification: .ceiling))
            faces.append(SiteMeshFace(a: eaveSW, b: r1, c: r0, classification: .ceiling))
            faces.append(SiteMeshFace(a: eaveNW, b: r0, c: r1, classification: .ceiling))
            faces.append(SiteMeshFace(a: eaveNW, b: r1, c: eaveNE, classification: .ceiling))
        } else {
            rise = (spanX / 2) * Trig.tan(pitch)
            let midX = (minX + maxX) / 2
            ridgeA = Vec3(x: midX, y: height + rise, z: minZ)
            ridgeB = Vec3(x: midX, y: height + rise, z: maxZ)
            let eaveSW = addVertex(Vec3(x: minX, y: height, z: minZ))
            let eaveSE = addVertex(Vec3(x: maxX, y: height, z: minZ))
            let eaveNW = addVertex(Vec3(x: minX, y: height, z: maxZ))
            let eaveNE = addVertex(Vec3(x: maxX, y: height, z: maxZ))
            let r0 = addVertex(ridgeA)
            let r1 = addVertex(ridgeB)
            faces.append(SiteMeshFace(a: eaveSW, b: eaveNW, c: r1, classification: .ceiling))
            faces.append(SiteMeshFace(a: eaveSW, b: r1, c: r0, classification: .ceiling))
            faces.append(SiteMeshFace(a: eaveSE, b: r0, c: r1, classification: .ceiling))
            faces.append(SiteMeshFace(a: eaveSE, b: r1, c: eaveNE, classification: .ceiling))
        }
        _ = rise
        return SiteMesh(vertices: vertices, faces: faces)
    }

    /// Places an aerial photo so its centre sits on the footprint and its width covers the footprint plus a margin.
    public static func underlayFit(
        footprint: [Vec3],
        pixelWidth: Int,
        pixelHeight: Int,
        imagePath: String,
        margin: Double = 4
    ) -> AerialUnderlay? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        let hull = footprint.isEmpty ? [Vec3(x: -4, y: 0, z: -4), Vec3(x: 4, y: 0, z: 4)] : footprint
        let minX = (hull.map(\.x).min() ?? 0) - margin
        let maxX = (hull.map(\.x).max() ?? 0) + margin
        let minZ = (hull.map(\.z).min() ?? 0) - margin
        let maxZ = (hull.map(\.z).max() ?? 0) + margin
        let width = max(maxX - minX, 1)
        let depth = max(maxZ - minZ, 1)
        let aspect = Double(pixelHeight) / Double(pixelWidth)
        let fittedWidth = max(width, depth / max(aspect, 0.05))
        return AerialUnderlay(
            imagePath: imagePath,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            center: Vec3(x: (minX + maxX) / 2, y: 0, z: (minZ + maxZ) / 2),
            yaw: 0,
            widthMeters: fittedWidth,
            heightMeters: fittedWidth * aspect
        )
    }

    public static func rotated(_ underlay: AerialUnderlay, yaw: Double) -> AerialUnderlay {
        var copy = underlay
        copy.yaw = yaw
        return copy
    }

    public static func scaled(_ underlay: AerialUnderlay, factor: Double) -> AerialUnderlay {
        var copy = underlay
        let scale = max(factor, 0.05)
        copy.widthMeters *= scale
        copy.heightMeters *= scale
        return copy
    }

    private static func closed(_ outline: [Vec3]) -> [Vec3] {
        guard let first = outline.first else { return [] }
        if let last = outline.last, abs(last.x - first.x) < 1e-6, abs(last.z - first.z) < 1e-6 {
            return outline
        }
        return outline + [first]
    }
}
