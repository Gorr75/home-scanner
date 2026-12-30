import Foundation

public enum DeviceKind: String, Codable, CaseIterable, Hashable, Sendable {
    case light
    case `switch`
    case sensor
    case climate
    case cover
    case fan
    case mediaPlayer = "media_player"
    case lock
    case other

    public var label: String {
        switch self {
        case .light: return "Light"
        case .switch: return "Switch"
        case .sensor: return "Sensor"
        case .climate: return "Climate"
        case .cover: return "Cover"
        case .fan: return "Fan"
        case .mediaPlayer: return "Media player"
        case .lock: return "Lock"
        case .other: return "Other"
        }
    }

    /// Typical mounting height in meters, used when a pin is first placed.
    public var defaultHeight: Double {
        switch self {
        case .light: return 2.35
        case .fan: return 2.2
        case .sensor, .climate: return 1.45
        case .switch, .lock, .cover: return 1.15
        case .mediaPlayer, .other: return 1.2
        }
    }

    public var symbolName: String {
        switch self {
        case .light: return "lightbulb"
        case .switch: return "switch.2"
        case .sensor: return "waveform.path.ecg"
        case .climate: return "thermometer.medium"
        case .cover: return "rectangle.split.3x1"
        case .fan: return "fanblades"
        case .mediaPlayer: return "play.rectangle"
        case .lock: return "lock"
        case .other: return "mappin"
        }
    }
}

/// A device marker in a room. `entityId` is optional until the pin is linked
/// to Home Assistant. Positions are meters in that room's scan space.
public struct DevicePin: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var roomId: UUID?
    public var name: String
    public var kind: DeviceKind
    public var entityId: String?
    public var position: Vec3
    /// Opening stand-in drawn at this pin. Nil infers from the name and entity.
    public var proxyKind: OpeningProxyKind?
    public var proxyWidth: Double?
    public var proxyHeight: Double?
    public var proxyDepth: Double?
    /// Point or spot for a light pin. Nil infers from mounting height.
    public var lightShape: SceneLightShape?

    public init(
        id: UUID,
        roomId: UUID?,
        name: String,
        kind: DeviceKind,
        entityId: String?,
        position: Vec3,
        proxyKind: OpeningProxyKind? = nil,
        proxyWidth: Double? = nil,
        proxyHeight: Double? = nil,
        proxyDepth: Double? = nil,
        lightShape: SceneLightShape? = nil
    ) {
        self.id = id
        self.roomId = roomId
        self.name = name
        self.kind = kind
        self.entityId = entityId
        self.position = position
        self.proxyKind = proxyKind
        self.proxyWidth = proxyWidth
        self.proxyHeight = proxyHeight
        self.proxyDepth = proxyDepth
        self.lightShape = lightShape
    }

    public var proxySize: OpeningProxySize {
        OpeningProxySize(
            width: proxyWidth ?? OpeningProxySize.default.width,
            height: proxyHeight ?? OpeningProxySize.default.height,
            depth: proxyDepth ?? OpeningProxySize.default.depth
        ).clamped()
    }

    public static func placed(
        in roomId: UUID,
        kind: DeviceKind,
        x: Double,
        z: Double,
        name: String? = nil
    ) -> DevicePin {
        DevicePin(
            id: UUID(),
            roomId: roomId,
            name: name ?? kind.label,
            kind: kind,
            entityId: nil,
            position: Vec3(x: x, y: kind.defaultHeight, z: z)
        )
    }

    public func moved(x: Double, z: Double) -> DevicePin {
        var copy = self
        copy.position = Vec3(x: x, y: position.y, z: z)
        return copy
    }

    public func moved(to position: Vec3) -> DevicePin {
        var copy = self
        copy.position = position
        return copy
    }
}

public struct RoomAssets: Codable, Equatable, Sendable {
    /// Path relative to the home directory, for example `rooms/<id>.usdz`.
    public var usdz: String?
    /// Apple's encoded `CapturedRoom`, relative to the home directory.
    public var capturedRoom: String?
    /// Coloured LiDAR cloud, for example `rooms/<id>.ply`. Nil on rooms scanned before point clouds were stored.
    public var pointCloud: String?

