import SceneKit
import UIKit
import RoomScanCore

/// Shared SceneKit work for real lamp lights and opening proxies.
enum LivingScene {
    static let lightPrefix = "device-light:"
    static let proxyPrefix = "opening-proxy:"
    static let warmAmbientName = "device-warm-ambient"
    static let proxyDuration: TimeInterval = 0.22
    static let cameraFlight: TimeInterval = 0.85

    static func applyDeviceLights(
        in scene: SCNScene,
        pins: [DevicePin],
        looksByEntity: [String: PinLook],
        worldPosition: (DevicePin) -> Vec3,
        daylightKey: Double
    ) {
        scene.rootNode.childNodes
            .filter { $0.name?.hasPrefix(lightPrefix) == true }
            .forEach { $0.removeFromParentNode() }

        var samples: [SceneLightSample] = []
        var pinByEntity: [String: DevicePin] = [:]
        for pin in pins {
            guard pin.kind == .light || (pin.entityId?.hasPrefix("light.") == true) else { continue }
            guard let entityId = pin.entityId, let look = looksByEntity[entityId] else { continue }
            guard let sample = SceneLightMapping.sample(from: look.snapshot, pin: pin, daylightKey: daylightKey) else { continue }
            samples.append(sample)
            pinByEntity[sample.entityId] = pin
        }
        let allocated = SceneLightMapping.allocate(samples)
        for sample in allocated.lit {
            guard let pin = pinByEntity[sample.entityId] else { continue }
            let world = worldPosition(pin)
            scene.rootNode.addChildNode(lightNode(sample, at: world))
        }
        applyWarmAmbient(allocated.ambient, in: scene)
        enableMeshLighting(in: scene)
    }

    static func glowOnlyIDs(
        pins: [DevicePin],
        looksByEntity: [String: PinLook],
        daylightKey: Double
    ) -> Set<String> {
        var samples: [SceneLightSample] = []
        for pin in pins {
            guard let entityId = pin.entityId, let look = looksByEntity[entityId] else { continue }
            if let sample = SceneLightMapping.sample(from: look.snapshot, pin: pin, daylightKey: daylightKey) {
                samples.append(sample)
            }
        }
        return Set(SceneLightMapping.allocate(samples).glowOnly.map(\.entityId))
    }

    static func replaceProxies(
        in scene: SCNScene,
        pins: [DevicePin],
        looksByEntity: [String: PinLook],
        worldPosition: (DevicePin) -> Vec3,
        reduceMotion: Bool
    ) {
        let existing = Dictionary(
            uniqueKeysWithValues: scene.rootNode.childNodes.compactMap { node -> (String, SCNNode)? in
                guard let name = node.name, name.hasPrefix(proxyPrefix) else { return nil }
                return (name, node)
            }
        )
        var keep: Set<String> = []
        for pin in pins {
            let look = pin.entityId.flatMap { looksByEntity[$0] }
            let snapshot = look?.snapshot
            guard let kind = CoverMotion.inferredKind(pin: pin, snapshot: snapshot) else { continue }
            let fraction: Double
            if let snapshot, let mapped = CoverMotion.openFraction(snapshot: snapshot, pin: pin) {
                fraction = mapped
            } else {
                fraction = 0
            }
            let name = proxyPrefix + pin.id.uuidString
            keep.insert(name)
            let pose = CoverMotion.pose(kind: kind, openFraction: fraction, size: pin.proxySize)
            let world = worldPosition(pin)
            if let node = existing[name] {
                apply(pose: pose, kind: kind, size: pin.proxySize, to: node, animated: !reduceMotion)
                node.position = SCNVector3(Float(world.x), Float(world.y), Float(world.z))
            } else {
                let node = makeProxy(kind: kind, size: pin.proxySize)
                node.name = name
                node.position = SCNVector3(Float(world.x), Float(world.y), Float(world.z))
                apply(pose: pose, kind: kind, size: pin.proxySize, to: node, animated: false)
                scene.rootNode.addChildNode(node)
            }
        }
        for (name, node) in existing where !keep.contains(name) {
            node.removeFromParentNode()
        }
    }

