import SceneKit
import UIKit
import RoomScanCore

/// Draws the aligned exterior mesh, photo textures, and aerial underlay into a SceneKit model node.
enum ExteriorScene {
    static func add(
        to parent: SCNNode,
        home: Home,
        mesh: SiteMesh?,
        store: HomeStore,
        visible: Bool
    ) {
        parent.childNode(withName: "exterior-root", recursively: false)?.removeFromParentNode()
        guard visible, let exterior = home.exterior else { return }
        let root = SCNNode()
        root.name = "exterior-root"
        if let mesh, !mesh.isEmpty {
            let aligned = SiteMeshSurveyor.classified(mesh.transformed(by: exterior.rigid))
            root.addChildNode(meshNode(aligned.faces(classifiedAs: [.floor]), name: "exterior-ground", color: UIColor(red: 0.45, green: 0.52, blue: 0.38, alpha: 1)))
            root.addChildNode(meshNode(aligned.faces(classifiedAs: [.vegetation]), name: "exterior-vegetation", color: UIColor(red: 0.32, green: 0.48, blue: 0.28, alpha: 1)))
            root.addChildNode(meshNode(aligned.faces(classifiedAs: [.ceiling]), name: "exterior-roof", color: UIColor(red: 0.55, green: 0.42, blue: 0.36, alpha: 1)))
            let rest = aligned.faces(classifiedAs: [.wall, .window, .door, .table, .seat, .none])
            if !rest.isEmpty {
                root.addChildNode(meshNode(rest, name: "exterior-mesh", color: UIColor(red: 0.62, green: 0.64, blue: 0.58, alpha: 1)))
            }
        } else if !exterior.alignedWalls.isEmpty {
            for wall in exterior.alignedWalls {
                root.addChildNode(wallNode(wall))
            }
        }
        for texture in exterior.textures {
            guard let surface = exterior.alignedSurfaces.first(where: { $0.id == texture.surfaceId }),
                  surface.corners.count == 4,
                  texture.corners.count == 4,
                  let data = store.textureData(homeId: home.id, relative: texture.imagePath),
                  let image = UIImage(data: data) else { continue }
            root.addChildNode(texturedQuad(surface.corners, image: image, imageCorners: texture.corners, name: texture.surfaceId))
        }
        if let underlay = exterior.underlay,
           let data = store.mediaData(homeId: home.id, relative: underlay.imagePath),
           let image = UIImage(data: data) {
            root.addChildNode(underlayNode(underlay, image: image))
        }
        parent.addChildNode(root)
    }

    static func signature(home: Home?, visible: Bool) -> String {
        guard visible, let home, let exterior = home.exterior else { return "off" }
        return "\(exterior.capturedAt.timeIntervalSince1970):\(exterior.transform.yaw):\(exterior.transform.translation.x):\(exterior.textures.count):\(exterior.underlay?.widthMeters ?? 0)"
    }

    private static func meshNode(_ mesh: SiteMesh, name: String, color: UIColor) -> SCNNode {
        var vertices: [SCNVector3] = []
        var indices: [UInt32] = []
        for face in mesh.faces {
            guard mesh.vertices.indices.contains(face.a),
                  mesh.vertices.indices.contains(face.b),
                  mesh.vertices.indices.contains(face.c) else { continue }
            let base = UInt32(vertices.count)
            for index in [face.a, face.b, face.c] {
                let point = mesh.vertices[index]
                vertices.append(SCNVector3(Float(point.x), Float(point.y), Float(point.z)))
            }
            indices.append(contentsOf: [base, base + 1, base + 2])
        }
        let source = SCNGeometrySource(vertices: vertices)
        let data = indices.withUnsafeBufferPointer { Data(buffer: $0) }
        let element = SCNGeometryElement(data: data, primitiveType: .triangles, primitiveCount: max(indices.count / 3, 0), bytesPerIndex: 4)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = color
        material.isDoubleSided = true
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.name = name
        node.isHidden = mesh.isEmpty
        return node
    }

    private static func wallNode(_ wall: WallSegment) -> SCNNode {
        let dx = wall.end.x - wall.start.x
        let dz = wall.end.z - wall.start.z
        let length = (dx * dx + dz * dz).squareRoot()
        let box = SCNBox(
            width: CGFloat(max(length, 0.05)),
            height: CGFloat(max(wall.height, 0.1)),
            length: CGFloat(max(wall.thickness, 0.08)),
            chamferRadius: 0
        )
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(red: 0.86, green: 0.82, blue: 0.74, alpha: 1)
        box.materials = [material]
        let node = SCNNode(geometry: box)
        node.position = SCNVector3(
            Float((wall.start.x + wall.end.x) / 2),
            Float(wall.start.y + wall.height / 2),
            Float((wall.start.z + wall.end.z) / 2)
        )
        node.eulerAngles.y = -Float(atan2(dz, dx))
        return node
    }

    private static func texturedQuad(_ corners: [Vec3], image: UIImage, imageCorners: [ImagePoint], name: UUID) -> SCNNode {
        let vertices = corners.map { SCNVector3(Float($0.x), Float($0.y), Float($0.z)) }
        let coordinates = imageCorners.map { CGPoint(x: $0.x, y: 1 - $0.y) }
        let vertexSource = SCNGeometrySource(vertices: vertices)
        let uvSource = SCNGeometrySource(textureCoordinates: coordinates)
        let indices: [UInt32] = [0, 1, 2, 0, 2, 3]
        let indexData = indices.withUnsafeBufferPointer { Data(buffer: $0) }
        let element = SCNGeometryElement(data: indexData, primitiveType: .triangles, primitiveCount: 2, bytesPerIndex: 4)
        let geometry = SCNGeometry(sources: [vertexSource, uvSource], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = image
        material.lightingModel = .constant
        material.isDoubleSided = true
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.name = "exterior-texture:\(name.uuidString)"
        return node
    }

    private static func underlayNode(_ underlay: AerialUnderlay, image: UIImage) -> SCNNode {
        let plane = SCNPlane(width: CGFloat(underlay.widthMeters), height: CGFloat(underlay.heightMeters))
        let material = SCNMaterial()
        material.diffuse.contents = image
        material.isDoubleSided = true
        plane.materials = [material]
        let node = SCNNode(geometry: plane)
        node.eulerAngles.x = -.pi / 2
        node.eulerAngles.y = Float(-underlay.yaw)
        node.position = SCNVector3(Float(underlay.center.x), Float(underlay.center.y) - 0.04, Float(underlay.center.z))
        node.name = "exterior-underlay"
        return node
    }
}
