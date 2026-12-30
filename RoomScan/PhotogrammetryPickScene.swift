import SceneKit
import SwiftUI
import RoomScanCore

struct PhotogrammetryPickScene: UIViewRepresentable {
    var home: Home
    var mesh: PhotogrammetryMesh?
    var transform: SimilarityYaw
    var pickingSource: Bool
    var onPick: (Vec3, Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = UIColor(Theme.charcoal)
        view.allowsCameraControl = true
        view.autoenablesDefaultLighting = true
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.parent = self
        let scene = SCNScene()
        let model = SCNNode()
        model.name = "pick-model"
        PhotogrammetryScene.add(to: model, mesh: mesh, transform: transform, visible: true, opacity: pickingSource ? 1 : 0.35)
        addHouseHint(to: model)
        scene.rootNode.addChildNode(model)
        view.scene = scene
    }

    private func addHouseHint(to parent: SCNNode) {
        for wall in home.exterior?.alignedWalls ?? [] {
            let dx = wall.end.x - wall.start.x
            let dz = wall.end.z - wall.start.z
            let length = (dx * dx + dz * dz).squareRoot()
            let box = SCNBox(width: CGFloat(max(length, 0.05)), height: CGFloat(max(wall.height, 0.1)), length: 0.08, chamferRadius: 0)
            let material = SCNMaterial()
            material.diffuse.contents = UIColor(white: 0.85, alpha: pickingSource ? 0.25 : 0.9)
            box.materials = [material]
            let node = SCNNode(geometry: box)
            node.name = "house-wall"
            node.position = SCNVector3(
                Float((wall.start.x + wall.end.x) / 2),
                Float(wall.start.y + wall.height / 2),
                Float((wall.start.z + wall.end.z) / 2)
            )
            node.eulerAngles.y = -Float(atan2(dz, dx))
            parent.addChildNode(node)
        }
        if home.exterior == nil {
            for room in home.rooms {
                for wall in room.floorPlan.walls {
                    let dx = wall.end.x - wall.start.x
                    let dz = wall.end.z - wall.start.z
                    let length = (dx * dx + dz * dz).squareRoot()
                    let box = SCNBox(width: CGFloat(max(length, 0.05)), height: CGFloat(max(wall.height, 0.1)), length: 0.08, chamferRadius: 0)
                    box.firstMaterial?.diffuse.contents = UIColor(white: 0.85, alpha: pickingSource ? 0.25 : 0.9)
                    let node = SCNNode(geometry: box)
                    node.name = "house-wall"
                    node.position = SCNVector3(
                        Float((wall.start.x + wall.end.x) / 2),
                        Float(wall.height / 2),
                        Float((wall.start.z + wall.end.z) / 2)
                    )
                    node.eulerAngles.y = -Float(atan2(dz, dx))
                    parent.addChildNode(node)
                }
            }
        }
    }

    final class Coordinator: NSObject {
        var parent: PhotogrammetryPickScene

        init(parent: PhotogrammetryPickScene) {
            self.parent = parent
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let point = gesture.location(in: view)
            let hits = view.hitTest(point, options: [SCNHitTestOption.searchMode: SCNHitTestSearchMode.all.rawValue])
            if parent.pickingSource {
                if let hit = hits.first(where: { ($0.node.name ?? "").hasPrefix("photogrammetry") || ($0.node.parent?.name ?? "").hasPrefix("photogrammetry") }) {
                    let location = hit.worldCoordinates
                    parent.onPick(Vec3(x: Double(location.x), y: Double(location.y), z: Double(location.z)), true)
                }
            } else if let hit = hits.first(where: { $0.node.name == "house-wall" }) ?? hits.first {
                let location = hit.worldCoordinates
                parent.onPick(Vec3(x: Double(location.x), y: Double(location.y), z: Double(location.z)), false)
            }
        }
    }
}