    public init(usdz: String? = nil, capturedRoom: String? = nil, pointCloud: String? = nil) {
        self.usdz = usdz
        self.capturedRoom = capturedRoom
        self.pointCloud = pointCloud
    }
}

public struct Room: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var floorPlan: FloorPlan
    public var assets: RoomAssets
    /// Storey index. `0` is the ground floor, positive is up, negative is below.
    /// Omitted from JSON when the room has not been assigned a floor.
    public var floor: Int?
    /// Camera saved from the 3D view, in this room's scan space.
    /// Omitted from JSON until someone taps Save viewpoint.
    public var viewpoint: CameraViewpoint?
    /// Picked floor finish. A scan photo still covers this when one is projected.
    public var flooring: FlooringMaterial?
    /// Catalog items placed in this room. Nil when the room has none, so older files stay unchanged.
    public var furniture: [PlacedFurniture]?
    /// Notes, photos, voice notes, and saved measurements. Nil when the room has none.
    public var annotations: [RoomAnnotation]?
    /// Appliances, catalog furniture, and items added by hand. Nil when the room has none.
    public var inventory: [InventoryItem]?

    public init(
        id: UUID,
        name: String,
        createdAt: Date,
        floorPlan: FloorPlan,
        assets: RoomAssets = RoomAssets(),
        floor: Int? = nil,
        viewpoint: CameraViewpoint? = nil,
        flooring: FlooringMaterial? = nil,
        furniture: [PlacedFurniture]? = nil,
        annotations: [RoomAnnotation]? = nil,
        inventory: [InventoryItem]? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.floorPlan = floorPlan
        self.assets = assets
        self.floor = floor
        self.viewpoint = viewpoint
        self.flooring = flooring
        self.furniture = furniture
        self.annotations = annotations
        self.inventory = inventory
    }
}

extension Room: Codable {
    enum CodingKeys: String, CodingKey {
        case id, name, createdAt, floorPlan, assets, floor, viewpoint, flooring, furniture, annotations, inventory
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        floorPlan = try container.decode(FloorPlan.self, forKey: .floorPlan)
        assets = try container.decodeIfPresent(RoomAssets.self, forKey: .assets) ?? RoomAssets()
        floor = try container.decodeIfPresent(Int.self, forKey: .floor)
        viewpoint = try container.decodeIfPresent(CameraViewpoint.self, forKey: .viewpoint)
        flooring = try container.decodeIfPresent(FlooringMaterial.self, forKey: .flooring)
        furniture = try container.decodeIfPresent([PlacedFurniture].self, forKey: .furniture)
        annotations = try container.decodeIfPresent([RoomAnnotation].self, forKey: .annotations)
        inventory = try container.decodeIfPresent([InventoryItem].self, forKey: .inventory)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(floorPlan, forKey: .floorPlan)
        try container.encode(assets, forKey: .assets)
        try container.encodeIfPresent(floor, forKey: .floor)
        try container.encodeIfPresent(viewpoint, forKey: .viewpoint)
        try container.encodeIfPresent(flooring, forKey: .flooring)
        try container.encodeIfPresent(furniture, forKey: .furniture)
        try container.encodeIfPresent(annotations, forKey: .annotations)
        try container.encodeIfPresent(inventory, forKey: .inventory)
    }
}

/// A merged multi-room result. Room plans stay in each scan's coordinates.
/// `placements` is the rigid move that puts a scan, and the pins in it, on the
/// shared floor. The sample apartment is authored already unified, so it has
/// no placements.
public struct StructureLink: Codable, Equatable, Sendable {
    public var builtAt: Date
    public var roomIds: [UUID]
    public var coordinatesAreUnified: Bool
    public var usdz: String?
    public var capturedStructure: String?
    public var overviewFloorPlan: FloorPlan?
    public var placements: [RoomPlacement]?
    public var overlaps: [RoomOverlap]?
    /// The merged USDZ still contains doubled walls, so the viewer draws placed rooms instead.
    public var shellWasRebuilt: Bool?

