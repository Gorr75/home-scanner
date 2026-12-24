import Foundation

/// One room placed in the whole-house kiosk. A missing `floor` sits on storey 0.
public struct WallTabletRoomPose: Equatable, Sendable, Identifiable {
    public var roomId: UUID
    public var name: String
    public var storey: Int
    public var offset: Vec3
    public var placement: RigidYaw
    /// Plan already moved by `placement` when alignment changed the display.
    public var plan: FloorPlan
    public var furniture: [PlacedFurniture]
    public var flooring: FlooringMaterial?
    /// Saved camera in the room's scan space. Nil until someone saves a viewpoint.
    public var viewpoint: CameraViewpoint?
    public var bounds: AABB
    public var centroid: Vec3

    public var id: UUID { roomId }

    public init(
        roomId: UUID,
        name: String,
        storey: Int,
        offset: Vec3,
        placement: RigidYaw,
        plan: FloorPlan,
        furniture: [PlacedFurniture],
        flooring: FlooringMaterial?,
        viewpoint: CameraViewpoint?,
        bounds: AABB,
        centroid: Vec3
    ) {
        self.roomId = roomId
        self.name = name
        self.storey = storey
        self.offset = offset
        self.placement = placement
        self.plan = plan
        self.furniture = furniture
        self.flooring = flooring
        self.viewpoint = viewpoint
        self.bounds = bounds
        self.centroid = centroid
    }
}

/// Whole-house placement for wall-tablet mode.
/// Rooms on one floor keep `RoomAlignment`. Storeys stack at `FloorStack.storyHeight`.
/// A room with no floor sits on the ground storey.
public enum WallTabletLayout {
    public static func storey(for room: Room) -> Int {
        room.floor ?? 0
    }

    public static func poses(for home: Home) -> [WallTabletRoomPose] {
        let applied = RoomAlignment.applied(to: home)
        let hidden = Set(applied.suppressedRoomIds)
        let visible = home.rooms.filter { !hidden.contains($0.id) }
        let framed = visible.map(roomOnGroundIfUnassigned)
        let frames = FloorPlanLayout.frames(
            rooms: framed,
            coordinatesAreUnified: home.coordinatesAreUnified
        )
        return visible.enumerated().map { _, room in
            let storey = storey(for: room)
            let placement = applied.changesDisplay
                ? (applied.placement(for: room.id)?.transform ?? .identity)
                : .identity
            let plan = applied.changesDisplay
                ? room.floorPlan.transformed(by: placement)
                : room.floorPlan
            let furniture = applied.changesDisplay
                ? room.placedFurniture.map { $0.transformed(by: placement) }
                : room.placedFurniture
            var offset = frames.first { $0.roomId == room.id }?.offset ?? .zero
            if applied.changesDisplay {
                offset = .zero
            }
            offset.y += FloorStack.elevation(for: storey)
            let local = FloorPlanGeometry.bounds(of: plan, furniture: furniture)
            let bounds = local.translated(by: offset)
            return WallTabletRoomPose(
                roomId: room.id,
                name: room.name,
                storey: storey,
                offset: offset,
                placement: placement,
                plan: plan,
                furniture: furniture,
                flooring: room.flooring,
                viewpoint: room.viewpoint,
                bounds: bounds,
                centroid: Vec3(
                    x: bounds.center.x,
                    y: bounds.min.y + 1.2,
                    z: bounds.center.z
                )
            )
        }
    }

    public static func worldBounds(of poses: [WallTabletRoomPose]) -> AABB {
        guard let first = poses.first else {
            return AABB(min: .zero, max: Vec3(x: 1, y: 1, z: 1))
        }
        return poses.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }
    }

    /// Default orbit that frames every stacked room.
    public static func wholeHouseViewpoint(for home: Home) -> CameraViewpoint {
        framed(on: worldBounds(of: poses(for: home)))
    }

    /// Saved viewpoint moved into kiosk space, or a clean framing of that room.
    public static func focusViewpoint(for pose: WallTabletRoomPose) -> CameraViewpoint {
        if let saved = pose.viewpoint {
            let moved = saved.transformed(by: pose.placement)
            return CameraViewpoint(
                position: moved.position + pose.offset,
                target: moved.target + pose.offset,
                fieldOfView: moved.fieldOfView
            )
        }
        return framed(on: pose.bounds)
    }

    public static func framed(on box: AABB) -> CameraViewpoint {
        let center = box.center
        let span = max(box.size.x, box.size.z, 1.6)
        return CameraViewpoint(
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
    }

    /// Display position of a pin in kiosk space.
    public static func displayPosition(of pin: DevicePin, poses: [WallTabletRoomPose]) -> Vec3 {
        guard let roomId = pin.roomId, let pose = poses.first(where: { $0.roomId == roomId }) else {
            return pin.position
        }
        return pose.placement.applying(pin.position) + pose.offset
    }

    private static func roomOnGroundIfUnassigned(_ room: Room) -> Room {
        guard room.floor == nil else { return room }
        var copy = room
        copy.floor = 0
        return copy
    }
}