    static func flyDuration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? 0 : cameraFlight
    }

    private static func lightNode(_ sample: SceneLightSample, at world: Vec3) -> SCNNode {
        let light = SCNLight()
        light.type = sample.shape == .spot ? .spot : .omni
        light.castsShadow = false
        light.color = UIColor(red: sample.red, green: sample.green, blue: sample.blue, alpha: 1)
        if let kelvin = sample.kelvin {
            light.temperature = CGFloat(kelvin)
        }
        light.intensity = CGFloat(sample.intensity)
        light.attenuationStartDistance = 0.12
        light.attenuationEndDistance = CGFloat(sample.attenuationEnd)
        light.attenuationFalloffExponent = 2
        if sample.shape == .spot {
            light.spotInnerAngle = 28
            light.spotOuterAngle = 72
        }
        let node = SCNNode()
        node.name = lightPrefix + sample.entityId
        node.light = light
        node.position = SCNVector3(Float(world.x), Float(world.y), Float(world.z))
        if sample.shape == .spot {
            node.eulerAngles.x = -.pi / 2
        }
        return node
    }

    private static func applyWarmAmbient(_ shift: AmbientWarmShift, in scene: SCNScene) {
        let node: SCNNode
        if let existing = scene.rootNode.childNode(withName: warmAmbientName, recursively: false) {
            node = existing
        } else {
            node = SCNNode()
            node.name = warmAmbientName
            let light = SCNLight()
            light.type = .ambient
            light.castsShadow = false
            node.light = light
            scene.rootNode.addChildNode(node)
        }
        node.light?.color = UIColor(red: shift.red, green: shift.green, blue: shift.blue, alpha: 1)
        node.light?.intensity = CGFloat(shift.intensity)
    }

    /// Photo textures stay unlit. The scanned mesh and plan walls take the lamp light.
    private static func enableMeshLighting(in scene: SCNScene) {
        scene.rootNode.enumerateChildNodes { node, _ in
            guard let name = node.name else {
                paintLit(node)
                return
            }
            if name.hasPrefix("texture:") || name.hasPrefix("pin:") || name.hasPrefix("markup:") {
                return
            }
            paintLit(node)
        }
    }

    private static func paintLit(_ node: SCNNode) {
        guard let materials = node.geometry?.materials else { return }
        for material in materials where material.lightingModel == .constant {
            if node.name?.hasPrefix("texture:") == true { continue }
            material.lightingModel = .physicallyBased
        }
    }

    private static func makeProxy(kind: OpeningProxyKind, size: OpeningProxySize) -> SCNNode {
        let root = SCNNode()
        let clamped = size.clamped()
        switch kind {
        case .hinged:
            let panel = SCNBox(
                width: CGFloat(clamped.width),
                height: CGFloat(clamped.height),
                length: CGFloat(clamped.depth),
                chamferRadius: 0.004
            )
            panel.materials = [proxyMaterial()]
            let hinge = SCNNode()
            hinge.name = "hinge"
            let panelNode = SCNNode(geometry: panel)
            panelNode.position = SCNVector3(Float(clamped.width / 2), 0, 0)
            hinge.addChildNode(panelNode)
            hinge.position = SCNVector3(Float(-clamped.width / 2), 0, 0)
            root.addChildNode(hinge)
        case .sliding:
            let panel = SCNBox(
                width: CGFloat(clamped.width),
                height: CGFloat(clamped.height),
                length: CGFloat(clamped.depth),
                chamferRadius: 0.004
            )
            panel.materials = [proxyMaterial()]
            let panelNode = SCNNode(geometry: panel)
            panelNode.name = "slide"
            root.addChildNode(panelNode)
        case .rolling:
            let panel = SCNBox(
                width: CGFloat(clamped.width),
                height: CGFloat(clamped.height),
                length: CGFloat(clamped.depth),
                chamferRadius: 0.004
            )
            panel.materials = [proxyMaterial()]
            let panelNode = SCNNode(geometry: panel)
            panelNode.name = "roll"
            root.addChildNode(panelNode)
        case .slats:
            let slatCount = 6
            let slatHeight = clamped.height / Double(slatCount)
            for index in 0..<slatCount {
                let slat = SCNBox(
                    width: CGFloat(clamped.width),
                    height: CGFloat(max(0.02, slatHeight * 0.72)),
                    length: CGFloat(clamped.depth),
                    chamferRadius: 0.002
                )
                slat.materials = [proxyMaterial()]
                let node = SCNNode(geometry: slat)
                node.name = "slat"
                let y = -clamped.height / 2 + slatHeight * (Double(index) + 0.5)
                node.position = SCNVector3(0, Float(y), 0)
                root.addChildNode(node)
            }
        }
        return root
    }

    private static func apply(
        pose: OpeningProxyPose,
        kind: OpeningProxyKind,
        size: OpeningProxySize,
        to root: SCNNode,
        animated: Bool
    ) {
        let applyPose = {
            switch kind {
            case .hinged:
                root.childNode(withName: "hinge", recursively: false)?.eulerAngles.y = Float(pose.hingeRadians)
            case .sliding:
                root.childNode(withName: "slide", recursively: false)?.position.x = Float(pose.slideMeters)
            case .rolling:
                let height = Float(size.clamped().height)
                let remain = Float(pose.remainingHeight)
                if let panel = root.childNode(withName: "roll", recursively: false) {
                    panel.scale.y = max(0.04, remain)
                    panel.position.y = height * (1 - remain) / 2
                }
            case .slats:
                for slat in root.childNodes where slat.name == "slat" {
                    slat.eulerAngles.x = Float(pose.slatRadians)
                }
            }
        }
        if animated {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = proxyDuration
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            applyPose()
            SCNTransaction.commit()
        } else {
            applyPose()
        }
    }

    private static func proxyMaterial() -> SCNMaterial {
        let material = SCNMaterial()
        material.diffuse.contents = UIColor(red: 0.72, green: 0.78, blue: 0.82, alpha: 0.88)
        material.lightingModel = .physicallyBased
        material.transparency = 0.88
        material.isDoubleSided = true
        return material
    }
}
