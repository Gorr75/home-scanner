import QuartzCore
import SceneKit
import simd
import SwiftUI
import RoomScanCore
import UIKit

struct SurfacePaint {
    var surfaceId: UUID
    var image: UIImage
    var corners: [ImagePoint]
}

struct RoomModelView: UIViewRepresentable {
    var layers: [PlanLayer]
    var usdzURL: URL?
    var pins: [DevicePin]
    var showPins: Bool
    var looksByEntity: [String: PinLook]
    var captionByPin: [UUID: String]
    var selectedPinID: UUID?
    var placementEnabled: Bool
    var cameraToken: Int
    var onSelectPin: (UUID?) -> Void
    var onTogglePin: (UUID) -> Void
    var onPlace: (Vec3) -> Void
    var onRenderedUSDZ: (Bool) -> Void
    var surfacePaints: [SurfacePaint] = []
    /// Nil keeps the neutral studio lights. A value tints the room and lets on-lights cast colour.
    var daylight: DaylightTint? = nil
    /// Stacked storeys. Walls fade as the camera gets close.
    var dollhouse: Bool = false
    var selectedFurnitureID: UUID? = nil
    var placingFurniture: Bool = false
    var onSelectFurniture: (UUID?) -> Void = { _ in }
    var onMoveFurniture: (UUID, Vec3) -> Void = { _, _ in }
    var onPlaceFurniture: (Vec3) -> Void = { _ in }
    /// When set, the room opens on this camera instead of the default framing.
    var savedViewpoint: CameraViewpoint? = nil
    /// Increment to read the current camera into `onCaptureViewpoint`.
    var captureToken: Int = 0
    var onCaptureViewpoint: ((CameraViewpoint) -> Void)? = nil
    var markupPins: [MarkupPin] = []
    var markupSegments: [MarkupSegment] = []
    var draftStart: Vec3? = nil
    var draftEnd: Vec3? = nil
    var selectedMarkupID: UUID? = nil
    var measureEnabled: Bool = false
    var annotateEnabled: Bool = false
    var onMeasurePoint: (Vec3) -> Void = { _ in }
    var onAnnotatePoint: (Vec3) -> Void = { _ in }
    var onSelectMarkup: (UUID) -> Void = { _ in }
    /// Coloured LiDAR cloud in the same space as the model. Nil for rooms scanned before point clouds.
    var pointCloud: ColoredPointCloud? = nil
    /// 0 is the raw scan. 1 is the RoomPlan model.
    var modelMix: Double = 1
    var driftHighlight: WallFitHighlight? = nil
    /// Pins and rooms named by the last Assist reply. Empty leaves the model as it is.
    var highlightedPinIDs: Set<UUID> = []
    var highlightedRoomIDs: Set<UUID> = []
    var exteriorHome: Home? = nil
    var exteriorMesh: SiteMesh? = nil
    var showExterior: Bool = true
    var photogrammetryMesh: PhotogrammetryMesh? = nil
    var photogrammetryTransform: SimilarityYaw = .identity
    var showPhotogrammetry: Bool = true
    var photogrammetryOpacity: Double = 1
    var yardCameras: [YardCameraPin] = []
    var yardMarkers: [YardDetectionMarker] = []
    var selectedYardCameraID: UUID? = nil
    var editingYardCamera: Bool = false
    var placingYardCamera: Bool = false
    var seasonLook: YardSeasonLook = SeasonMath.look(season: .summer, snowCover: 0, paused: false)
    var onSelectYardCamera: (UUID?) -> Void = { _ in }
    var onPlaceYardCamera: (Vec3) -> Void = { _ in }
    var onAdjustYardCamera: (YardCameraPin) -> Void = { _ in }
    var onOpenYardMarker: (YardDetectionMarker) -> Void = { _ in }
    /// Close camera used when search or a locate question flies to an item.
    var focusViewpoint: CameraViewpoint? = nil
    var focusToken: Int = 0
    /// Display-space point of the item that should pulse.
    var pulsePosition: Vec3? = nil
    var pulseToken: Int = 0
    var reduceMotion: Bool = false
    var livingCaptureToken: Int = 0
    var onCaptureLivingViewpoint: ((CameraViewpoint) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = UIColor(Theme.charcoal)
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.draggedFurniture(_:)))
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = false
        view.addGestureRecognizer(pan)
        context.coordinator.furniturePan = pan
        let yardPan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.draggedYard(_:)))
        yardPan.delegate = context.coordinator
        yardPan.cancelsTouchesInView = false
        view.addGestureRecognizer(yardPan)
        context.coordinator.yardPan = yardPan
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.parent = self
        view.autoenablesDefaultLighting = false
        view.delegate = context.coordinator
        if let pan = context.coordinator.furniturePan {
            for gesture in view.gestureRecognizers ?? [] where gesture !== pan && gesture is UIPanGestureRecognizer {
                gesture.require(toFail: pan)
            }
        }
        if let pan = context.coordinator.yardPan {
            for gesture in view.gestureRecognizers ?? [] where gesture !== pan && gesture !== context.coordinator.furniturePan && gesture is UIPanGestureRecognizer {
                gesture.require(toFail: pan)
            }
        }
        let urlKey = usdzURL?.path
        let signature = Self.structureSignature(layers)
        let geometryChanged = context.coordinator.signature != signature || context.coordinator.urlKey != urlKey
        if geometryChanged || view.scene == nil {
            let scene = SCNScene()
            scene.background.contents = view.backgroundColor
            let model = SCNNode()
            model.name = "scan-model"
            var usedUSDZ = false
            if let usdzURL, FileManager.default.fileExists(atPath: usdzURL.path),
               let loaded = try? SCNScene(url: usdzURL, options: [.checkConsistency: false]) {
                copyChildren(from: loaded, into: model)
                usedUSDZ = true
            } else {
                addProceduralGeometry(to: model)
            }
            scene.rootNode.addChildNode(model)
            view.scene = scene
            context.coordinator.layers = layers
            context.coordinator.signature = signature
            context.coordinator.urlKey = urlKey
            context.coordinator.renderedUSDZ = usedUSDZ
            context.coordinator.cloudSignature = nil
            context.coordinator.driftSignature = nil
            applyOpeningCamera(in: view, scene: scene)
            context.coordinator.cameraToken = cameraToken
            context.coordinator.appliedViewpoint = savedViewpoint
            let rendered = usedUSDZ
            let report = onRenderedUSDZ
            DispatchQueue.main.async {
                report(rendered)
            }
        } else if context.coordinator.cameraToken != cameraToken, let scene = view.scene {
            frameCamera(in: view, scene: scene)
            context.coordinator.cameraToken = cameraToken
            context.coordinator.appliedViewpoint = savedViewpoint
        } else if savedViewpoint != context.coordinator.appliedViewpoint, let scene = view.scene {
            if let savedViewpoint {
                placeCamera(savedViewpoint, in: view, scene: scene)
            }
            context.coordinator.appliedViewpoint = savedViewpoint
        }
        if focusToken != context.coordinator.focusToken, let scene = view.scene {
            context.coordinator.focusToken = focusToken
            if focusToken > 0, let focusViewpoint {
                flyCamera(focusViewpoint, in: view, scene: scene)
            }
        }
        if captureToken != context.coordinator.lastCaptureToken {
            context.coordinator.lastCaptureToken = captureToken
            if captureToken > 0, let node = view.pointOfView {
                let viewpoint = capturedViewpoint(from: node)
                let report = onCaptureViewpoint
                DispatchQueue.main.async {
                    report?(viewpoint)
                }
            }
        }
        if livingCaptureToken != context.coordinator.lastLivingCaptureToken {
            context.coordinator.lastLivingCaptureToken = livingCaptureToken
            if livingCaptureToken > 0, let node = view.pointOfView {
                let viewpoint = capturedViewpoint(from: node)
                let report = onCaptureLivingViewpoint
                DispatchQueue.main.async {
                    report?(viewpoint)
                }
            }
        }
        if let scene = view.scene {
            applyLighting(to: scene, in: view)
            replacePins(in: scene)
            LivingScene.applyDeviceLights(
                in: scene,
                pins: pins,
                looksByEntity: looksByEntity,
                worldPosition: { PlanLayers.displayPosition(of: $0, in: layers) },
                daylightKey: lighting.key
            )
            LivingScene.replaceProxies(
                in: scene,
                pins: pins,
                looksByEntity: looksByEntity,
                worldPosition: { PlanLayers.displayPosition(of: $0, in: layers) },
                reduceMotion: reduceMotion
            )
            replaceAssistHighlights(in: scene)
            if pulseToken != context.coordinator.pulseToken {
                context.coordinator.pulseToken = pulseToken
                ItemPulse.replace(in: scene, at: pulsePosition, token: pulseToken)
            }
            replaceMarkup(in: scene)
            replaceFurniture(in: scene)
            replaceTextures(in: scene)
            applyOverlay(in: scene, coordinator: context.coordinator)
            if let model = scene.rootNode.childNode(withName: "scan-model", recursively: false),
               let home = exteriorHome {
                ExteriorScene.add(
                    to: model,
                    home: home,
                    mesh: exteriorMesh,
                    store: coordinatorStoreFallback(home),
                    visible: showExterior
                )
                PhotogrammetryScene.add(
                    to: model,
                    mesh: photogrammetryMesh,
                    transform: photogrammetryTransform,
                    visible: showPhotogrammetry,
                    opacity: photogrammetryOpacity
                )
                YardScene.apply(
                    to: model,
                    cameras: yardCameras,
                    markers: yardMarkers,
                    selectedCameraID: selectedYardCameraID,
                    editing: editingYardCamera,
                    look: seasonLook,
                    paused: seasonLook.paused
                )
            }
        }
    }

    @Environment(HomeStore.self) private var store

    private func coordinatorStoreFallback(_ home: Home) -> HomeStore {
        store
    }

    /// Walls, floors, and openings. Furniture is redrawn on its own so a drag does not reset the camera.
    private static func structureSignature(_ layers: [PlanLayer]) -> [PlanLayer] {
        layers.map { layer in
            var copy = layer
            copy.furniture = []
            return copy
        }
    }

    /// Sun or studio key plus an ambient fill. Pin bulbs are added with the pins so a
    /// lamp stays in its own colour when the room goes blue.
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

    private func replaceTextures(in scene: SCNScene) {
        let parent = scene.rootNode.childNode(withName: "scan-model", recursively: false) ?? scene.rootNode
        parent.childNodes
            .filter { $0.name?.hasPrefix("texture:") == true }
            .forEach { $0.removeFromParentNode() }
        for paint in surfacePaints {
            for layer in layers {
                if let wall = layer.plan.walls.first(where: { $0.id == paint.surfaceId }) {
                    addTexturedQuad(SurfaceFrame.wallCorners(wall, offset: layer.offset), paint: paint, to: parent)
                }
                if let floor = layer.plan.floors.first(where: { $0.id == paint.surfaceId }) {
                    let corners = SurfaceFrame.floorCorners(floor, offset: layer.offset)
                    if corners.count == 4 {
                        addTexturedQuad(corners, paint: paint, to: parent)
                    }
                }
            }
        }
    }

    private func addTexturedQuad(_ corners: [Vec3], paint: SurfacePaint, to parent: SCNNode) {
        guard corners.count == 4, paint.corners.count == 4 else { return }
        let vertices = corners.map { SCNVector3(Float($0.x), Float($0.y), Float($0.z)) }
        let coordinates = paint.corners.map { CGPoint(x: $0.x, y: 1 - $0.y) }
        let vertexSource = SCNGeometrySource(vertices: vertices)
        let uvSource = SCNGeometrySource(textureCoordinates: coordinates)
        let indices: [UInt32] = [0, 1, 2, 0, 2, 3]
        let indexData = indices.withUnsafeBufferPointer { Data(buffer: $0) }
        let element = SCNGeometryElement(data: indexData, primitiveType: .triangles, primitiveCount: 2, bytesPerIndex: 4)
        let geometry = SCNGeometry(sources: [vertexSource, uvSource], elements: [element])
        let material = SCNMaterial()
        material.diffuse.contents = paint.image
        material.lightingModel = .constant
        material.isDoubleSided = true
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.name = "texture:\(paint.surfaceId.uuidString)"
        parent.addChildNode(node)
    }

    private func copyChildren(from source: SCNScene, into parent: SCNNode) {
        for child in source.rootNode.childNodes {
            parent.addChildNode(child.clone())
        }
    }

    private func addProceduralGeometry(to parent: SCNNode) {
        for layer in layers {
            addFloors(layer, to: parent)
            addWalls(layer, to: parent)
            addOpenings(layer, to: parent)
            addObjects(layer, to: parent)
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
            node.name = "dollhouse-wall"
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

    private func applyOverlay(in scene: SCNScene, coordinator: Coordinator) {
        let mix = pointCloud == nil ? 1 : min(1, max(0, modelMix))
        scene.rootNode.childNode(withName: "scan-model", recursively: false)?.opacity = CGFloat(mix)
        syncPointCloud(in: scene, coordinator: coordinator, opacity: CGFloat(1 - mix))
        syncDrift(in: scene, coordinator: coordinator)
    }

    private func syncPointCloud(in scene: SCNScene, coordinator: Coordinator, opacity: CGFloat) {
        let signature = pointCloud.map(Self.cloudSignature)
        if coordinator.cloudSignature != signature {
            scene.rootNode.childNode(withName: "scan-cloud", recursively: false)?.removeFromParentNode()
            if let pointCloud, !pointCloud.points.isEmpty, let node = pointNode(for: pointCloud) {
                scene.rootNode.addChildNode(node)
            }
            coordinator.cloudSignature = signature
        }
        scene.rootNode.childNode(withName: "scan-cloud", recursively: false)?.opacity = opacity
    }

    private func syncDrift(in scene: SCNScene, coordinator: Coordinator) {
        let signature = driftHighlight.map { highlight in
            "\(highlight.wallID.uuidString) \(highlight.patch.column) \(highlight.patch.row) \(Int(highlight.patch.medianOffsetMillimeters.rounded()))"
        }
        guard coordinator.driftSignature != signature else { return }
        scene.rootNode.childNode(withName: "scan-drift", recursively: false)?.removeFromParentNode()
        coordinator.driftSignature = signature
        guard let highlight = driftHighlight else { return }
        let root = SCNNode()
        root.name = "scan-drift"
        if highlight.wallCorners.count == 4 {
            root.addChildNode(overlayQuad(
                highlight.wallCorners,
                color: UIColor(red: 0.55, green: 0.23, blue: 0.20, alpha: 0.28),
                name: "scan-drift-wall"
            ))
        }
        if highlight.patch.corners.count == 4 {
            root.addChildNode(overlayQuad(
                highlight.patch.corners,
                color: UIColor(red: 0.96, green: 0.62, blue: 0.18, alpha: 0.9),
                name: "scan-drift-patch"
            ))
        }
        scene.rootNode.addChildNode(root)
    }

    private func pointNode(for cloud: ColoredPointCloud) -> SCNNode? {
        let count = cloud.points.count
        guard count > 0 else { return nil }
        var vertices = [Float]()
        var colors = [Float]()
        vertices.reserveCapacity(count * 3)
        colors.reserveCapacity(count * 3)
        for point in cloud.points {
            vertices.append(Float(point.position.x))
            vertices.append(Float(point.position.y))
            vertices.append(Float(point.position.z))
            colors.append(Float(point.color.red) / 255)
            colors.append(Float(point.color.green) / 255)
            colors.append(Float(point.color.blue) / 255)
        }
        let vertexData = vertices.withUnsafeBufferPointer { Data(buffer: $0) }
        let colorData = colors.withUnsafeBufferPointer { Data(buffer: $0) }
        let stride = MemoryLayout<Float>.size * 3
        let vertexSource = SCNGeometrySource(
            data: vertexData,
            semantic: .vertex,
            vectorCount: count,
            usesFloatComponents: true,
            componentsPerVector: 3,
            bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0,
            dataStride: stride
        )
        let colorSource = SCNGeometrySource(
            data: colorData,
            semantic: .color,
            vectorCount: count,
            usesFloatComponents: true,
            componentsPerVector: 3,
            bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0,
            dataStride: stride
        )
        let element = SCNGeometryElement(
            data: nil,
            primitiveType: .point,
            primitiveCount: count,
            bytesPerIndex: MemoryLayout<Int32>.size
        )
        element.pointSize = 5
        element.minimumPointScreenSpaceRadius = 1.5
        element.maximumPointScreenSpaceRadius = 7
        let geometry = SCNGeometry(sources: [vertexSource, colorSource], elements: [element])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = UIColor.white
        material.isDoubleSided = true
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.name = "scan-cloud"
        return node
    }

    private func overlayQuad(_ corners: [Vec3], color: UIColor, name: String) -> SCNNode {
        let vertices = corners.map { SCNVector3(Float($0.x), Float($0.y), Float($0.z)) }
        let source = SCNGeometrySource(vertices: vertices)
        let indices: [UInt32] = [0, 1, 2, 0, 2, 3]
        let indexData = indices.withUnsafeBufferPointer { Data(buffer: $0) }
        let element = SCNGeometryElement(data: indexData, primitiveType: .triangles, primitiveCount: 2, bytesPerIndex: 4)
        let geometry = SCNGeometry(sources: [source], elements: [element])
        let material = SCNMaterial()
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 1
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        material.diffuse.contents = UIColor(red: red, green: green, blue: blue, alpha: 1)
        material.lightingModel = .constant
        material.isDoubleSided = true
        material.transparency = alpha
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.name = name
        return node
    }

    private static func cloudSignature(_ cloud: ColoredPointCloud) -> Int {
        var hash = cloud.points.count
        if let first = cloud.points.first {
            hash = hash &* 31 &+ Int(first.position.x * 1000)
            hash = hash &* 31 &+ Int(first.position.y * 1000)
            hash = hash &* 31 &+ Int(first.color.red)
        }
        if let last = cloud.points.last {
            hash = hash &* 31 &+ Int(last.position.z * 1000)
            hash = hash &* 31 &+ Int(last.color.blue)
        }
        return hash
    }

    private func floorColor(for layer: PlanLayer) -> UIColor {
        if let flooring = layer.flooring {
            return UIColor(red: flooring.red, green: flooring.green, blue: flooring.blue, alpha: 1)
        }
        return Self.floorColors[abs(layer.tintIndex) % Self.floorColors.count]
    }

    private func replaceFurniture(in scene: SCNScene) {
        scene.rootNode.childNodes
            .filter { $0.name?.hasPrefix("furniture:") == true }
            .forEach { $0.removeFromParentNode() }
        for layer in layers {
            for item in layer.furniture {
                let root = SCNNode()
                root.name = "furniture:\(item.id.uuidString)"
                let origin = item.position + layer.offset
                root.position = SCNVector3(Float(origin.x), Float(origin.y), Float(origin.z))
                root.eulerAngles.y = -Float(item.yaw)
                let parts = FurnitureCatalog.item(id: item.catalogId)?.parts ?? []
                if parts.isEmpty {
                    root.addChildNode(partNode(
                        shape: .box,
                        center: Vec3(x: 0, y: 0.25, z: 0),
                        size: Vec3(x: 0.5, y: 0.5, z: 0.5),
                        material: FurnitureMaterial(name: "missing", red: 0.55, green: 0.46, blue: 0.36)
                    ))
                } else {
                    for part in parts {
                        let center = Vec3(
                            x: part.center.x * item.scale.x,
                            y: part.center.y * item.scale.y,
                            z: part.center.z * item.scale.z
                        )
                        let size: Vec3
                        switch part.shape {
                        case .box:
                            size = Vec3(
                                x: part.size.x * item.scale.x,
                                y: part.size.y * item.scale.y,
                                z: part.size.z * item.scale.z
                            )
                        case .cylinder:
                            let diameter = part.size.x * max(item.scale.x, item.scale.z)
                            size = Vec3(x: diameter, y: part.size.y * item.scale.y, z: diameter)
                        }
                        root.addChildNode(partNode(shape: part.shape, center: center, size: size, material: part.material))
                    }
                }
                if item.id == selectedFurnitureID {
                    let size = FurnitureGeometry.worldSize(of: item)
                    let ring = SCNBox(width: CGFloat(size.x + 0.04), height: 0.02, length: CGFloat(size.z + 0.04), chamferRadius: 0)
                    let ringMaterial = material(UIColor(Theme.accentOnCharcoal), roughness: 0.4)
                    ringMaterial.emission.contents = UIColor(Theme.accentOnCharcoal)
                    ring.materials = [ringMaterial]
                    let ringNode = SCNNode(geometry: ring)
                    ringNode.position = SCNVector3(0, 0.02, 0)
                    root.addChildNode(ringNode)
                }
                scene.rootNode.addChildNode(root)
            }
        }
    }

    private func partNode(shape: FurnitureShape, center: Vec3, size: Vec3, material: FurnitureMaterial) -> SCNNode {
        let geometry: SCNGeometry
        switch shape {
        case .box:
            geometry = SCNBox(
                width: CGFloat(max(size.x, 0.01)),
                height: CGFloat(max(size.y, 0.01)),
                length: CGFloat(max(size.z, 0.01)),
                chamferRadius: 0.005
            )
        case .cylinder:
            geometry = SCNCylinder(radius: CGFloat(max(size.x, 0.01) / 2), height: CGFloat(max(size.y, 0.01)))
        }
        let surface = self.material(
            UIColor(red: material.red, green: material.green, blue: material.blue, alpha: material.alpha),
            roughness: CGFloat(material.roughness),
            alpha: CGFloat(material.alpha)
        )
        surface.metalness.contents = material.metallic
        geometry.materials = [surface]
        let node = SCNNode(geometry: geometry)
        node.position = SCNVector3(Float(center.x), Float(center.y), Float(center.z))
        return node
    }

    private func replacePins(in scene: SCNScene) {
        scene.rootNode.childNodes
            .filter { $0.name?.hasPrefix("pin:") == true }
            .forEach { $0.removeFromParentNode() }
        guard showPins else { return }
        for pin in pins {
            let world = PlanLayers.displayPosition(of: pin, in: layers)
            let root = SCNNode()
            root.name = "pin:\(pin.id.uuidString)"
            let highlighted = highlightedPinIDs.contains(pin.id)
            let sphere = SCNSphere(radius: (pin.id == selectedPinID || highlighted) ? 0.09 : 0.07)
            sphere.segmentCount = 18
            let pinColor = color(for: pin)
            let pinMaterial = material(pinColor, roughness: 0.35)
            let look = look(for: pin)
            let lampOn = look?.domain == "light" && look?.state == "on"
            if lampOn {
                pinMaterial.emission.contents = pinColor
                pinMaterial.lightingModel = .constant
                if daylight != nil {
                    pinMaterial.emission.intensity = CGFloat(1 + 1.4 * (1 - lighting.key))
                }
            } else if highlighted {
                pinMaterial.emission.contents = UIColor(Theme.accentOnCharcoal)
                pinMaterial.lightingModel = .constant
            } else if pin.id == selectedPinID {
                pinMaterial.emission.contents = UIColor(white: 0.4, alpha: 1)
            } else if daylight != nil, lighting.key < 0.35 {
                pinMaterial.emission.contents = pinColor
                pinMaterial.emission.intensity = 0.45
            }
            sphere.materials = [pinMaterial]
            let sphereNode = SCNNode(geometry: sphere)
            sphereNode.position = SCNVector3(Float(world.x), Float(world.y), Float(world.z))
            root.addChildNode(sphereNode)
            // Device lights live on the scene root so the cap and warm ambient stay shared.
            let caption = captionByPin[pin.id]
            let label = caption.map { "\(pin.name)\n\($0)" } ?? pin.name
            let textNode = labelNode(label)
            textNode.position = SCNVector3(Float(world.x), Float(world.y + 0.18), Float(world.z))
            root.addChildNode(textNode)
            if world.y > 0.25 {
                let stem = SCNCylinder(radius: 0.012, height: CGFloat(world.y))
                let stemMaterial = material(color(for: pin).withAlphaComponent(0.85), roughness: 0.5)
                if lampOn {
                    stemMaterial.lightingModel = .constant
                }
                stem.materials = [stemMaterial]
                let stemNode = SCNNode(geometry: stem)
                stemNode.position = SCNVector3(Float(world.x), Float(world.y / 2), Float(world.z))
                root.addChildNode(stemNode)
            }
            scene.rootNode.addChildNode(root)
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
                let glow = material(UIColor(Theme.accentOnCharcoal).withAlphaComponent(0.38), roughness: 1, alpha: 0.38)
                glow.lightingModel = .constant
                shape.materials = [glow]
                let node = SCNNode(geometry: shape)
                node.name = "assist-room:\(layer.id.uuidString)"
                node.eulerAngles.x = -.pi / 2
                node.position.y = Float(layer.offset.y) + 0.01
                scene.rootNode.addChildNode(node)
            }
        }
    }

    private func replaceMarkup(in scene: SCNScene) {
        scene.rootNode.childNodes
            .filter { $0.name?.hasPrefix("markup:") == true }
            .forEach { $0.removeFromParentNode() }
        for segment in markupSegments {
            addSegment(from: segment.start, to: segment.end, title: segment.title, name: "markup:\(segment.id.uuidString)", in: scene)
        }
        if let draftStart {
            addMarker(at: draftStart, name: "markup:draft-start", selected: true, color: UIColor(Theme.accentOnCharcoal), in: scene)
            if let draftEnd {
                let title = MeasureSnap.label(from: draftStart, to: draftEnd)
                addSegment(from: draftStart, to: draftEnd, title: title, name: "markup:draft-line", in: scene)
            }
        }
        for pin in markupPins {
            let color = pin.kind == .inventory ? UIColor(Theme.warn) : UIColor(Theme.accentOnCharcoal)
            addMarker(
                at: pin.position,
                name: "markup:\(pin.id.uuidString)",
                selected: pin.id == selectedMarkupID,
                color: color,
                title: pin.id == selectedMarkupID ? pin.title : nil,
                in: scene
            )
        }
    }

    private func addMarker(at position: Vec3, name: String, selected: Bool, color: UIColor, title: String? = nil, in scene: SCNScene) {
        let root = SCNNode()
        root.name = name
        let sphere = SCNSphere(radius: selected ? 0.07 : 0.05)
        sphere.segmentCount = 16
        let surface = material(color, roughness: 0.35)
        surface.lightingModel = .constant
        sphere.materials = [surface]
        let node = SCNNode(geometry: sphere)
        node.position = SCNVector3(Float(position.x), Float(position.y), Float(position.z))
        root.addChildNode(node)
        if let title {
            let text = labelNode(title)
            text.position = SCNVector3(Float(position.x), Float(position.y + 0.16), Float(position.z))
            root.addChildNode(text)
        }
        scene.rootNode.addChildNode(root)
    }

    private func addSegment(from start: Vec3, to end: Vec3, title: String, name: String, in scene: SCNScene) {
        let delta = end - start
        let length = delta.length
        guard length > 0.01 else { return }
        let cylinder = SCNCylinder(radius: 0.012, height: CGFloat(length))
        let surface = material(UIColor(Theme.accentOnCharcoal), roughness: 0.4)
        surface.lightingModel = .constant
        cylinder.materials = [surface]
        let node = SCNNode(geometry: cylinder)
        node.name = name
        let mid = Vec3(
            x: (start.x + end.x) / 2,
            y: (start.y + end.y) / 2,
            z: (start.z + end.z) / 2
        )
        node.position = SCNVector3(Float(mid.x), Float(mid.y), Float(mid.z))
        node.simdOrientation = simd_quatf(
            from: SIMD3<Float>(0, 1, 0),
            to: SIMD3<Float>(Float(delta.x), Float(delta.y), Float(delta.z))
        )
        scene.rootNode.addChildNode(node)
        let text = labelNode(title)
        text.position = SCNVector3(Float(mid.x), Float(mid.y + 0.12), Float(mid.z))
        text.name = name
        scene.rootNode.addChildNode(text)
    }

    private func applyOpeningCamera(in view: SCNView, scene: SCNScene) {
        if let savedViewpoint {
            placeCamera(savedViewpoint, in: view, scene: scene)
        } else {
            frameCamera(in: view, scene: scene)
        }
    }

    private func frameCamera(in view: SCNView, scene: SCNScene) {
        let box = PlanLayers.bounds(of: layers)
        let center = box.center
        let span = max(box.size.x, box.size.z, 1.6)
        let viewpoint = CameraViewpoint(
            position: Vec3(
                x: center.x + span * 0.1,
                y: max(box.max.y, 1.2) + span * 0.7,
                z: center.z + span * 1.05
            ),
            target: Vec3(
                x: center.x,
                y: min(max(center.y, 0.4), 1.4),
                z: center.z
            ),
            fieldOfView: 48
        )
        placeCamera(viewpoint, in: view, scene: scene)
    }

    private func placeCamera(_ viewpoint: CameraViewpoint, in view: SCNView, scene: SCNScene) {
        let cameraNode = makeCamera(in: scene, fieldOfView: viewpoint.fieldOfView)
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

    private func flyCamera(_ viewpoint: CameraViewpoint, in view: SCNView, scene: SCNScene) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = LivingScene.flyDuration(reduceMotion: reduceMotion)
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        placeCamera(viewpoint, in: view, scene: scene)
        SCNTransaction.commit()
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

    /// Position from the world matrix, and a target 2.5 m along the camera's look axis.
    private func capturedViewpoint(from node: SCNNode) -> CameraViewpoint {
        let transform = node.worldTransform
        let position = Vec3(x: Double(transform.m41), y: Double(transform.m42), z: Double(transform.m43))
        let fx = -Double(transform.m31)
        let fy = -Double(transform.m32)
        let fz = -Double(transform.m33)
        let length = (fx * fx + fy * fy + fz * fz).squareRoot()
        let scale = length > 1e-6 ? 2.5 / length : 2.5
        return CameraViewpoint(
            position: position,
            target: Vec3(x: position.x + fx * scale, y: position.y + fy * scale, z: position.z + fz * scale),
            fieldOfView: Double(node.camera?.fieldOfView ?? 48)
        )
    }

    private var lighting: DaylightTint { daylight ?? .studio }

    /// Omni at an on-light. Intensity rises as the sun drops so the bulb still colours the room at night.
    private func lampLight(_ look: PinLook, at world: Vec3) -> SCNNode {
        let light = SCNLight()
        light.type = .omni
        light.castsShadow = false
        let red = CGFloat(look.red ?? 1)
        let green = CGFloat(look.green ?? 0.78)
        let blue = CGFloat(look.blue ?? 0.45)
        light.color = UIColor(red: red, green: green, blue: blue, alpha: 1)
        let brightness = min(1, max(0, look.brightness ?? 1))
        let presence = 0.35 + 0.65 * brightness
        light.intensity = CGFloat(presence * (280 + 900 * (1 - lighting.key)))
        light.attenuationStartDistance = 0.15
        light.attenuationEndDistance = 3.4
        light.attenuationFalloffExponent = 2
        let node = SCNNode()
        node.name = "pin-light"
        node.light = light
        node.position = SCNVector3(Float(world.x), Float(world.y), Float(world.z))
        return node
    }

    private func look(for pin: DevicePin) -> PinLook? {
        guard let entityId = pin.entityId else { return nil }
        return looksByEntity[entityId]
    }

    private func color(for pin: DevicePin) -> UIColor {
        PinPaint.uiColor(look(for: pin), linked: pin.entityId != nil)
    }

    private func labelNode(_ text: String) -> SCNNode {
        let geometry = SCNText(string: text, extrusionDepth: 0.2)
        geometry.font = UIFont.systemFont(ofSize: 12, weight: .semibold)
        geometry.flatness = 0.3
        geometry.alignmentMode = CATextLayerAlignmentMode.center.rawValue
        let textMaterial = material(UIColor(Theme.chalk), roughness: 1)
        textMaterial.lightingModel = .constant
        geometry.materials = [textMaterial]
        let node = SCNNode(geometry: geometry)
        let (minBound, maxBound) = node.boundingBox
        let dx = (maxBound.x - minBound.x) / 2
        let dy = (maxBound.y - minBound.y) / 2
        node.pivot = SCNMatrix4MakeTranslation(minBound.x + dx, minBound.y + dy, 0)
        node.scale = SCNVector3(0.008, 0.008, 0.008)
        let plate = SCNPlane(
            width: CGFloat(maxBound.x - minBound.x) + 28,
            height: CGFloat(maxBound.y - minBound.y) + 18
        )
        plate.cornerRadius = 8
        let plateMaterial = SCNMaterial()
        plateMaterial.diffuse.contents = UIColor(Theme.charcoal).withAlphaComponent(0.88)
        plateMaterial.lightingModel = .constant
        plateMaterial.isDoubleSided = true
        plate.materials = [plateMaterial]
        let plateNode = SCNNode(geometry: plate)
        plateNode.position = SCNVector3(minBound.x + dx, minBound.y + dy, -0.5)
        node.addChildNode(plateNode)
        let billboard = SCNBillboardConstraint()
        billboard.freeAxes = .all
        node.constraints = [billboard]
        return node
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

    final class Coordinator: NSObject, UIGestureRecognizerDelegate, SCNSceneRendererDelegate {
        var parent: RoomModelView
        var layers: [PlanLayer] = []
        var signature: [PlanLayer] = []
        var urlKey: String?
        var cameraToken = -1
        var appliedViewpoint: CameraViewpoint?
        var lastCaptureToken = 0
        var lastLivingCaptureToken = 0
        var focusToken = 0
        var pulseToken = 0
        var renderedUSDZ = false
        var cloudSignature: Int?
        var driftSignature: String?
        var furniturePan: UIPanGestureRecognizer?
        var yardPan: UIPanGestureRecognizer?
        private var draggingFurniture: UUID?
        private var draggingYard: (UUID, String)?

        init(parent: RoomModelView) {
            self.parent = parent
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let view = pan.view as? SCNView else {
                return true
            }
            if pan === yardPan {
                return yardDragTarget(at: pan.location(in: view), in: view) != nil
            }
            return furnitureID(at: pan.location(in: view), in: view) != nil
        }

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            guard let pointOfView = renderer.pointOfView else { return }
            let camera = pointOfView.presentation.worldPosition
            renderer.scene?.rootNode.enumerateChildNodes { node, _ in
                guard node.name == "dollhouse-wall", let material = node.geometry?.firstMaterial else { return }
                guard parent.dollhouse else {
                    material.transparency = 1
                    material.writesToDepthBuffer = true
                    return
                }
                let position = node.presentation.worldPosition
                let dx = camera.x - position.x
                let dy = camera.y - position.y
                let dz = camera.z - position.z
                let distance = (dx * dx + dy * dy + dz * dz).squareRoot()
                let near: Float = 1.5
                let far: Float = 4.0
                let fade = min(1, max(0, (distance - near) / (far - near)))
                material.transparency = CGFloat(fade)
                material.writesToDepthBuffer = fade > 0.85
            }
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let point = gesture.location(in: view)
            let hits = view.hitTest(point, options: [
                SCNHitTestOption.searchMode: SCNHitTestSearchMode.all.rawValue
            ])
            if parent.measureEnabled || parent.annotateEnabled {
                if parent.annotateEnabled, let markup = hits.lazy.compactMap({ self.markupID(in: $0.node) }).first {
                    parent.onSelectMarkup(markup)
                    return
                }
                if let hit = hits.first(where: { self.pinID(in: $0.node) == nil && self.markupID(in: $0.node) == nil }) {
                    let location = hit.worldCoordinates
                    let world = Vec3(x: Double(location.x), y: Double(location.y), z: Double(location.z))
                    if parent.measureEnabled {
                        parent.onMeasurePoint(world)
                    } else {
                        parent.onAnnotatePoint(world)
                    }
                }
                return
            }
            if let markup = hits.lazy.compactMap({ self.markupID(in: $0.node) }).first {
                parent.onSelectMarkup(markup)
                parent.onSelectPin(nil)
                parent.onSelectFurniture(nil)
                return
            }
            if let pin = hits.lazy.compactMap({ self.pinID(in: $0.node) }).first {
                parent.onSelectPin(pin)
                parent.onSelectFurniture(nil)
                parent.onTogglePin(pin)
                return
            }
            if let markerID = hits.lazy.compactMap({ YardScene.markerID(in: $0.node) }).first,
               let marker = parent.yardMarkers.first(where: { $0.id == markerID }) {
                parent.onOpenYardMarker(marker)
                return
            }
            if let camera = hits.lazy.compactMap({ YardScene.cameraID(in: $0.node) }).first {
                parent.onSelectYardCamera(camera)
                parent.onSelectPin(nil)
                parent.onSelectFurniture(nil)
                return
            }
            if let furniture = hits.lazy.compactMap({ self.furnitureID(in: $0.node) }).first {
                parent.onSelectFurniture(furniture)
                parent.onSelectPin(nil)
                return
            }
            if parent.placingYardCamera, let hit = hits.first {
                let location = hit.worldCoordinates
                parent.onPlaceYardCamera(Vec3(x: Double(location.x), y: Double(location.y), z: Double(location.z)))
                return
            }
            if parent.placingFurniture, let hit = hits.first {
                let location = hit.worldCoordinates
                parent.onPlaceFurniture(Vec3(x: Double(location.x), y: Double(location.y), z: Double(location.z)))
                return
            }
            guard parent.placementEnabled, let hit = hits.first(where: { self.pinID(in: $0.node) == nil }) else {
                if !parent.placementEnabled {
                    parent.onSelectPin(nil)
                    parent.onSelectFurniture(nil)
                }
                return
            }
            let location = hit.worldCoordinates
            parent.onPlace(Vec3(x: Double(location.x), y: Double(location.y), z: Double(location.z)))
        }

        @objc func draggedFurniture(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let point = gesture.location(in: view)
            switch gesture.state {
            case .began:
                guard let id = furnitureID(at: point, in: view) else { return }
                draggingFurniture = id
                parent.onSelectFurniture(id)
                parent.onSelectPin(nil)
                view.allowsCameraControl = false
            case .changed:
                guard let id = draggingFurniture,
                      let item = parent.layers.lazy.compactMap({ layer in
                          layer.furniture.first { $0.id == id }.map { (layer, $0) }
                      }).first else { return }
                let floorY = Float(item.1.position.y + item.0.offset.y)
                guard let world = floorPoint(in: view, screen: point, y: floorY) else { return }
                if let node = view.scene?.rootNode.childNode(withName: "furniture:\(id.uuidString)", recursively: false) {
                    node.position.x = world.x
                    node.position.z = world.z
                }
            case .ended:
                if let id = draggingFurniture,
                   let node = view.scene?.rootNode.childNode(withName: "furniture:\(id.uuidString)", recursively: false) {
                    parent.onMoveFurniture(id, Vec3(
                        x: Double(node.position.x),
                        y: Double(node.position.y),
                        z: Double(node.position.z)
                    ))
                }
                draggingFurniture = nil
                view.allowsCameraControl = true
            case .cancelled, .failed:
                draggingFurniture = nil
                view.allowsCameraControl = true
            default:
                break
            }
        }

        @objc func draggedYard(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view as? SCNView else { return }
            let point = gesture.location(in: view)
            switch gesture.state {
            case .began:
                guard let target = yardDragTarget(at: point, in: view) else { return }
                draggingYard = target
                parent.onSelectYardCamera(target.0)
                view.allowsCameraControl = false
            case .changed, .ended:
                guard let target = draggingYard,
                      var camera = parent.yardCameras.first(where: { $0.id == target.0 }),
                      let world = floorPoint(in: view, screen: point, y: 0.08) else { return }
                let hit = Vec3(x: Double(world.x), y: 0, z: Double(world.z))
                switch target.1 {
                case "body":
                    camera.position.x = hit.x
                    camera.position.z = hit.z
                case "heading":
                    camera.heading = YardCameraCone.heading(from: camera, toward: hit)
                case "range":
                    camera.range = YardCameraCone.range(from: camera, to: hit)
                default:
                    camera.fieldOfView = YardCameraCone.fieldOfView(from: camera, to: hit)
                }
                if gesture.state == .ended {
                    parent.onAdjustYardCamera(camera.clamped())
                    draggingYard = nil
                    view.allowsCameraControl = true
                }
            case .cancelled, .failed:
                draggingYard = nil
                view.allowsCameraControl = true
            default:
                break
            }
        }

        private func yardDragTarget(at point: CGPoint, in view: SCNView) -> (UUID, String)? {
            let hits = view.hitTest(point, options: [
                SCNHitTestOption.searchMode: SCNHitTestSearchMode.all.rawValue
            ])
            if let handle = hits.lazy.compactMap({ YardScene.handleKind(in: $0.node) }).first {
                return handle
            }
            if parent.selectedYardCameraID != nil,
               let camera = hits.lazy.compactMap({ YardScene.cameraID(in: $0.node) }).first {
                return (camera, "body")
            }
            return nil
        }

        private func floorPoint(in view: SCNView, screen: CGPoint, y: Float) -> SCNVector3? {
            let near = view.unprojectPoint(SCNVector3(Float(screen.x), Float(screen.y), 0))
            let far = view.unprojectPoint(SCNVector3(Float(screen.x), Float(screen.y), 1))
            let dy = far.y - near.y
            guard abs(dy) > 0.0001 else { return nil }
            let t = (y - near.y) / dy
            guard t.isFinite else { return nil }
            return SCNVector3(near.x + (far.x - near.x) * t, y, near.z + (far.z - near.z) * t)
        }

        private func furnitureID(at point: CGPoint, in view: SCNView) -> UUID? {
            let hits = view.hitTest(point, options: [
                SCNHitTestOption.searchMode: SCNHitTestSearchMode.all.rawValue
            ])
            for hit in hits {
                if let id = furnitureID(in: hit.node) {
                    return id
                }
            }
            return nil
        }

        private func furnitureID(in node: SCNNode) -> UUID? {
            var current: SCNNode? = node
            while let cursor = current {
                if let name = cursor.name, name.hasPrefix("furniture:"),
                   let id = UUID(uuidString: String(name.dropFirst("furniture:".count))) {
                    return id
                }
                current = cursor.parent
            }
            return nil
        }

        private func markupID(in node: SCNNode) -> UUID? {
            var current: SCNNode? = node
            while let cursor = current {
                if let name = cursor.name, name.hasPrefix("markup:"),
                   let id = UUID(uuidString: String(name.dropFirst("markup:".count))) {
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
