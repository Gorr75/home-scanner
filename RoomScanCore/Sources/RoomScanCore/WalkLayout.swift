import Foundation

/// First-person pose in whole-house display space. Yaw 0 looks toward +Z.
public struct WalkPose: Equatable, Sendable {
    public var x: Double
    public var z: Double
    public var storey: Int
    public var yaw: Double
    public var pitch: Double {
        didSet { pitch = WalkCollision.clampPitch(pitch) }
    }
    public var eyeHeight: Double {
        didSet { eyeHeight = WalkCollision.clampEyeHeight(eyeHeight) }
    }

    public init(
        x: Double,
        z: Double,
        storey: Int,
        yaw: Double,
        pitch: Double = 0,
        eyeHeight: Double = WalkCollision.defaultEyeHeight
    ) {
        self.x = x
        self.z = z
        self.storey = storey
        self.yaw = yaw
        self.pitch = WalkCollision.clampPitch(pitch)
        self.eyeHeight = WalkCollision.clampEyeHeight(eyeHeight)
    }

    public var floorY: Double {
        FloorStack.elevation(for: storey)
    }

    public var position: Vec3 {
        Vec3(x: x, y: floorY + eyeHeight, z: z)
    }

    public var lookTarget: Vec3 {
        let clamped = WalkCollision.clampPitch(pitch)
        let cp = Trig.cos(clamped)
        let sp = Trig.sin(clamped)
        let sy = Trig.sin(yaw)
        let cy = Trig.cos(yaw)
        return Vec3(
            x: x + sy * cp,
            y: floorY + eyeHeight + sp,
            z: z + cy * cp
        )
    }

    public var point: WalkPoint {
        WalkPoint(x: x, z: z)
    }

    public func facing(towardX tx: Double, z tz: Double) -> WalkPose {
        var copy = self
        copy.yaw = Trig.atan2(tx - x, tz - z)
        return copy
    }
}

/// Collision solids and rooms for one aligned, stacked house.
public struct WalkWorld: Equatable, Sendable {
    public var poses: [WallTabletRoomPose]
    public var storeys: [Int]
    public var solidsByStorey: [Int: [WalkSolid]]

    public init(poses: [WallTabletRoomPose], storeys: [Int], solidsByStorey: [Int: [WalkSolid]]) {
        self.poses = poses
        self.storeys = storeys
        self.solidsByStorey = solidsByStorey
    }

    public func solids(on storey: Int) -> [WalkSolid] {
        solidsByStorey[storey] ?? []
    }

    public func rooms(on storey: Int) -> [WallTabletRoomPose] {
        poses.filter { $0.storey == storey }
    }
}

/// Builds the walk-around world from the same placement the wall tablet uses.
public enum WalkLayout {
    public static func world(for home: Home) -> WalkWorld {
        let poses = WallTabletLayout.poses(for: home)
        var solidsByStorey: [Int: [WalkSolid]] = [:]
        var storeys: [Int] = []
        for pose in poses {
            if !storeys.contains(pose.storey) {
                storeys.append(pose.storey)
            }
            let solids = WalkCollision.solids(in: pose.plan, offset: pose.offset)
            solidsByStorey[pose.storey, default: []].append(contentsOf: solids)
        }
        if let exterior = home.exterior {
            let outdoor = ExteriorWalk.solids(exterior: exterior, indoor: poses)
            solidsByStorey[0, default: []].append(contentsOf: outdoor)
            if !storeys.contains(0) { storeys.append(0) }
        }
        storeys.sort()
        if storeys.isEmpty { storeys = [0] }
        return WalkWorld(poses: poses, storeys: storeys, solidsByStorey: solidsByStorey)
    }

