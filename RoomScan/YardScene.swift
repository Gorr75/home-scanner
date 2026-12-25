import SceneKit
import UIKit
import RoomScanCore

/// Draws yard cameras, faint view cones, detection markers, and season materials.
enum YardScene {
    static let rootName = "yard-root"

    static func apply(
        to parent: SCNNode,
        cameras: [YardCameraPin],
        markers: [YardDetectionMarker],
        selectedCameraID: UUID?,
        editing: Bool,
        look: YardSeasonLook,
        paused: Bool
    ) {
        parent.childNode(withName: rootName, recursively: false)?.removeFromParentNode()
        let root = SCNNode()
        root.name = rootName
        for camera in cameras {
            root.addChildNode(cameraNode(camera, selected: camera.id == selectedCameraID, editing: editing))
        }
        if !paused {
            for marker in markers where marker.opacity > 0.02 {
                root.addChildNode(markerNode(marker))
            }
        }
        parent.addChildNode(root)
        paintSeason(on: parent, look: look)
    }

    static func paintSeason(on parent: SCNNode, look: YardSeasonLook) {
        parent.enumerateChildNodes { node, _ in
            guard let name = node.name else { return }
            if name == "exterior-ground" {
                node.geometry?.firstMaterial?.diffuse.contents = UIColor(
                    red: look.groundRed,
                    green: look.groundGreen,
                    blue: look.groundBlue,
                    alpha: 1
                )
            } else if name == "exterior-vegetation" {
                node.geometry?.firstMaterial?.diffuse.contents = UIColor(
                    red: look.vegetationRed,
                    green: look.vegetationGreen,
                    blue: look.vegetationBlue,
                    alpha: 1
                )
            }
        }
        parent.childNode(withName: "yard-snow", recursively: true)?.removeFromParentNode()
        guard look.snowCover > 0.02, let exterior = parent.childNode(withName: "exterior-root", recursively: false) else {
            return
        }
        let snow = SCNNode()
        snow.name = "yard-snow"
        if let ground = exterior.childNode(withName: "exterior-ground", recursively: false)?.clone() {
            tintSnow(ground, cover: look.snowCover)
            ground.position.y += 0.03
            snow.addChildNode(ground)
        }
        if let roof = exterior.childNode(withName: "exterior-roof", recursively: false)?.clone() {
            tintSnow(roof, cover: look.snowCover)
            roof.position.y += 0.04
            snow.addChildNode(roof)
        }
        if snow.childNodes.isEmpty, let mesh = exterior.childNode(withName: "exterior-mesh", recursively: false)?.clone() {
            tintSnow(mesh, cover: look.snowCover * 0.7)
            mesh.position.y += 0.03
            snow.addChildNode(mesh)
        }
        exterior.addChildNode(snow)
    }

    static func cameraID(in node: SCNNode) -> UUID? {
        namedID(in: node, prefix: "yard-camera:")
    }

    static func markerID(in node: SCNNode) -> String? {
        var current: SCNNode? = node
        while let cursor = current {
            if let name = cursor.name, name.hasPrefix("yard-marker:") {
                return String(name.dropFirst("yard-marker:".count))
            }
            current = cursor.parent
        }
        return nil
    }

    static func handleKind(in node: SCNNode) -> (UUID, String)? {
        var current: SCNNode? = node
        while let cursor = current {
            if let name = cursor.name, name.hasPrefix("yard-handle:") {
                let parts = name.split(separator: ":")
                if parts.count == 3, let id = UUID(uuidString: String(parts[1])) {
                    return (id, String(parts[2]))
                }
            }
            current = cursor.parent
        }
        return nil
    }

