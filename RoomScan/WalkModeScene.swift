import QuartzCore
import SceneKit
import SwiftUI
import RoomScanCore
import UIKit

/// Shared input for the first-person SceneKit view. Joystick and look write here;
/// the renderer reads it each frame.
final class WalkControls: @unchecked Sendable {
    var moveX: Double = 0
    var moveY: Double = 0
    var lookDX: Double = 0
    var lookDY: Double = 0
    var tap: CGPoint?
    var floorRequest: Int?
    var eyeHeight: Double = WalkCollision.defaultEyeHeight
    var recording = false
    var replaying = false
    var replayTime: Double = 0
    var path: [WalkPathSample] = []
    var recordStarted: TimeInterval?
}

/// First-person SceneKit view of the aligned house. Camera control is off;
/// walking and looking are driven by `WalkControls`.
struct WalkModeSceneView: UIViewRepresentable {
    var layers: [PlanLayer]
    var world: WalkWorld
    var pins: [DevicePin]
    var looksByEntity: [String: PinLook]
    var start: WalkPose
    var controls: WalkControls
    var daylight: DaylightTint?
    var onTogglePin: (UUID) -> Void
    var onPose: (WalkPose) -> Void
    var exteriorHome: Home? = nil
    var exteriorMesh: SiteMesh? = nil
    var photogrammetryMesh: PhotogrammetryMesh? = nil
    var photogrammetryTransform: SimilarityYaw = .identity
    var yardCameras: [YardCameraPin] = []
    var yardMarkers: [YardDetectionMarker] = []
    var seasonLook: YardSeasonLook = SeasonMath.look(season: .summer, snowCover: 0, paused: false)
    var onOpenYardMarker: (YardDetectionMarker) -> Void = { _ in }
    var reduceMotion: Bool = false