    /// Start in `roomID` when that room is visible, otherwise the largest room.
    /// The camera stands inside and looks toward the room centre.
    public static func startPose(
        in home: Home,
        roomID: UUID? = nil,
        eyeHeight: Double = WalkCollision.defaultEyeHeight
    ) -> WalkPose {
        let world = world(for: home)
        let height = WalkCollision.clampEyeHeight(eyeHeight)
        let pose = chosenRoom(in: world, roomID: roomID)
        guard let pose else {
            return WalkPose(x: 0, z: 0, storey: world.storeys.first ?? 0, yaw: 0, eyeHeight: height)
        }
        let solids = world.solids(on: pose.storey)
        let centre = roomCentre(pose)
        var stand = insetStart(in: pose, toward: centre)
        stand = WalkCollision.separated(stand, solids: solids)
        if WalkCollision.hits(stand, solids: solids) {
            stand = WalkCollision.separated(WalkPoint(x: centre.x, z: centre.z), solids: solids)
        }
        var walk = WalkPose(
            x: stand.x,
            z: stand.z,
            storey: pose.storey,
            yaw: 0,
            eyeHeight: height
        )
        let lookX = abs(centre.x - stand.x) + abs(centre.z - stand.z) > 0.15 ? centre.x : centre.x + 0.4
        let lookZ = abs(centre.x - stand.x) + abs(centre.z - stand.z) > 0.15 ? centre.z : centre.z
        walk = walk.facing(towardX: lookX, z: lookZ)
        return walk
    }

    /// Keep the same floor XY and stand on `storey`. Collision is resolved on the new floor.
    public static func switched(
        _ pose: WalkPose,
        to storey: Int,
        world: WalkWorld
    ) -> WalkPose {
        var next = pose
        next.storey = storey
        let solids = world.solids(on: storey)
        var point = WalkCollision.separated(pose.point, solids: solids)
        if WalkCollision.hits(point, solids: solids), let room = largestRoom(on: storey, in: world) {
            let centre = roomCentre(room)
            point = WalkCollision.separated(WalkPoint(x: centre.x, z: centre.z), solids: solids)
        }
        next.x = point.x
        next.z = point.z
        return next
    }

    public static func room(containing pose: WalkPose, in world: WalkWorld) -> WallTabletRoomPose? {
        let rooms = world.rooms(on: pose.storey)
        if let match = rooms.first(where: { contains(pose.point, room: $0) }) {
            return match
        }
        return rooms.min { lhs, rhs in
            hypot(lhs.centroid.x - pose.x, lhs.centroid.z - pose.z)
                < hypot(rhs.centroid.x - pose.x, rhs.centroid.z - pose.z)
        }
    }

    public static func largestRoom(in world: WalkWorld) -> WallTabletRoomPose? {
        world.poses.max { lhs, rhs in
            MeasurementMath.floorArea(of: lhs.plan) < MeasurementMath.floorArea(of: rhs.plan)
        }
    }

    public static func largestRoom(on storey: Int, in world: WalkWorld) -> WallTabletRoomPose? {
        world.rooms(on: storey).max { lhs, rhs in
            MeasurementMath.floorArea(of: lhs.plan) < MeasurementMath.floorArea(of: rhs.plan)
        }
    }

    private static func chosenRoom(in world: WalkWorld, roomID: UUID?) -> WallTabletRoomPose? {
        if let roomID, let match = world.poses.first(where: { $0.roomId == roomID }) {
            return match
        }
        return largestRoom(in: world)
    }

    private static func roomCentre(_ pose: WallTabletRoomPose) -> Vec3 {
        if let floor = pose.plan.floors.first, floor.corners.count >= 3 {
            let count = Double(floor.corners.count)
            let sum = floor.corners.reduce(Vec3.zero, +)
            return Vec3(
                x: sum.x / count + pose.offset.x,
                y: pose.offset.y,
                z: sum.z / count + pose.offset.z
            )
        }
        return Vec3(x: pose.centroid.x, y: pose.offset.y, z: pose.centroid.z)
    }

    /// Stand a short way in from a door, looking into the room. Falls back to the centre.
    private static func insetStart(in pose: WallTabletRoomPose, toward centre: Vec3) -> WalkPoint {
        let doors = pose.plan.openings.filter { WalkCollision.isPassable($0) }
        if let door = doors.first {
            let doorPoint = door.center + pose.offset
            var dx = centre.x - doorPoint.x
            var dz = centre.z - doorPoint.z
            let length = (dx * dx + dz * dz).squareRoot()
            if length > 0.2 {
                dx /= length
                dz /= length
                return WalkPoint(x: doorPoint.x + dx * 0.7, z: doorPoint.z + dz * 0.7)
            }
        }
        return WalkPoint(x: centre.x, z: centre.z)
    }

    private static func contains(_ point: WalkPoint, room: WallTabletRoomPose) -> Bool {
        let box = room.bounds
        return point.x >= box.min.x - 0.2
            && point.x <= box.max.x + 0.2
            && point.z >= box.min.z - 0.2
            && point.z <= box.max.z + 0.2
    }
}
