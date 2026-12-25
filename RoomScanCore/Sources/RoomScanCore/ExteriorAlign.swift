import Foundation

public struct ExteriorAlignGuess: Equatable, Sendable {
    public var transform: RigidYaw
    public var sharesWorldMap: Bool
    public var usedFootprintFit: Bool

    public init(transform: RigidYaw, sharesWorldMap: Bool, usedFootprintFit: Bool) {
        self.transform = transform
        self.sharesWorldMap = sharesWorldMap
        self.usedFootprintFit = usedFootprintFit
    }
}

/// Places an exterior mesh around the aligned indoor rooms.
public enum ExteriorAlign {
    /// Shared ARKit world map keeps scan space. Otherwise the exterior footprint is fitted to the indoor outline.
    public static func guess(
        exteriorFootprint: [Vec3],
        indoorFootprint: [Vec3],
        sharesWorldMap: Bool
    ) -> ExteriorAlignGuess {
        if sharesWorldMap {
            return ExteriorAlignGuess(transform: .identity, sharesWorldMap: true, usedFootprintFit: false)
        }
        let fitted = footprintFit(exterior: exteriorFootprint, indoor: indoorFootprint)
        return ExteriorAlignGuess(transform: fitted, sharesWorldMap: false, usedFootprintFit: true)
    }

    /// Indoor outline from aligned room floors, or from wall endpoints when a room has no floor polygon.
    public static func indoorFootprint(for home: Home) -> [Vec3] {
        let poses = WallTabletLayout.poses(for: home)
        var points: [Vec3] = []
        for pose in poses where pose.storey == 0 || home.rooms.first(where: { $0.id == pose.roomId })?.floor == nil {
            if pose.plan.floors.contains(where: { $0.corners.count >= 3 }) {
                for floor in pose.plan.floors {
                    points.append(contentsOf: floor.corners.map { $0 + pose.offset })
                }
            } else {
                for wall in pose.plan.walls {
                    points.append(wall.start + pose.offset)
                    points.append(wall.end + pose.offset)
                }
            }
        }
        if points.isEmpty {
            for pose in poses {
                for wall in pose.plan.walls {
                    points.append(wall.start + pose.offset)
                    points.append(wall.end + pose.offset)
                }
            }
        }
        return SiteHull.convex(points.map { Vec3(x: $0.x, y: 0, z: $0.z) })
    }

    /// Yaw and translation that put `exterior` onto `indoor`. Size is unchanged.
    public static func footprintFit(exterior: [Vec3], indoor: [Vec3]) -> RigidYaw {
        guard exterior.count >= 2, indoor.count >= 2 else {
            return centroidShift(exterior: exterior, indoor: indoor)
        }
        let exteriorCenter = centroid(exterior)
        let indoorCenter = centroid(indoor)
        let exteriorEdge = longestEdge(exterior)
        let indoorEdge = longestEdge(indoor)
        let yaw = wrap(indoorEdge.angle - exteriorEdge.angle)
        let rotatedCenter = RigidYaw(yaw: yaw, translation: .zero).applying(exteriorCenter)
        return RigidYaw(
            yaw: yaw,
            translation: Vec3(
                x: indoorCenter.x - rotatedCenter.x,
                y: indoorCenter.y - rotatedCenter.y,
                z: indoorCenter.z - rotatedCenter.z
            )
        )
    }

    public static func applying(_ transform: RigidYaw, to mesh: SiteMesh) -> SiteMesh {
        mesh.transformed(by: transform)
    }

    public static func nudged(_ current: RigidYaw, dx: Double, dz: Double, dy: Double = 0, yawDelta: Double = 0) -> RigidYaw {
        RigidYaw(
            yaw: wrap(current.yaw + yawDelta),
            translation: Vec3(
                x: current.translation.x + dx,
                y: current.translation.y + dy,
                z: current.translation.z + dz
            )
        )
    }

    private static func centroidShift(exterior: [Vec3], indoor: [Vec3]) -> RigidYaw {
        let from = centroid(exterior)
        let to = centroid(indoor)
        return RigidYaw(
            yaw: 0,
            translation: Vec3(x: to.x - from.x, y: to.y - from.y, z: to.z - from.z)
        )
    }

    private static func centroid(_ points: [Vec3]) -> Vec3 {
        guard !points.isEmpty else { return .zero }
        let sum = points.reduce(Vec3.zero, +)
        let count = Double(points.count)
        return Vec3(x: sum.x / count, y: 0, z: sum.z / count)
    }

    private static func longestEdge(_ points: [Vec3]) -> (angle: Double, length: Double) {
        guard points.count >= 2 else { return (0, 0) }
        var best = (angle: 0.0, length: 0.0)
        for index in points.indices {
            let start = points[index]
            let end = points[(index + 1) % points.count]
            let dx = end.x - start.x
            let dz = end.z - start.z
            let length = (dx * dx + dz * dz).squareRoot()
            if length > best.length {
                best = (Trig.atan2(dz, dx), length)
            }
        }
        return best
    }

    private static func wrap(_ angle: Double) -> Double {
        var value = angle
        while value > Double.pi { value -= 2 * Double.pi }
        while value < -Double.pi { value += 2 * Double.pi }
        return value
    }
}
