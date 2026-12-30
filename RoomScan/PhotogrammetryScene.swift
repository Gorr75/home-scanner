import SceneKit
import UIKit
import RoomScanCore

/// Draws the aligned photogrammetry mesh or point cloud in the yard view.
enum PhotogrammetryScene {
    static let rootName = "photogrammetry-root"

    static func add(
        to parent: SCNNode,
        mesh: PhotogrammetryMesh?,
        transform: SimilarityYaw,
        visible: Bool,
        opacity: Double
    ) {
        parent.childNode(withName: rootName, recursively: false)?.removeFromParentNode()
        guard visible, let mesh, !mesh.isEmpty else { return }
        let root = SCNNode()
        root.name = rootName
        root.opacity = CGFloat(min(1, max(0.05, opacity)))
        let aligned = mesh.applying(transform)
        for (index, submesh) in aligned.submeshes.enumerated() where submesh.indices.count >= 3 {
            root.addChildNode(meshNode(submesh, name: "photogrammetry-mesh:\(index)"))
        }
        if aligned.submeshes.allSatisfy({ $0.indices.isEmpty }), !aligned.points.isEmpty {
            root.addChildNode(cloudNode(aligned.points))
        }
        parent.addChildNode(root)
    }

    static func signature(site: PhotogrammetrySite?, visible: Bool, opacity: Double) -> String {
        guard visible, let site else { return "off" }
        return "\(site.importedAt.timeIntervalSince1970):\(site.transform.yaw):\(site.transform.scale):\(opacity)"
    }

    private static func meshNode(_ submesh: PhotogrammetrySubmesh, name: String) -> SCNNode {
        var vertices: [SCNVector3] = []
        var uvs: [CGPoint] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(submesh.indices.count)
        for index in submesh.indices {
            let vertexIndex = Int(index)
            guard submesh.vertices.indices.contains(vertexIndex) else { continue }
            let point = submesh.vertices[vertexIndex]
            vertices.append(SCNVector3(Float(point.x), Float(point.y), Float(point.z)))
            if submesh.uvs.indices.contains(vertexIndex) {
                let uv = submesh.uvs[vertexIndex]
                uvs.append(CGPoint(x: uv.x, y: 1 - uv.y))
            } else {
                uvs.append(.zero)
            }
            indices.append(UInt32(vertices.count - 1))
        }
        let source = SCNGeometrySource(vertices: vertices)
        let uvSource = SCNGeometrySource(textureCoordinates: uvs)
        let data = indices.withUnsafeBufferPointer { Data(buffer: $0) }
        let element = SCNGeometryElement(data: data, primitiveType: .triangles, primitiveCount: indices.count / 3, bytesPerIndex: 4)
        let geometry = SCNGeometry(sources: [source, uvSource], elements: [element])
        let material = SCNMaterial()
        if let texture = submesh.texture, let image = UIImage(data: texture) {
            material.diffuse.contents = image
            material.lightingModel = .constant
        } else {
            material.diffuse.contents = UIColor(red: 0.72, green: 0.7, blue: 0.64, alpha: 1)
        }
        material.isDoubleSided = true
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.name = name
        return node
    }

    private static func cloudNode(_ points: [ColoredPoint]) -> SCNNode {
        let root = SCNNode()
        root.name = "photogrammetry-cloud"
        let capped = points.count > 12_000 ? stride(from: 0, to: points.count, by: max(1, points.count / 12_000)).map { points[$0] } : points
        for point in capped {
            let sphere = SCNSphere(radius: 0.035)
            let material = SCNMaterial()
            material.diffuse.contents = UIColor(
                red: CGFloat(point.color.red) / 255,
                green: CGFloat(point.color.green) / 255,
                blue: CGFloat(point.color.blue) / 255,
                alpha: 1
            )
            material.lightingModel = .constant
            sphere.materials = [material]
            let node = SCNNode(geometry: sphere)
            node.position = SCNVector3(Float(point.position.x), Float(point.position.y), Float(point.position.z))
            root.addChildNode(node)
        }
        return root
    }
}
