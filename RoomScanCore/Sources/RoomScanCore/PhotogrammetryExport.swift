import Foundation

/// Optional bake of the aligned photogrammetry mesh into a GLB.
public enum PhotogrammetryExport {
    public static func glb(mesh: PhotogrammetryMesh, transform: SimilarityYaw) -> Data {
        let aligned = mesh.applying(transform)
        var primitives: [GLBPrimitive] = []
        for submesh in aligned.submeshes where submesh.indices.count >= 3 {
            primitives.append(GLBPrimitive(
                mesh: triangleMesh(submesh),
                color: [0.72, 0.7, 0.64, 1],
                roughness: 0.92,
                name: "photogrammetry"
            ))
        }
        if primitives.isEmpty, !aligned.points.isEmpty {
            primitives.append(GLBPrimitive(
                mesh: pointMesh(aligned.points),
                color: [0.72, 0.7, 0.64, 1],
                roughness: 1,
                name: "photogrammetry"
            ))
        }
        return GLBEncoder.encode(primitives: primitives, textured: [])
    }

    static func triangleMeshPublic(_ submesh: PhotogrammetrySubmesh) -> TriangleMesh {
        triangleMesh(submesh)
    }

    private static func triangleMesh(_ submesh: PhotogrammetrySubmesh) -> TriangleMesh {
        var mesh = TriangleMesh()
        var index = 0
        while index + 2 < submesh.indices.count {
            let ia = Int(submesh.indices[index])
            let ib = Int(submesh.indices[index + 1])
            let ic = Int(submesh.indices[index + 2])
            if submesh.vertices.indices.contains(ia),
               submesh.vertices.indices.contains(ib),
               submesh.vertices.indices.contains(ic) {
                let a = submesh.vertices[ia]
                let b = submesh.vertices[ib]
                let c = submesh.vertices[ic]
                let normal = (b - a).cross(c - a).normalized(fallback: Vec3(x: 0, y: 1, z: 0))
                appendTriangle(&mesh, a, b, c, normal: normal)
            }
            index += 3
        }
        return mesh
    }

    private static func pointMesh(_ points: [ColoredPoint]) -> TriangleMesh {
        var mesh = TriangleMesh()
        for point in points.prefix(8_000) {
            let p = point.position
            let s = 0.04
            appendTriangle(
                &mesh,
                Vec3(x: p.x - s, y: p.y, z: p.z - s),
                Vec3(x: p.x + s, y: p.y, z: p.z - s),
                Vec3(x: p.x, y: p.y + s, z: p.z + s),
                normal: Vec3(x: 0, y: 1, z: 0)
            )
        }
        return mesh
    }

    private static func appendTriangle(_ mesh: inout TriangleMesh, _ a: Vec3, _ b: Vec3, _ c: Vec3, normal: Vec3) {
        let base = UInt32(mesh.positions.count / 3)
        for point in [a, b, c] {
            mesh.positions.append(Float(point.x))
            mesh.positions.append(Float(point.y))
            mesh.positions.append(Float(point.z))
            mesh.normals.append(Float(normal.x))
            mesh.normals.append(Float(normal.y))
            mesh.normals.append(Float(normal.z))
        }
        mesh.indices.append(contentsOf: [base, base + 1, base + 2])
    }
}
