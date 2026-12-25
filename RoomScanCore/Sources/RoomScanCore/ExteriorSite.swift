import Foundation

public enum ExteriorSource: String, Codable, Sendable, Equatable {
    case lidar
    case blueprint
}

public enum ExteriorSurfaceKind: String, Codable, Sendable, Equatable {
    case facade
    case roof
    case ground
}

/// One facade, roof, or ground face that a photo can cover.
public struct ExteriorSurface: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var kind: ExteriorSurfaceKind
    public var title: String
    /// Bottom-left, bottom-right, top-right, top-left in exterior scan space.
    public var corners: [Vec3]

    public init(id: UUID, kind: ExteriorSurfaceKind, title: String, corners: [Vec3]) {
        self.id = id
        self.kind = kind
        self.title = title
        self.corners = corners
    }
}

/// A photo projected onto one exterior surface. Image bytes live beside the home.
public struct ExteriorTexture: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var surfaceId: UUID
    public var kind: ExteriorSurfaceKind
    public var imagePath: String
    public var corners: [ImagePoint]
    public var metadata: PhotoMetadataRecord?

    public init(
        id: UUID,
        surfaceId: UUID,
        kind: ExteriorSurfaceKind,
        imagePath: String,
        corners: [ImagePoint],
        metadata: PhotoMetadataRecord? = nil
    ) {
        self.id = id
        self.surfaceId = surfaceId
        self.kind = kind
        self.imagePath = imagePath
        self.corners = corners
        self.metadata = metadata
    }
}

/// Codable copy of PhotoMetadata so a texture can remember GPS and gimbal pitch.
public struct PhotoMetadataRecord: Codable, Equatable, Sendable {
    public var latitude: Double?
    public var longitude: Double?
    public var altitudeMeters: Double?
    public var headingDegrees: Double?
    public var pitchDegrees: Double?
    public var relativeAltitudeMeters: Double?
    public var focalLengthMillimeters: Double?
    public var focalLength35mm: Double?
    public var gimbalYawDegrees: Double?

    public init(_ metadata: PhotoMetadata) {
        latitude = metadata.latitude
        longitude = metadata.longitude
        altitudeMeters = metadata.altitudeMeters
        headingDegrees = metadata.headingDegrees
        pitchDegrees = metadata.pitchDegrees
        relativeAltitudeMeters = metadata.relativeAltitudeMeters
        focalLengthMillimeters = metadata.focalLengthMillimeters
        focalLength35mm = metadata.focalLength35mm
        gimbalYawDegrees = metadata.gimbalYawDegrees
    }

    public var metadata: PhotoMetadata {
        PhotoMetadata(
            latitude: latitude,
            longitude: longitude,
            altitudeMeters: altitudeMeters,
            headingDegrees: headingDegrees,
            pitchDegrees: pitchDegrees,
            relativeAltitudeMeters: relativeAltitudeMeters,
            focalLengthMillimeters: focalLengthMillimeters,
            focalLength35mm: focalLength35mm,
            gimbalYawDegrees: gimbalYawDegrees
        )
    }
}

/// Top-down aerial or drone photo laid on the ground under the footprint.
public struct AerialUnderlay: Codable, Equatable, Sendable {
    public var imagePath: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var center: Vec3
    public var yaw: Double
    public var widthMeters: Double
    public var heightMeters: Double

    public init(
        imagePath: String,
        pixelWidth: Int,
        pixelHeight: Int,
        center: Vec3,
        yaw: Double,
        widthMeters: Double,
        heightMeters: Double
    ) {
        self.imagePath = imagePath
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.center = center
        self.yaw = yaw
        self.widthMeters = widthMeters
        self.heightMeters = heightMeters
    }
}

/// Blueprint fallback: a traced outline extruded to a wall height and roof pitch.
public struct BlueprintShell: Codable, Equatable, Sendable {
    public var imagePath: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var metersPerPixel: Double
    public var outline: [Vec3]
    public var wallHeight: Double
    public var roofPitchDegrees: Double

    public init(
        imagePath: String,
        pixelWidth: Int,
        pixelHeight: Int,
        metersPerPixel: Double,
        outline: [Vec3],
        wallHeight: Double,
        roofPitchDegrees: Double
    ) {
        self.imagePath = imagePath
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.metersPerPixel = metersPerPixel
        self.outline = outline
        self.wallHeight = wallHeight
        self.roofPitchDegrees = roofPitchDegrees
    }
}

/// Outdoor capture stored on the home. Optional so older `home.json` files stay valid.
public struct ExteriorSite: Codable, Equatable, Sendable {
    public var source: ExteriorSource
    public var capturedAt: Date
    /// Rigid move from exterior scan space onto the aligned indoor home.
    public var transform: RigidYawRecord
    public var sharesWorldMap: Bool
    public var mesh: String?
    public var glb: String?
    public var usdz: String?
    public var pointCloud: String?
    public var walls: [WallSegment]
    public var footprint: [Vec3]
    public var surfaces: [ExteriorSurface]
    public var textures: [ExteriorTexture]
    public var underlay: AerialUnderlay?
    public var blueprint: BlueprintShell?

