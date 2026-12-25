import Foundation

/// Outdoor collision: exterior walls stay solid, and indoor doors cut a gap so a walk can pass outside.
public enum ExteriorWalk {
    public static func solids(exterior: ExteriorSite, indoor: [WallTabletRoomPose]) -> [WalkSolid] {
        let walls = exterior.alignedWalls
        let doors = indoor.flatMap { pose in
            pose.plan.openings.filter { WalkCollision.isPassable($0) }.map { opening in
                (opening: opening, offset: pose.offset)
            }
        }
        return walls.flatMap { wall in
            solids(wall: wall, doors: doors)
        }
    }

    private static func solids(
        wall: WallSegment,
        doors: [(opening: Opening, offset: Vec3)]
    ) -> [WalkSolid] {
        let length = wall.length
        guard length > 0.05 else { return [] }
        var gaps: [(start: Double, end: Double)] = []
        let dx = wall.end.x - wall.start.x
        let dz = wall.end.z - wall.start.z
        for door in doors {
            let center = door.opening.center + door.offset
            let along = ((center.x - wall.start.x) * dx + (center.z - wall.start.z) * dz) / max(length * length, 1e-6)
            let projected = Vec3(
                x: wall.start.x + dx * along,
                y: 0,
                z: wall.start.z + dz * along
            )
            let distance = ((center.x - projected.x) * (center.x - projected.x)
                + (center.z - projected.z) * (center.z - projected.z)).squareRoot()
            guard distance < 1.1, along > -0.05, along < 1.05 else { continue }
            let half = (door.opening.width / 2) / max(length, 0.05)
            gaps.append((max(0, along - half) * length, min(1, along + half) * length))
        }
        gaps.sort { $0.start < $1.start }
        var solids: [WalkSolid] = []
        var cursor = 0.0
        let ux = dx / length
        let uz = dz / length
        for gap in gaps {
            if gap.start - cursor > 0.04 {
                solids.append(WalkSolid(
                    start: WalkPoint(x: wall.start.x + ux * cursor, z: wall.start.z + uz * cursor),
                    end: WalkPoint(x: wall.start.x + ux * gap.start, z: wall.start.z + uz * gap.start),
                    thickness: max(wall.thickness, 0.08),
                    wallId: wall.id
                ))
            }
            cursor = max(cursor, gap.end)
        }
        if length - cursor > 0.04 {
            solids.append(WalkSolid(
                start: WalkPoint(x: wall.start.x + ux * cursor, z: wall.start.z + uz * cursor),
                end: WalkPoint(x: wall.end.x, z: wall.end.z),
                thickness: max(wall.thickness, 0.08),
                wallId: wall.id
            ))
        }
        return solids
    }
}