    private static func cameraNode(_ camera: YardCameraPin, selected: Bool, editing: Bool) -> SCNNode {
        let pin = camera.clamped()
        let root = SCNNode()
        root.name = "yard-camera:\(pin.id.uuidString)"
        let body = SCNSphere(radius: 0.16)
        let material = SCNMaterial()
        material.diffuse.contents = selected
            ? UIColor(red: 0.95, green: 0.78, blue: 0.32, alpha: 1)
            : UIColor(red: 0.35, green: 0.55, blue: 0.78, alpha: 1)
        material.lightingModel = .constant
        body.materials = [material]
        let bodyNode = SCNNode(geometry: body)
        bodyNode.position = SCNVector3(Float(pin.position.x), Float(max(pin.position.y, 0.2)), Float(pin.position.z))
        root.addChildNode(bodyNode)

        if editing || selected {
            root.addChildNode(coneNode(pin))
            if selected {
                root.addChildNode(handleNode(pin, kind: "heading", at: YardCameraCone.headingHandle(camera: pin)))
                root.addChildNode(handleNode(pin, kind: "range", at: YardCameraCone.rangeHandle(camera: pin)))
                root.addChildNode(handleNode(pin, kind: "fov", at: YardCameraCone.fieldOfViewHandle(camera: pin, side: 1)))
            }
        }
        return root
    }

    private static func coneNode(_ camera: YardCameraPin) -> SCNNode {
        let points = YardCameraCone.polygon(camera: camera)
        var vertices: [SCNVector3] = []
        var indices: [UInt32] = []
        for point in points {
            vertices.append(SCNVector3(Float(point.x), Float(point.y), Float(point.z)))
        }
        if vertices.count >= 3 {
            for index in 1..<(vertices.count - 1) {
                indices.append(0)
                indices.append(UInt32(index))
                indices.append(UInt32(index + 1))
            }
        }
        let source = SCNGeometrySource(vertices: vertices)
        let data = indices.withUnsafeBufferPointer { Data(buffer: $0) }
        let element = SCNGeometryElement(data: data, primitiveType: .triangles, primitiveCount: indices.count / 3, bytesPerIndex: 4)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(red: 0.45, green: 0.7, blue: 0.95, alpha: 0.16)
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.transparency = 0.16
        material.writesToDepthBuffer = false
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.name = "yard-cone"
        return node
    }

    private static func handleNode(_ camera: YardCameraPin, kind: String, at point: Vec3) -> SCNNode {
        let sphere = SCNSphere(radius: 0.14)
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(red: 0.98, green: 0.86, blue: 0.4, alpha: 1)
        material.lightingModel = .constant
        sphere.materials = [material]
        let node = SCNNode(geometry: sphere)
        node.position = SCNVector3(Float(point.x), Float(point.y), Float(point.z))
        node.name = "yard-handle:\(camera.id.uuidString):\(kind)"
        return node
    }

    private static func markerNode(_ marker: YardDetectionMarker) -> SCNNode {
        let root = SCNNode()
        root.name = "yard-marker:\(marker.id)"
        let color: UIColor
        let geometry: SCNGeometry
        switch marker.kind {
        case .person:
            color = UIColor(red: 0.95, green: 0.82, blue: 0.45, alpha: CGFloat(marker.opacity))
            let body = SCNCapsule(capRadius: 0.12, height: 0.7)
            geometry = body
        case .vehicle:
            color = UIColor(red: 0.55, green: 0.7, blue: 0.9, alpha: CGFloat(marker.opacity))
            geometry = SCNBox(width: 0.7, height: 0.32, length: 1.3, chamferRadius: 0.06)
        case .animal:
            color = UIColor(red: 0.72, green: 0.55, blue: 0.35, alpha: CGFloat(marker.opacity))
            geometry = SCNBox(width: 0.28, height: 0.28, length: 0.55, chamferRadius: 0.08)
        }
        let material = SCNMaterial()
        material.diffuse.contents = color
        material.lightingModel = .constant
        material.transparency = CGFloat(marker.opacity)
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        let height: Float = marker.kind == .person ? 0.4 : 0.2
        node.position = SCNVector3(Float(marker.position.x), height, Float(marker.position.z))
        root.addChildNode(node)
        return root
    }

    private static func tintSnow(_ node: SCNNode, cover: Double) {
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(white: 0.95, alpha: CGFloat(min(0.85, 0.25 + cover * 0.6)))
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.transparency = CGFloat(min(0.9, cover))
        node.geometry?.materials = [material]
        node.name = (node.name ?? "snow") + "-cover"
    }

    private static func namedID(in node: SCNNode, prefix: String) -> UUID? {
        var current: SCNNode? = node
        while let cursor = current {
            if let name = cursor.name, name.hasPrefix(prefix) {
                return UUID(uuidString: String(name.dropFirst(prefix.count)))
            }
            current = cursor.parent
        }
        return nil
    }
}