    @Environment(HomeStore.self) private var walkStore

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = UIColor(Theme.charcoal)
        view.antialiasingMode = .multisampling2X
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = false
        view.preferredFramesPerSecond = 60
        view.rendersContinuously = true
        view.isPlaying = true
        view.delegate = context.coordinator
        context.coordinator.sceneView = view
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        let look = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.looked(_:)))
        look.maximumNumberOfTouches = 1
        look.cancelsTouchesInView = false
        look.delegate = context.coordinator
        view.addGestureRecognizer(look)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.sceneView = view
        view.delegate = context.coordinator
        let signature = Self.structureSignature(layers) + ExteriorScene.signature(home: exteriorHome, visible: exteriorHome?.exterior != nil) + PhotogrammetryScene.signature(site: nil, visible: photogrammetryMesh != nil, opacity: PhotogrammetryPreference.opacity())
        if context.coordinator.signature != signature || view.scene == nil {
            let scene = SCNScene()
            scene.background.contents = view.backgroundColor
            let model = SCNNode()
            model.name = "walk-model"
            addProceduralGeometry(to: model)
            if let home = exteriorHome {
                ExteriorScene.add(to: model, home: home, mesh: exteriorMesh, store: walkStore, visible: true)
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
                paused: false
            )
            scene.rootNode.addChildNode(model)
            view.scene = scene
            context.coordinator.signature = signature
            context.coordinator.pinSignature = ""
            context.coordinator.pose = start
            context.coordinator.ensureCamera(in: scene)
            context.coordinator.applyCamera(in: view)
        }
        if let scene = view.scene {
            applyLighting(to: scene, in: view)
            if let model = scene.rootNode.childNode(withName: "walk-model", recursively: false) {
                YardScene.apply(
                    to: model,
                    cameras: yardCameras,
                    markers: yardMarkers,
                    selectedCameraID: nil,
                    editing: false,
                    look: seasonLook,
                    paused: false
                )
            }
            let pinSignature = Self.pinSignature(pins: pins, looks: looksByEntity)
            if context.coordinator.pinSignature != pinSignature {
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
                context.coordinator.pinSignature = pinSignature
            }
        }
        context.coordinator.controls = controls
    }

    private static func pinSignature(pins: [DevicePin], looks: [String: PinLook]) -> String {
        pins.map { pin in
            let look = pin.entityId.flatMap { looks[$0] }
            return "\(pin.id.uuidString):\(look?.state ?? ""):\(look?.brightness ?? -1)"
        }.joined(separator: "|")
    }

    private static func structureSignature(_ layers: [PlanLayer]) -> String {
        layers.map { layer in
            "\(layer.id.uuidString):\(layer.plan.walls.count):\(layer.plan.openings.count):\(layer.offset.y):\(layer.furniture.count)"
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
            addWindows(layer, to: room)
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
            node.name = "walk-floor"
            node.eulerAngles.x = -.pi / 2
            node.position.y = Float(layer.offset.y) - 0.02
            parent.addChildNode(node)
        }
    }

    private func addWalls(_ layer: PlanLayer, to parent: SCNNode) {
        for wall in layer.plan.walls {
            let pieces = WalkCollision.drawnPieces(wall: wall, openings: layer.plan.openings, offset: layer.offset)
            for piece in pieces {
                let dx = piece.end.x - piece.start.x
                let dz = piece.end.z - piece.start.z
                let length = (dx * dx + dz * dz).squareRoot()
                guard length > 0.02, piece.height > 0.04 else { continue }
                let box = SCNBox(
                    width: CGFloat(length),
                    height: CGFloat(piece.height),
                    length: CGFloat(max(piece.thickness, 0.04)),
                    chamferRadius: 0
                )
                box.materials = [material(Self.wallColor)]
                let node = SCNNode(geometry: box)
                node.name = "walk-wall"
                node.position = SCNVector3(
                    Float((piece.start.x + piece.end.x) / 2),
                    Float(piece.baseY + piece.height / 2),
                    Float((piece.start.z + piece.end.z) / 2)
                )
                node.eulerAngles.y = -Float(atan2(dz, dx))
                parent.addChildNode(node)
            }
        }
    }

    private func addWindows(_ layer: PlanLayer, to parent: SCNNode) {
        for opening in layer.plan.openings where opening.kind == .window {
            let box = SCNBox(
                width: CGFloat(max(opening.width, 0.05)),
                height: CGFloat(max(opening.height, 0.05)),
                length: 0.04,
                chamferRadius: 0
            )
            box.materials = [material(Self.windowColor, roughness: 0.15, alpha: 0.45)]
            let node = SCNNode(geometry: box)
            node.name = "walk-window"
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
            let sphere = SCNSphere(radius: 0.08)
            sphere.segmentCount = 12
            let pinColor = color(for: pin)
            let pinMaterial = material(pinColor, roughness: 0.35)
            let look = look(for: pin)
            if look?.domain == "light", look?.state == "on" {
                pinMaterial.emission.contents = pinColor
                pinMaterial.lightingModel = .constant
            }
            sphere.materials = [pinMaterial]
            let sphereNode = SCNNode(geometry: sphere)
            sphereNode.position = SCNVector3(Float(world.x), Float(world.y), Float(world.z))
            root.addChildNode(sphereNode)
            scene.rootNode.addChildNode(root)
        }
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
    private static let windowColor = UIColor(red: 0.61, green: 0.75, blue: 0.80, alpha: 1)
    private static let floorColors: [UIColor] = [
        UIColor(red: 0.93, green: 0.89, blue: 0.80, alpha: 1),
        UIColor(red: 0.86, green: 0.90, blue: 0.86, alpha: 1),
        UIColor(red: 0.90, green: 0.86, blue: 0.80, alpha: 1),
        UIColor(red: 0.86, green: 0.88, blue: 0.91, alpha: 1)
    ]

    final class Coordinator: NSObject, SCNSceneRendererDelegate, UIGestureRecognizerDelegate {
        var parent: WalkModeSceneView
        var signature = ""
        var pose: WalkPose
        var controls: WalkControls
        var lastTime: TimeInterval?
        var walkPath: [WalkPoint] = []
        var walkIndex = 0
        var pinSignature = ""
        weak var sceneView: SCNView?

        init(parent: WalkModeSceneView) {
            self.parent = parent
            self.pose = parent.start
            self.controls = parent.controls
        }

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            let dt: Double
            if let lastTime {
                dt = min(0.05, max(0, time - lastTime))
            } else {
                dt = 1.0 / 60.0
            }
            lastTime = time
            step(dt: dt, time: time)
            if let view = renderer as? SCNView {
                applyCamera(in: view)
            }
            let snapshot = pose
            let report = parent.onPose
            DispatchQueue.main.async {
                report(snapshot)
            }
        }

        func ensureCamera(in scene: SCNScene) {
            if scene.rootNode.childNode(withName: "walk-camera", recursively: false) != nil { return }
            let cameraNode = SCNNode()
            cameraNode.name = "walk-camera"
            let camera = SCNCamera()
            camera.fieldOfView = 70
            camera.zNear = 0.05
            camera.zFar = 80
            cameraNode.camera = camera
            scene.rootNode.addChildNode(cameraNode)
        }

        func applyCamera(in view: SCNView) {
            guard let scene = view.scene else { return }
            ensureCamera(in: scene)
            guard let cameraNode = scene.rootNode.childNode(withName: "walk-camera", recursively: false) else { return }
            let position = pose.position
            cameraNode.position = SCNVector3(Float(position.x), Float(position.y), Float(position.z))
            cameraNode.eulerAngles = SCNVector3(Float(-pose.pitch), Float(.pi + pose.yaw), 0)
            view.pointOfView = cameraNode
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            controls.tap = gesture.location(in: view)
        }

        @objc func looked(_ gesture: UIPanGestureRecognizer) {
            guard gesture.state == .changed, let view = gesture.view else { return }
            let delta = gesture.translation(in: view)
            controls.lookDX += Double(delta.x)
            controls.lookDY += Double(delta.y)
            gesture.setTranslation(.zero, in: view)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let view = gestureRecognizer.view else { return true }
            let point = touch.location(in: view)
            return point.x > view.bounds.width * 0.38
        }

        private func step(dt: Double, time: TimeInterval) {
            pose.eyeHeight = controls.eyeHeight
            if controls.replaying {
                replay(at: controls.replayTime)
                return
            }
            if let floor = controls.floorRequest {
                controls.floorRequest = nil
                pose = WalkLayout.switched(pose, to: floor, world: parent.world)
                walkPath = []
            }
            applyLook()
            consumeTap()
            if walkPath.isEmpty {
                applyJoystick(dt: dt)
            } else {
                followPath(dt: dt)
            }
            if controls.recording {
                record(time: time)
            }
        }

        private func applyLook() {
            let dx = controls.lookDX
            let dy = controls.lookDY
            controls.lookDX = 0
            controls.lookDY = 0
            guard abs(dx) > 0.01 || abs(dy) > 0.01 else { return }
            pose.yaw += dx * 0.005
            pose.pitch = WalkCollision.clampPitch(pose.pitch - dy * 0.005)
            walkPath = []
        }

        private func applyJoystick(dt: Double) {
            let mx = controls.moveX
            let my = controls.moveY
            guard abs(mx) > 0.04 || abs(my) > 0.04 else { return }
            let sy = sin(pose.yaw)
            let cy = cos(pose.yaw)
            let forwardX = sy
            let forwardZ = cy
            let rightX = cy
            let rightZ = -sy
            let speed = WalkCollision.walkSpeed * dt
            let dx = (rightX * mx + forwardX * my) * speed
            let dz = (rightZ * mx + forwardZ * my) * speed
            let next = WalkCollision.moved(
                from: pose.point,
                deltaX: dx,
                deltaZ: dz,
                solids: parent.world.solids(on: pose.storey)
            )
            pose.x = next.x
            pose.z = next.z
        }

        private func consumeTap() {
            guard let tap = controls.tap else { return }
            controls.tap = nil
            guard let view = currentView() else { return }
            let hits = view.hitTest(tap, options: [
                SCNHitTestOption.searchMode: SCNHitTestSearchMode.all.rawValue
            ])
            if let markerID = hits.lazy.compactMap({ YardScene.markerID(in: $0.node) }).first,
               let marker = parent.yardMarkers.first(where: { $0.id == markerID }) {
                parent.onOpenYardMarker(marker)
                return
            }
            if let pin = hits.lazy.compactMap({ self.pinID(in: $0.node) }).first {
                parent.onTogglePin(pin)
                return
            }
            if let floor = hits.first(where: { $0.node.name == "walk-floor" || $0.node.parent?.name == "walk-floor" }) {
                let point = floor.worldCoordinates
                let target = WalkPoint(x: Double(point.x), z: Double(point.z))
                walkPath = WalkCollision.walkPath(
                    from: pose.point,
                    to: target,
                    solids: parent.world.solids(on: pose.storey)
                )
                walkIndex = 0
            }
        }

        private func followPath(dt: Double) {
            guard walkIndex < walkPath.count else {
                walkPath = []
                return
            }
            let target = walkPath[walkIndex]
            let dx = target.x - pose.x
            let dz = target.z - pose.z
            let distance = (dx * dx + dz * dz).squareRoot()
            if distance < 0.04 {
                walkIndex += 1
                if walkIndex >= walkPath.count {
                    walkPath = []
                }
                return
            }
            let step = min(distance, WalkCollision.walkSpeed * dt)
            let next = WalkCollision.moved(
                from: pose.point,
                deltaX: dx / distance * step,
                deltaZ: dz / distance * step,
                solids: parent.world.solids(on: pose.storey)
            )
            pose.x = next.x
            pose.z = next.z
            pose.yaw = atan2(dx, dz)
        }

        private func record(time: TimeInterval) {
            if controls.recordStarted == nil {
                controls.recordStarted = time
                controls.path = []
            }
            let elapsed = time - (controls.recordStarted ?? time)
            controls.path.append(WalkPathSample(time: elapsed, pose: pose))
        }

        private func replay(at time: Double) {
            guard let sample = WalkPathMath.sample(controls.path, at: time) else { return }
            pose.x = sample.x
            pose.z = sample.z
            pose.yaw = sample.yaw
            pose.pitch = sample.pitch
            let raw = (sample.y - pose.eyeHeight) / FloorStack.storyHeight
            pose.storey = Int(raw.rounded())
        }

        private func currentView() -> SCNView? {
            sceneView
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