    public init(
        builtAt: Date,
        roomIds: [UUID],
        coordinatesAreUnified: Bool,
        usdz: String? = nil,
        capturedStructure: String? = nil,
        overviewFloorPlan: FloorPlan? = nil,
        placements: [RoomPlacement]? = nil,
        overlaps: [RoomOverlap]? = nil,
        shellWasRebuilt: Bool? = nil
    ) {
        self.builtAt = builtAt
        self.roomIds = roomIds
        self.coordinatesAreUnified = coordinatesAreUnified
        self.usdz = usdz
        self.capturedStructure = capturedStructure
        self.overviewFloorPlan = overviewFloorPlan
        self.placements = placements
        self.overlaps = overlaps
        self.shellWasRebuilt = shellWasRebuilt
    }
}

public struct Home: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    public var rooms: [Room]
    public var pins: [DevicePin]
    public var structure: StructureLink?
    /// Saved ARWorldMap for this home. Nil on homes scanned before place-lock existed.
    public var worldMap: ScanWorldMap?
    /// Outdoor LiDAR mesh, blueprint shell, textures, and alignment. Nil until someone scans or imports the outside.
    public var exterior: ExteriorSite?
    /// Outdoor camera pins with a view cone. Nil until someone places a camera, so older files stay unchanged.
    public var yardCameras: [YardCameraPin]?
    /// Named cameras for the living-home bottom bar. Nil until someone saves one.
    public var cameraBookmarks: [CameraBookmark]?
    /// Scene and script buttons on the living-home bottom bar.
    public var sceneShortcuts: [SceneShortcut]?

    public init(
        id: UUID,
        name: String,
        createdAt: Date,
        updatedAt: Date,
        rooms: [Room],
        pins: [DevicePin],
        structure: StructureLink? = nil,
        worldMap: ScanWorldMap? = nil,
        exterior: ExteriorSite? = nil,
        yardCameras: [YardCameraPin]? = nil,
        cameraBookmarks: [CameraBookmark]? = nil,
        sceneShortcuts: [SceneShortcut]? = nil
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.rooms = rooms
        self.pins = pins
        self.structure = structure
        self.worldMap = worldMap
        self.exterior = exterior
        self.yardCameras = yardCameras
        self.cameraBookmarks = cameraBookmarks
        self.sceneShortcuts = sceneShortcuts
    }

    public var placedCameraBookmarks: [CameraBookmark] {
        cameraBookmarks ?? []
    }

    public var placedSceneShortcuts: [SceneShortcut] {
        sceneShortcuts ?? []
    }

    public mutating func upsertBookmark(_ bookmark: CameraBookmark) {
        var list = cameraBookmarks ?? []
        if let index = list.firstIndex(where: { $0.id == bookmark.id }) {
            list[index] = bookmark
        } else {
            list.append(bookmark)
        }
        cameraBookmarks = list
    }

    public mutating func deleteBookmark(id: UUID) {
        cameraBookmarks?.removeAll { $0.id == id }
        if cameraBookmarks?.isEmpty == true { cameraBookmarks = nil }
    }

    public mutating func upsertShortcut(_ shortcut: SceneShortcut) {
        var list = sceneShortcuts ?? []
        if let index = list.firstIndex(where: { $0.id == shortcut.id }) {
            list[index] = shortcut
        } else {
            list.append(shortcut)
        }
        sceneShortcuts = list
    }

    public mutating func deleteShortcut(id: UUID) {
        sceneShortcuts?.removeAll { $0.id == id }
        if sceneShortcuts?.isEmpty == true { sceneShortcuts = nil }
    }

    public func room(id: UUID) -> Room? {
        rooms.first { $0.id == id }
    }

    public func pins(in roomId: UUID) -> [DevicePin] {
        pins.filter { $0.roomId == roomId }
    }

    public var coordinatesAreUnified: Bool {
        rooms.count <= 1 || structure?.coordinatesAreUnified == true
    }

    public mutating func upsertPin(_ pin: DevicePin) {
        if let index = pins.firstIndex(where: { $0.id == pin.id }) {
            pins[index] = pin
        } else {
            pins.append(pin)
        }
    }

    public mutating func deletePin(id: UUID) {
        pins.removeAll { $0.id == id }
    }

    public mutating func deleteRoom(id: UUID) {
        rooms.removeAll { $0.id == id }
        pins.removeAll { $0.roomId == id }
    }
}
