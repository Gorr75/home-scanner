import Foundation

public enum PhotogrammetryAxis: String, Codable, Sendable, Equatable {
    /// glTF and the rest of Home Scanner: Y is up.
    case yUp
    /// WebODM georeferenced OBJ and PLY: X easting, Y northing, Z height.
    case zUp
}

public enum PhotogrammetryFormat: String, Codable, Sendable, Equatable {
    case glb
    case gltf
    case obj
    case ply
    case splat
}

/// One textured triangle range inside a photogrammetry mesh.
public struct PhotogrammetrySubmesh: Equatable, Sendable {
    public var vertices: [Vec3]
    public var uvs: [ImagePoint]
    public var indices: [UInt32]
    public var texture: Data?
    public var textureName: String?

    public init(
        vertices: [Vec3],
        uvs: [ImagePoint] = [],
        indices: [UInt32],
        texture: Data? = nil,
        textureName: String? = nil
    ) {
        self.vertices = vertices
        self.uvs = uvs
        self.indices = indices
        self.texture = texture
        self.textureName = textureName
    }

    public var triangleCount: Int { indices.count / 3 }
}

/// A drone mesh or point cloud in its file coordinates, before alignment.
public struct PhotogrammetryMesh: Equatable, Sendable {
    public var format: PhotogrammetryFormat
    public var axis: PhotogrammetryAxis
    public var submeshes: [PhotogrammetrySubmesh]
    public var points: [ColoredPoint]
    public var sourceName: String
    /// True when a Gaussian-splat PLY was read as a coloured point cloud.
    public var splatCloudOnly: Bool

    public init(
        format: PhotogrammetryFormat,
        axis: PhotogrammetryAxis,
        submeshes: [PhotogrammetrySubmesh] = [],
        points: [ColoredPoint] = [],
        sourceName: String,
        splatCloudOnly: Bool = false
    ) {
        self.format = format
        self.axis = axis
        self.submeshes = submeshes
        self.points = points
        self.sourceName = sourceName
        self.splatCloudOnly = splatCloudOnly
    }

    public var isEmpty: Bool {
        submeshes.allSatisfy { $0.indices.isEmpty } && points.isEmpty
    }

    public var triangleCount: Int {
        submeshes.reduce(0) { $0 + $1.triangleCount }
    }

    public var vertexCount: Int {
        let mesh = submeshes.reduce(0) { $0 + $1.vertices.count }
        return mesh + points.count
    }

    public var bounds: AABB? {
        let points = allPoints()
        guard let first = points.first else { return nil }
        var box = AABB(min: first, max: first)
        for point in points.dropFirst() {
            box = box.union(AABB(min: point, max: point))
        }
        return box
    }

    public func allPoints() -> [Vec3] {
        var items: [Vec3] = []
        for submesh in submeshes {
            items.append(contentsOf: submesh.vertices)
        }
        items.append(contentsOf: points.map(\.position))
        return items
    }

    /// Sample vertices for alignment. Caps the count so ICP stays interactive.
    public func samplePoints(limit: Int = 2_500) -> [Vec3] {
        let source = allPoints()
        guard source.count > limit, limit > 0 else { return source }
        let step = Double(source.count) / Double(limit)
        return (0..<limit).map { source[min(source.count - 1, Int(Double($0) * step))] }
    }

    public func applying(_ transform: SimilarityYaw) -> PhotogrammetryMesh {
        var copy = self
        copy.submeshes = submeshes.map { submesh in
            var next = submesh
            next.vertices = submesh.vertices.map { transform.applying($0) }
            return next
        }
        copy.points = points.map { point in
            ColoredPoint(position: transform.applying(point.position), color: point.color)
        }
        return copy
    }

    /// Converts Z-up GIS coordinates into the app's Y-up space.
    public func yUp() -> PhotogrammetryMesh {
        guard axis == .zUp else { return self }
        var copy = self
        copy.axis = .yUp
        copy.submeshes = submeshes.map { submesh in
            var next = submesh
            next.vertices = submesh.vertices.map { Vec3(x: $0.x, y: $0.z, z: $0.y) }
            return next
        }
        copy.points = points.map { point in
            ColoredPoint(
                position: Vec3(x: point.position.x, y: point.position.z, z: point.position.y),
                color: point.color
            )
        }
        return copy
    }

