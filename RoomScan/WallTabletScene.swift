import QuartzCore
import SceneKit
import SwiftUI
import RoomScanCore
import UIKit

/// Lightweight whole-house SceneKit view for the wall tablet.
/// Draws the measured plan mesh only: no per-room USDZ, photo textures, or plates.
struct WallTabletSceneView: UIViewRepresentable {
    var layers: [PlanLayer]
    var poses: [WallTabletRoomPose]
    var pins: [DevicePin]
    var looksByEntity: [String: PinLook]
    var focusedRoomID: UUID?
    var camera: CameraViewpoint
    var cameraToken: Int
    var renderingPaused: Bool
    var daylight: DaylightTint?
    var sky: WeatherSkyLook = .idleDay
    var onSelectRoom: (UUID?) -> Void
    var onTogglePin: (UUID) -> Void
    var onProjectPills: ([UUID: CGPoint]) -> Void
    var highlightedPinIDs: Set<UUID> = []
    var highlightedRoomIDs: Set<UUID> = []
    var exteriorHome: Home? = nil
    var exteriorMesh: SiteMesh? = nil
    var photogrammetryMesh: PhotogrammetryMesh? = nil
    var photogrammetryTransform: SimilarityYaw = .identity
    var yardCameras: [YardCameraPin] = []
    var yardMarkers: [YardDetectionMarker] = []
    var seasonLook: YardSeasonLook = SeasonMath.look(season: .summer, snowCover: 0, paused: false)
    var onOpenYardMarker: (YardDetectionMarker) -> Void = { _ in }
    var pulsePosition: Vec3? = nil
    var pulseToken: Int = 0
    var reduceMotion: Bool = false