    public init(
        source: ExteriorSource,
        capturedAt: Date = Date(),
        transform: RigidYawRecord = .identity,
        sharesWorldMap: Bool = false,
        mesh: String? = nil,
        glb: String? = nil,
        usdz: String? = nil,
        pointCloud: String? = nil,
        walls: [WallSegment] = [],
        footprint: [Vec3] = [],
        surfaces: [ExteriorSurface] = [],
        textures: [ExteriorTexture] = [],
        underlay: AerialUnderlay? = nil,
        blueprint: BlueprintShell? = nil
    ) {
        self.source = source
        self.capturedAt = capturedAt
        self.transform = transform
        self.sharesWorldMap = sharesWorldMap
        self.mesh = mesh
        self.glb = glb
        self.usdz = usdz
        self.pointCloud = pointCloud
        self.walls = walls
        self.footprint = footprint
        self.surfaces = surfaces
        self.textures = textures
        self.underlay = underlay
        self.blueprint = blueprint
    }

    public var rigid: RigidYaw { transform.rigid }

    public var alignedWalls: [WallSegment] {
        walls.map { wall in
            var copy = wall
            copy.start = rigid.applying(wall.start)
            copy.end = rigid.applying(wall.end)
            return copy
        }
    }

    public var alignedFootprint: [Vec3] {
        footprint.map { rigid.applying($0) }
    }

    public var alignedSurfaces: [ExteriorSurface] {
        surfaces.map { surface in
            var copy = surface
            copy.corners = surface.corners.map { rigid.applying($0) }
            return copy
        }
    }
}

/// Codable yaw + translation. `RigidYaw` itself is not Codable.
public struct RigidYawRecord: Codable, Equatable, Sendable {
    public var yaw: Double
    public var translation: Vec3

    public init(yaw: Double, translation: Vec3) {
        self.yaw = yaw
        self.translation = translation
    }

    public init(_ rigid: RigidYaw) {
        yaw = rigid.yaw
        translation = rigid.translation
    }

    public static let identity = RigidYawRecord(yaw: 0, translation: .zero)

    public var rigid: RigidYaw {
        RigidYaw(yaw: yaw, translation: translation)
    }
}

extension ExteriorSite {
    /// Surfaces a photo can cover: facade walls, roof quads, and the ground footprint.
    public static func surfaces(walls: [WallSegment], roof: SiteMesh, footprint: [Vec3]) -> [ExteriorSurface] {
        var items: [ExteriorSurface] = []
        for (index, wall) in walls.enumerated() where wall.length > 0.2 {
            items.append(ExteriorSurface(
                id: wall.id,
                kind: .facade,
                title: "Facade \(index + 1)",
                corners: SurfaceFrame.wallCorners(wall, lift: 0)
            ))
        }
        if let roofQuad = roofQuad(roof) {
            items.append(ExteriorSurface(
                id: UUID(),
                kind: .roof,
                title: "Roof",
                corners: roofQuad
            ))
        }
        if footprint.count >= 3 {
            let box = footprintBounds(footprint)
            items.append(ExteriorSurface(
                id: UUID(),
                kind: .ground,
                title: "Ground",
                corners: [
                    Vec3(x: box.minX, y: 0, z: box.maxZ),
                    Vec3(x: box.maxX, y: 0, z: box.maxZ),
                    Vec3(x: box.maxX, y: 0, z: box.minZ),
                    Vec3(x: box.minX, y: 0, z: box.minZ)
                ]
            ))
        }
        return items
    }

    private static func roofQuad(_ roof: SiteMesh) -> [Vec3]? {
        guard !roof.vertices.isEmpty else { return nil }
        let minX = roof.vertices.map(\.x).min() ?? 0
        let maxX = roof.vertices.map(\.x).max() ?? 0
        let minZ = roof.vertices.map(\.z).min() ?? 0
        let maxZ = roof.vertices.map(\.z).max() ?? 0
        let y = roof.vertices.map(\.y).reduce(0, +) / Double(roof.vertices.count)
        return [
            Vec3(x: minX, y: y, z: maxZ),
            Vec3(x: maxX, y: y, z: maxZ),
            Vec3(x: maxX, y: y, z: minZ),
            Vec3(x: minX, y: y, z: minZ)
        ]
    }

    private static func footprintBounds(_ points: [Vec3]) -> (minX: Double, maxX: Double, minZ: Double, maxZ: Double) {
        (
            points.map(\.x).min() ?? 0,
            points.map(\.x).max() ?? 0,
            points.map(\.z).min() ?? 0,
            points.map(\.z).max() ?? 0
        )
    }
}
