import SceneKit
import UIKit
import RoomScanCore

/// Pulsing marker drawn on the 3D model when search or a locate question finds an item.
enum ItemPulse {
    static let nodeName = "item-pulse"

    static func replace(in scene: SCNScene, at position: Vec3?, token: Int) {
        scene.rootNode.childNode(withName: nodeName, recursively: false)?.removeFromParentNode()
        guard let position, token > 0 else { return }
        let root = SCNNode()
        root.name = nodeName
        root.position = SCNVector3(Float(position.x), Float(position.y), Float(position.z))

        let core = SCNSphere(radius: 0.045)
        core.segmentCount = 18
        let coreMaterial = SCNMaterial()
        coreMaterial.diffuse.contents = UIColor(Theme.accentOnCharcoal)
        coreMaterial.emission.contents = UIColor(Theme.accentOnCharcoal)
        coreMaterial.lightingModel = .constant
        core.materials = [coreMaterial]
        root.addChildNode(SCNNode(geometry: core))

        let ring = SCNTorus(ringRadius: 0.09, pipeRadius: 0.008)
        let ringMaterial = SCNMaterial()
        ringMaterial.diffuse.contents = UIColor(Theme.accentOnCharcoal)
        ringMaterial.emission.contents = UIColor(Theme.accentOnCharcoal)
        ringMaterial.lightingModel = .constant
        ring.materials = [ringMaterial]
        let ringNode = SCNNode(geometry: ring)
        ringNode.eulerAngles.x = .pi / 2
        root.addChildNode(ringNode)

        let pulse = SCNAction.sequence([
            SCNAction.group([
                SCNAction.scale(to: 1.55, duration: 0.55),
                SCNAction.fadeOpacity(to: 0.25, duration: 0.55)
            ]),
            SCNAction.group([
                SCNAction.scale(to: 1.0, duration: 0.55),
                SCNAction.fadeOpacity(to: 1.0, duration: 0.55)
            ])
        ])
        root.runAction(SCNAction.repeatForever(pulse))
        scene.rootNode.addChildNode(root)
    }
}