    @Environment(HomeStore.self) private var tabletStore

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = UIColor(Theme.charcoal)
        view.antialiasingMode = .multisampling2X
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true
        view.preferredFramesPerSecond = 30
        view.rendersContinuously = true
        view.isPlaying = true
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.parent = self
        view.delegate = context.coordinator
        let signature = Self.structureSignature(layers) + ExteriorScene.signature(home: exteriorHome, visible: exteriorHome?.exterior != nil) + PhotogrammetryScene.signature(site: nil, visible: photogrammetryMesh != nil, opacity: PhotogrammetryPreference.opacity())
        if context.coordinator.signature != signature || view.scene == nil {
            let scene = SCNScene()
            scene.background.contents = view.backgroundColor
            let model = SCNNode()
            model.name = "kiosk-model"
            addProceduralGeometry(to: model)
            if let home = exteriorHome {
                ExteriorScene.add(to: model, home: home, mesh: exteriorMesh, store: tabletStore, visible: true)
                PhotogrammetryScene.add(
                    to: model,
                    mesh: photogrammetryMesh,
                    transform: photogrammetryTransform,
                    visible: PhotogrammetryPreference.layerVisible(),
                    opacity: PhotogrammetryPreference.opacity()
                )
            }
            YardScene.apply(
                to: model,
                cameras: yardCameras,
                markers: yardMarkers,
                selectedCameraID: nil,
                editing: false,
                look: seasonLook,
                paused: renderingPaused
            )
            scene.rootNode.addChildNode(model)
            view.scene = scene
            context.coordinator.signature = signature
            context.coordinator.cameraToken = -1
        }
        if let scene = view.scene {
            applyLighting(to: scene, in: view)
            applySky(to: scene, in: view)
            replacePins(in: scene)
            LivingScene.applyDeviceLights(
                in: scene,
                pins: pins,
                looksByEntity: looksByEntity,
                worldPosition: { PlanLayers.displayPosition(of: $0, in: layers) },
                daylightKey: (daylight ?? .studio).key
            )
            LivingScene.replaceProxies(
                in: scene,
                pins: pins,
                looksByEntity: looksByEntity,
                worldPosition: { PlanLayers.displayPosition(of: $0, in: layers) },
                reduceMotion: reduceMotion
            )
            applyFocus(in: scene)
            replaceAssistHighlights(in: scene)
            if pulseToken != context.coordinator.pulseToken {
                context.coordinator.pulseToken = pulseToken
                ItemPulse.replace(in: scene, at: pulsePosition, token: pulseToken)
            }
            if let model = scene.rootNode.childNode(withName: "kiosk-model", recursively: false) {
                YardScene.apply(
                    to: model,
                    cameras: yardCameras,
                    markers: yardMarkers,
                    selectedCameraID: nil,
                    editing: false,
                    look: seasonLook,
                    paused: renderingPaused
                )
            }
            if context.coordinator.cameraToken != cameraToken {
                animateCamera(camera, in: view, scene: scene, animated: context.coordinator.cameraToken >= 0)
                context.coordinator.cameraToken = cameraToken
            }
        }
        view.rendersContinuously = !renderingPaused
        view.isPlaying = !renderingPaused
        if renderingPaused {
            view.setNeedsDisplay()
        } else {
            context.coordinator.publishPills(from: view)
        }
    }

    private static func structureSignature(_ layers: [PlanLayer]) -> String {
        layers.map { layer in
            "\(layer.id.uuidString):\(layer.plan.walls.count):\(layer.offset.y):\(layer.furniture.count)"
        }.joined(separator: "|")
    }

    private func applyLighting(to scene: SCNScene, in view: SCNView) {
        let backdrop = DaylightPaint.background(daylight)
        view.backgroundColor = backdrop
        scene.background.contents = backdrop
        let tint = daylight ?? .studio
        let key = lightNode(named: "daylight-key", type: .directional, in: scene)
        key.light?.color = DaylightPaint.color(tint)
        key.light?.intensity = CGFloat(1100 * tint.key)
        key.eulerAngles = SCNVector3(-1.0, DaylightPaint.yaw(for: tint.phase), 0)
        let fill = lightNode(named: "daylight-fill", type: .ambient, in: scene)
        fill.light?.color = DaylightPaint.color(tint)
        fill.light?.intensity = CGFloat(700 * tint.fill)
    }

    private func applySky(to scene: SCNScene, in view: SCNView) {
        if sky.duskGradient {
            let image = Self.duskGradientImage()
            view.backgroundColor = UIColor(red: 0.18, green: 0.10, blue: 0.12, alpha: 1)
            scene.background.contents = image
        } else if sky.showsStars {
            let night = UIColor(red: 0.04, green: 0.05, blue: 0.10, alpha: 1)
            view.backgroundColor = night
            scene.background.contents = night
        } else if sky.showsRain {
            let rain = UIColor(red: 0.10, green: 0.12, blue: 0.16, alpha: 1)
            view.backgroundColor = rain
            scene.background.contents = rain
        } else if sky.showsSnow {
            let snow = UIColor(red: 0.16, green: 0.18, blue: 0.22, alpha: 1)
            view.backgroundColor = snow
            scene.background.contents = snow
        }

        setStars(visible: sky.showsStars, in: scene)
        setPrecipitation(
            named: "kiosk-rain",
            visible: sky.showsRain,
            active: sky.particlesActive,
            snow: false,
            in: scene
        )
        setPrecipitation(
            named: "kiosk-snow",
            visible: sky.showsSnow,
            active: sky.particlesActive,
            snow: true,
            in: scene
        )
    }

    private func setStars(visible: Bool, in scene: SCNScene) {
        if let existing = scene.rootNode.childNode(withName: "kiosk-stars", recursively: false) {
            existing.isHidden = !visible
            return
        }
        guard visible else { return }
        let root = SCNNode()
        root.name = "kiosk-stars"
        for index in 0..<48 {
            let sphere = SCNSphere(radius: 0.035)
            sphere.segmentCount = 4
            let material = SCNMaterial()
            material.diffuse.contents = UIColor.white
            material.emission.contents = UIColor.white
            material.lightingModel = .constant
            sphere.materials = [material]
            let node = SCNNode(geometry: sphere)
            let angle = Float(index) * 0.73
            let radius: Float = 18 + Float(index % 5)
            node.position = SCNVector3(
                sin(angle) * radius,
                8 + Float(index % 7),
                cos(angle * 1.3) * radius
            )
            root.addChildNode(node)
        }
        scene.rootNode.addChildNode(root)
    }

    private func setPrecipitation(named name: String, visible: Bool, active: Bool, snow: Bool, in scene: SCNScene) {
        let node: SCNNode
        if let existing = scene.rootNode.childNode(withName: name, recursively: false) {
            node = existing
        } else if visible {
            node = SCNNode()
            node.name = name
            node.position = SCNVector3(0, 8, 0)
            node.addParticleSystem(Self.precipitation(snow: snow))
            scene.rootNode.addChildNode(node)
        } else {
            return
        }
        node.isHidden = !visible
        if let system = node.particleSystems?.first {
            system.birthRate = (visible && active) ? (snow ? 40 : 70) : 0
        }
    }

    private static func precipitation(snow: Bool) -> SCNParticleSystem {
        let system = SCNParticleSystem()
        system.birthRate = snow ? 40 : 70
        system.particleLifeSpan = snow ? 4.5 : 1.3
        system.particleSize = snow ? 0.06 : 0.02
        system.particleColor = snow
            ? UIColor.white.withAlphaComponent(0.85)
            : UIColor(white: 0.85, alpha: 0.45)
        system.emitterShape = SCNBox(width: 22, height: 0.2, length: 22, chamferRadius: 0)
        system.birthLocation = .volume
        system.emittingDirection = SCNVector3(0, -1, 0)
        system.spreadingAngle = snow ? 18 : 6
        system.particleVelocity = snow ? 0.8 : 5
        system.particleVelocityVariation = snow ? 0.3 : 1
        system.acceleration = SCNVector3(snow ? 0.15 : 0, snow ? -0.4 : -8, 0)
        system.blendMode = .alpha
        system.isLightingEnabled = false
        system.loops = true
        return system
    }

    private static func duskGradientImage() -> UIImage {
        let size = CGSize(width: 8, height: 64)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            let colors = [
                UIColor(red: 0.18, green: 0.10, blue: 0.16, alpha: 1).cgColor,
                UIColor(red: 0.72, green: 0.38, blue: 0.22, alpha: 1).cgColor,
                UIColor(red: 0.20, green: 0.16, blue: 0.22, alpha: 1).cgColor
            ]
            let space = CGColorSpaceCreateDeviceRGB()
            let locations: [CGFloat] = [0, 0.45, 1]
            if let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations) {
                context.cgContext.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: 0, y: size.height),
                    options: []
                )
            }
        }
    }

    private func lightNode(named name: String, type: SCNLight.LightType, in scene: SCNScene) -> SCNNode {
        if let existing = scene.rootNode.childNode(withName: name, recursively: false) {
            existing.light?.type = type
            return existing
        }
        let node = SCNNode()
        node.name = name
        let light = SCNLight()
        light.type = type
        light.castsShadow = false
        node.light = light
        scene.rootNode.addChildNode(node)
        return node
    }

    private func addProceduralGeometry(to parent: SCNNode) {
        for layer in layers {
            let room = SCNNode()
            room.name = "room:\(layer.id.uuidString)"
            addFloors(layer, to: room)
            addWalls(layer, to: room)
            addOpenings(layer, to: room)
            addObjects(layer, to: room)
            addFurniture(layer, to: room)
            parent.addChildNode(room)
        }
    }

    private func addFloors(_ layer: PlanLayer, to parent: SCNNode) {
        let color = floorColor(for: layer)
        for floor in layer.plan.floors where floor.corners.count >= 3 {
            let path = UIBezierPath()
            let first = floor.corners[0]
            path.move(to: CGPoint(x: first.x + layer.offset.x, y: -(first.z + layer.offset.z)))
            for corner in floor.corners.dropFirst() {
                path.addLine(to: CGPoint(x: corner.x + layer.offset.x, y: -(corner.z + layer.offset.z)))
            }
            path.close()
            let shape = SCNShape(path: path, extrusionDepth: 0.02)
            shape.materials = [material(color, roughness: 0.9)]
            let node = SCNNode(geometry: shape)
            node.name = "kiosk-floor"
            node.eulerAngles.x = -.pi / 2
            node.position.y = Float(layer.offset.y) - 0.02
            parent.addChildNode(node)
        }
    }

    private func addWalls(_ layer: PlanLayer, to parent: SCNNode) {
        for wall in layer.plan.walls {
            let start = wall.start + layer.offset
            let end = wall.end + layer.offset
            let dx = end.x - start.x
            let dz = end.z - start.z
            let length = (dx * dx + dz * dz).squareRoot()
            guard length > 0.02 else { continue }
            let box = SCNBox(
                width: CGFloat(length),
                height: CGFloat(max(wall.height, 0.1)),
                length: CGFloat(max(wall.thickness, 0.04)),
                chamferRadius: 0
            )
            box.materials = [material(Self.wallColor)]
            let node = SCNNode(geometry: box)
            node.name = "kiosk-wall"
            node.position = SCNVector3(
                Float((start.x + end.x) / 2),
                Float(start.y + wall.height / 2),
                Float((start.z + end.z) / 2)
            )
            node.eulerAngles.y = -Float(atan2(dz, dx))
            parent.addChildNode(node)
        }
    }

    private func addOpenings(_ layer: PlanLayer, to parent: SCNNode) {
        for opening in layer.plan.openings {
            let box = SCNBox(
                width: CGFloat(max(opening.width, 0.05)),
                height: CGFloat(max(opening.height, 0.05)),
                length: 0.08,
                chamferRadius: 0
            )
            let isWindow = opening.kind == .window
            box.materials = [
                material(
                    isWindow ? Self.windowColor : Self.doorColor,
                    roughness: isWindow ? 0.15 : 0.55,
                    alpha: isWindow ? 0.45 : 1
                )
            ]
            let node = SCNNode(geometry: box)
            node.name = "kiosk-opening"
            let center = opening.center + layer.offset
            node.position = SCNVector3(Float(center.x), Float(center.y), Float(center.z))
            node.eulerAngles.y = -Float(opening.yaw)
            parent.addChildNode(node)
        }
    }

    private func addObjects(_ layer: PlanLayer, to parent: SCNNode) {
        let hidden = Set(layer.furniture.compactMap(\.replacesObjectId))
        for object in layer.plan.objects where !hidden.contains(object.id) {
            let box = SCNBox(
                width: CGFloat(max(object.dimensions.x, 0.05)),
                height: CGFloat(max(object.dimensions.y, 0.05)),
                length: CGFloat(max(object.dimensions.z, 0.05)),
                chamferRadius: 0.01
            )
            box.materials = [material(Self.objectColor, roughness: 0.7)]
            let node = SCNNode(geometry: box)
            let center = object.center + layer.offset
            node.position = SCNVector3(Float(center.x), Float(center.y), Float(center.z))
            node.eulerAngles.y = -Float(object.yaw)
            parent.addChildNode(node)
        }
    }

    private func addFurniture(_ layer: PlanLayer, to parent: SCNNode) {
        for item in layer.furniture {
            let size = FurnitureGeometry.worldSize(of: item)
            let box = SCNBox(
                width: CGFloat(max(size.x, 0.05)),
                height: CGFloat(max(size.y, 0.05)),
                length: CGFloat(max(size.z, 0.05)),
                chamferRadius: 0.01
            )
            box.materials = [material(Self.objectColor, roughness: 0.7)]
            let node = SCNNode(geometry: box)
            let origin = item.position + layer.offset
            node.position = SCNVector3(Float(origin.x), Float(origin.y + size.y / 2), Float(origin.z))
            node.eulerAngles.y = -Float(item.yaw)
            parent.addChildNode(node)
        }
    }

    private func replacePins(in scene: SCNScene) {
        scene.rootNode.childNodes
            .filter { $0.name?.hasPrefix("pin:") == true }
            .forEach { $0.removeFromParentNode() }
        for pin in pins {
            let world = PlanLayers.displayPosition(of: pin, in: layers)
            let root = SCNNode()
            root.name = "pin:\(pin.id.uuidString)"
            let highlighted = highlightedPinIDs.contains(pin.id)
            let sphere = SCNSphere(radius: highlighted ? 0.09 : 0.07)
            sphere.segmentCount = 12
            let pinColor = color(for: pin)
            let pinMaterial = material(pinColor, roughness: 0.35)
            let look = look(for: pin)
            if look?.domain == "light", look?.state == "on" {
                pinMaterial.emission.contents = pinColor
                pinMaterial.lightingModel = .constant
            } else if highlighted {
                pinMaterial.emission.contents = UIColor(Theme.accentOnCharcoal)
                pinMaterial.lightingModel = .constant
            }
            sphere.materials = [pinMaterial]
            let sphereNode = SCNNode(geometry: sphere)
            sphereNode.position = SCNVector3(Float(world.x), Float(world.y), Float(world.z))
            root.addChildNode(sphereNode)
            scene.rootNode.addChildNode(root)
        }
    }

    private func applyFocus(in scene: SCNScene) {
        guard let model = scene.rootNode.childNode(withName: "kiosk-model", recursively: false) else { return }
        for roomNode in model.childNodes {
            guard let name = roomNode.name, name.hasPrefix("room:"),
                  let id = UUID(uuidString: String(name.dropFirst(5))) else { continue }
            if let focusedRoomID {
                roomNode.opacity = id == focusedRoomID ? 1 : 0.22
            } else if !highlightedRoomIDs.isEmpty {
                roomNode.opacity = highlightedRoomIDs.contains(id) ? 1 : 0.38
            } else {
                roomNode.opacity = 1
            }
        }
    }

    private func replaceAssistHighlights(in scene: SCNScene) {
        scene.rootNode.childNodes
            .filter { $0.name?.hasPrefix("assist-room:") == true }
            .forEach { $0.removeFromParentNode() }
        guard !highlightedRoomIDs.isEmpty else { return }
        for layer in layers where highlightedRoomIDs.contains(layer.id) {
            for floor in layer.plan.floors where floor.corners.count >= 3 {
                let path = UIBezierPath()
                let first = floor.corners[0]
                path.move(to: CGPoint(x: first.x + layer.offset.x, y: -(first.z + layer.offset.z)))
                for corner in floor.corners.dropFirst() {
                    path.addLine(to: CGPoint(x: corner.x + layer.offset.x, y: -(corner.z + layer.offset.z)))
                }
                path.close()
                let shape = SCNShape(path: path, extrusionDepth: 0.03)
                let glow = material(UIColor(Theme.accentOnCharcoal).withAlphaComponent(0.4), roughness: 1, alpha: 0.4)
                glow.lightingModel = .constant
                shape.materials = [glow]
                let node = SCNNode(geometry: shape)
                node.name = "assist-room:\(layer.id.uuidString)"
                node.eulerAngles.x = -.pi / 2
                node.position.y = Float(layer.offset.y) + 0.02
                scene.rootNode.addChildNode(node)
            }
        }
    }

    private func animateCamera(_ viewpoint: CameraViewpoint, in view: SCNView, scene: SCNScene, animated: Bool) {
        let cameraNode = makeCamera(in: scene, fieldOfView: viewpoint.fieldOfView)
        let apply = {
            cameraNode.position = SCNVector3(
                Float(viewpoint.position.x),
                Float(viewpoint.position.y),
                Float(viewpoint.position.z)
            )
            cameraNode.look(at: SCNVector3(
                Float(viewpoint.target.x),
                Float(viewpoint.target.y),
                Float(viewpoint.target.z)
            ))
            view.pointOfView = cameraNode
        }
        if animated {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = LivingScene.flyDuration(reduceMotion: reduceMotion)
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            apply()
            SCNTransaction.commit()
        } else {
            apply()
        }
    }

    private func makeCamera(in scene: SCNScene, fieldOfView: Double) -> SCNNode {
        scene.rootNode.childNode(withName: "camera", recursively: false)?.removeFromParentNode()
        let cameraNode = SCNNode()
        cameraNode.name = "camera"
        let camera = SCNCamera()
        camera.fieldOfView = CGFloat(fieldOfView)
        camera.automaticallyAdjustsZRange = true
        cameraNode.camera = camera
        scene.rootNode.addChildNode(cameraNode)
        return cameraNode
    }

    private func floorColor(for layer: PlanLayer) -> UIColor {
        if let flooring = layer.flooring {
            return UIColor(red: flooring.red, green: flooring.green, blue: flooring.blue, alpha: 1)
        }
        return Self.floorColors[abs(layer.tintIndex) % Self.floorColors.count]
    }

    private func look(for pin: DevicePin) -> PinLook? {
        guard let entityId = pin.entityId else { return nil }
        return looksByEntity[entityId]
    }

    private func color(for pin: DevicePin) -> UIColor {
        PinPaint.uiColor(look(for: pin), linked: pin.entityId != nil)
    }

    private func material(_ color: UIColor, roughness: CGFloat = 0.8, alpha: CGFloat = 1) -> SCNMaterial {
        let material = SCNMaterial()
        material.diffuse.contents = color
        material.roughness.contents = roughness
        material.lightingModel = .physicallyBased
        material.isDoubleSided = true
        material.transparency = alpha
        return material
    }

    private static let wallColor = UIColor(red: 0.91, green: 0.88, blue: 0.83, alpha: 1)
    private static let objectColor = UIColor(red: 0.62, green: 0.55, blue: 0.46, alpha: 1)
    private static let doorColor = UIColor(red: 0.55, green: 0.35, blue: 0.24, alpha: 1)
    private static let windowColor = UIColor(red: 0.61, green: 0.75, blue: 0.80, alpha: 1)
    private static let floorColors: [UIColor] = [
        UIColor(red: 0.93, green: 0.89, blue: 0.80, alpha: 1),
        UIColor(red: 0.86, green: 0.90, blue: 0.86, alpha: 1),
        UIColor(red: 0.90, green: 0.86, blue: 0.80, alpha: 1),
        UIColor(red: 0.86, green: 0.88, blue: 0.91, alpha: 1)
    ]

    final class Coordinator: NSObject, SCNSceneRendererDelegate {
        var parent: WallTabletSceneView
        var signature = ""
        var cameraToken = -1
        var pulseToken = 0
        var lastPillPoints: [UUID: CGPoint] = [:]

        init(parent: WallTabletSceneView) {
            self.parent = parent
        }

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            guard let pointOfView = renderer.pointOfView else { return }
            let camera = pointOfView.presentation.worldPosition
            let focused = parent.focusedRoomID
            let focusedPose = parent.poses.first { $0.roomId == focused }
            renderer.scene?.rootNode.enumerateChildNodes { node, _ in
                guard node.name == "kiosk-wall", let material = node.geometry?.firstMaterial else { return }
                let position = node.presentation.worldPosition
                if let focused, let pose = focusedPose, self.roomID(of: node) == focused {
                    let toCameraX = camera.x - Float(pose.centroid.x)
                    let toCameraZ = camera.z - Float(pose.centroid.z)
                    let wallX = position.x - Float(pose.centroid.x)
                    let wallZ = position.z - Float(pose.centroid.z)
                    let facing = toCameraX * wallX + toCameraZ * wallZ
                    if facing > 0 {
                        material.transparency = 0.08
                        material.writesToDepthBuffer = false
                    } else {
                        material.transparency = 1
                        material.writesToDepthBuffer = true
                    }
                    return
                }
                let dx = camera.x - position.x
                let dy = camera.y - position.y
                let dz = camera.z - position.z
                let distance = (dx * dx + dy * dy + dz * dz).squareRoot()
                let fade = min(1, max(0, (distance - 1.5) / 2.5))
                material.transparency = CGFloat(focused == nil ? fade : min(fade, 0.35))
                material.writesToDepthBuffer = fade > 0.85
            }
            DispatchQueue.main.async {
                if let view = renderer as? SCNView {
                    self.publishPills(from: view)
                }
            }
        }

        func publishPills(from view: SCNView) {
            guard !parent.renderingPaused else { return }
            var points: [UUID: CGPoint] = [:]
            for pose in parent.poses {
                let projected = view.projectPoint(SCNVector3(
                    Float(pose.centroid.x),
                    Float(pose.centroid.y),
                    Float(pose.centroid.z)
                ))
                if projected.z > 0, projected.z < 1 {
                    points[pose.roomId] = CGPoint(x: CGFloat(projected.x), y: CGFloat(projected.y))
                }
            }
            guard points != lastPillPoints else { return }
            lastPillPoints = points
            let report = parent.onProjectPills
            DispatchQueue.main.async {
                report(points)
            }
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let point = gesture.location(in: view)
            let hits = view.hitTest(point, options: [
                SCNHitTestOption.searchMode: SCNHitTestSearchMode.all.rawValue
            ])
            if let markerID = hits.lazy.compactMap({ YardScene.markerID(in: $0.node) }).first,
               let marker = parent.yardMarkers.first(where: { $0.id == markerID }) {
                parent.onOpenYardMarker(marker)
                return
            }
            if parent.focusedRoomID != nil,
               let pin = hits.lazy.compactMap({ self.pinID(in: $0.node) }).first {
                parent.onTogglePin(pin)
                return
            }
            if let room = hits.lazy.compactMap({ self.roomID(of: $0.node) }).first {
                parent.onSelectRoom(room)
                return
            }
            if parent.focusedRoomID != nil {
                parent.onSelectRoom(nil)
            }
        }

        private func roomID(of node: SCNNode) -> UUID? {
            var current: SCNNode? = node
            while let cursor = current {
                if let name = cursor.name, name.hasPrefix("room:"),
                   let id = UUID(uuidString: String(name.dropFirst(5))) {
                    return id
                }
                current = cursor.parent
            }
            return nil
        }

        private func pinID(in node: SCNNode) -> UUID? {
            var current: SCNNode? = node
            while let cursor = current {
                if let name = cursor.name, name.hasPrefix("pin:"),
                   let id = UUID(uuidString: String(name.dropFirst(4))) {
                    return id
                }
                current = cursor.parent
            }
            return nil
        }
    }
}