    /// Drops triangles so SceneKit can draw a house-sized mesh.
    public func display(maxTriangles: Int = 80_000) -> PhotogrammetryMesh {
        guard triangleCount > maxTriangles, maxTriangles > 0 else { return self }
        var copy = self
        let ratio = Double(maxTriangles) / Double(triangleCount)
        copy.submeshes = submeshes.map { submesh in
            let keep = max(1, Int((Double(submesh.triangleCount) * ratio).rounded()))
            guard submesh.triangleCount > keep else { return submesh }
            var indices: [UInt32] = []
            indices.reserveCapacity(keep * 3)
            let step = Double(submesh.triangleCount) / Double(keep)
            for item in 0..<keep {
                let triangle = min(submesh.triangleCount - 1, Int(Double(item) * step))
                let base = triangle * 3
                indices.append(submesh.indices[base])
                indices.append(submesh.indices[base + 1])
                indices.append(submesh.indices[base + 2])
            }
            var next = submesh
            next.indices = indices
            return next
        }
        if copy.points.count > 60_000 {
            let step = Double(copy.points.count) / 60_000
            copy.points = (0..<60_000).map { copy.points[min(copy.points.count - 1, Int(Double($0) * step))] }
        }
        return copy
    }

    public func encodeDisplay() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(DisplayRecord(self))
    }

    public static func decodeDisplay(_ data: Data) throws -> PhotogrammetryMesh {
        try JSONDecoder().decode(DisplayRecord.self, from: data).mesh
    }

    private struct DisplayRecord: Codable {
        var format: PhotogrammetryFormat
        var axis: PhotogrammetryAxis
        var sourceName: String
        var splatCloudOnly: Bool
        var submeshes: [SubmeshRecord]
        var points: [PointRecord]

        init(_ mesh: PhotogrammetryMesh) {
            format = mesh.format
            axis = mesh.axis
            sourceName = mesh.sourceName
            splatCloudOnly = mesh.splatCloudOnly
            submeshes = mesh.submeshes.map(SubmeshRecord.init)
            points = mesh.points.map { PointRecord(x: $0.position.x, y: $0.position.y, z: $0.position.z, r: $0.color.red, g: $0.color.green, b: $0.color.blue) }
        }

        var mesh: PhotogrammetryMesh {
            PhotogrammetryMesh(
                format: format,
                axis: axis,
                submeshes: submeshes.map(\.submesh),
                points: points.map {
                    ColoredPoint(
                        position: Vec3(x: $0.x, y: $0.y, z: $0.z),
                        color: PointColor(red: $0.r, green: $0.g, blue: $0.b)
                    )
                },
                sourceName: sourceName,
                splatCloudOnly: splatCloudOnly
            )
        }
    }

    private struct SubmeshRecord: Codable {
        var vertices: [Vec3]
        var uvs: [ImagePoint]
        var indices: [UInt32]
        var texture: Data?
        var textureName: String?

        init(_ submesh: PhotogrammetrySubmesh) {
            vertices = submesh.vertices
            uvs = submesh.uvs
            indices = submesh.indices
            texture = submesh.texture
            textureName = submesh.textureName
        }

        var submesh: PhotogrammetrySubmesh {
            PhotogrammetrySubmesh(vertices: vertices, uvs: uvs, indices: indices, texture: texture, textureName: textureName)
        }
    }

    private struct PointRecord: Codable {
        var x: Double
        var y: Double
        var z: Double
        var r: UInt8
        var g: UInt8
        var b: UInt8
    }
}

extension PhotogrammetryMesh {
    /// Axis-aligned footprint on the ground plane, used when ICP has no exterior mesh.
    public func footprint() -> [Vec3] {
        guard let box = bounds else { return [] }
        return [
            Vec3(x: box.min.x, y: 0, z: box.min.z),
            Vec3(x: box.max.x, y: 0, z: box.min.z),
            Vec3(x: box.max.x, y: 0, z: box.max.z),
            Vec3(x: box.min.x, y: 0, z: box.max.z)
        ]
    }
}
