import Foundation

/// Floor-plane point used by walk-around collision. Y is ignored; units are meters.
public struct WalkPoint: Equatable, Sendable {
    public var x: Double
    public var z: Double

    public init(x: Double, z: Double) {
        self.x = x
        self.z = z
    }

    public init(_ point: Vec3) {
        self.x = point.x
        self.z = point.z
    }

    public var vec3: Vec3 {
        Vec3(x: x, y: 0, z: z)
    }
}

/// A solid stretch of wall on the floor, after door and pass-through gaps are cut out.
public struct WalkSolid: Equatable, Sendable {
    public var start: WalkPoint
    public var end: WalkPoint
    public var thickness: Double
    public var wallId: UUID?

    public init(start: WalkPoint, end: WalkPoint, thickness: Double, wallId: UUID? = nil) {
        self.start = start
        self.end = end
        self.thickness = thickness
        self.wallId = wallId
    }

    public var length: Double {
        let dx = end.x - start.x
        let dz = end.z - start.z
        return (dx * dx + dz * dz).squareRoot()
    }
}

/// One drawable piece of a wall. A lintel sits above a door so the opening stays walkable.
public struct WalkWallPiece: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable {
        case solid
        case lintel
    }

    public var start: Vec3
    public var end: Vec3
    public var baseY: Double
    public var height: Double
    public var thickness: Double
    public var kind: Kind

    public init(start: Vec3, end: Vec3, baseY: Double, height: Double, thickness: Double, kind: Kind) {
        self.start = start
        self.end = end
        self.baseY = baseY
        self.height = height
        self.thickness = thickness
        self.kind = kind
    }
}

/// Circle-versus-wall collision on the floor. Doors and `.opening` gaps are passable.
/// Windows stay solid. The walker is a circle of `radius` that slides along walls.
public enum WalkCollision {
    public static let defaultRadius = 0.22
    public static let walkSpeed = 1.45
    public static let minPitch = -1.15
    public static let maxPitch = 1.15
    public static let defaultEyeHeight = 1.6
    public static let minEyeHeight = 1.2
    public static let maxEyeHeight = 2.0

    public static func clampPitch(_ pitch: Double) -> Double {
        min(maxPitch, max(minPitch, pitch))
    }

    public static func clampEyeHeight(_ height: Double) -> Double {
        min(maxEyeHeight, max(minEyeHeight, height))
    }

    /// True when the opening is a doorway or a plain pass-through, not a window.
    public static func isPassable(_ opening: Opening) -> Bool {
        opening.kind == .door || opening.kind == .opening
    }

    /// Solid wall pieces on one plan, already moved by `offset`.
    public static func solids(in plan: FloorPlan, offset: Vec3 = .zero) -> [WalkSolid] {
        plan.walls.flatMap { wall in
            solids(wall: wall, openings: plan.openings, offset: offset)
        }
    }

    public static func solids(wall: WallSegment, openings: [Opening], offset: Vec3 = .zero) -> [WalkSolid] {
        spans(on: wall, openings: openings, offset: offset, passableOnly: true).compactMap { span in
            let solid = WalkSolid(
                start: WalkPoint(span.start),
                end: WalkPoint(span.end),
                thickness: max(wall.thickness, 0.04),
                wallId: wall.id
            )
            return solid.length > 0.02 ? solid : nil
        }
    }

    /// Pieces the walk scene draws: full-height solids, plus a lintel over each door gap.
    public static func drawnPieces(wall: WallSegment, openings: [Opening], offset: Vec3 = .zero) -> [WalkWallPiece] {
        let start = wall.start + offset
        let end = wall.end + offset
        let dx = end.x - start.x
        let dz = end.z - start.z
        let length = (dx * dx + dz * dz).squareRoot()
        guard length > 0.02 else { return [] }
        let ux = dx / length
        let uz = dz / length
        let gaps = gapIntervals(on: wall, openings: openings, offset: offset)
        var pieces: [WalkWallPiece] = []
        var cursor = 0.0
        for gap in gaps {
            if gap.start - cursor > 0.02 {
                pieces.append(piece(
                    start: start, ux: ux, uz: uz,
                    from: cursor, to: gap.start,
                    baseY: start.y, height: wall.height, thickness: wall.thickness, kind: .solid
                ))
            }
            let lintelBase = start.y + min(max(gap.openingHeight, 0.4), wall.height)
            let lintelHeight = wall.height - (lintelBase - start.y)
            if lintelHeight > 0.05, gap.end - gap.start > 0.02 {
                pieces.append(piece(
                    start: start, ux: ux, uz: uz,
                    from: gap.start, to: gap.end,
                    baseY: lintelBase, height: lintelHeight, thickness: wall.thickness, kind: .lintel
                ))
            }
            cursor = max(cursor, gap.end)
        }
        if length - cursor > 0.02 {
            pieces.append(piece(
                start: start, ux: ux, uz: uz,
                from: cursor, to: length,
                baseY: start.y, height: wall.height, thickness: wall.thickness, kind: .solid
            ))
        }
        return pieces
    }

    /// Push `point` out of every solid. Used when a floor switch lands inside a wall.
    public static func separated(
        _ point: WalkPoint,
        solids: [WalkSolid],
        radius: Double = defaultRadius
    ) -> WalkPoint {
        var current = point
        for _ in 0..<8 {
            var moved = false
            for solid in solids {
                let next = pushOut(current, from: solid, radius: radius)
                if abs(next.x - current.x) > 1e-9 || abs(next.z - current.z) > 1e-9 {
                    current = next
                    moved = true
                }
            }
            if !moved { break }
        }
        return current
    }

    /// Move from `origin` by `delta`, sliding along walls. Large steps are split so a
    /// fast joystick or a tap-to-walk sample cannot tunnel through a thin wall.
    public static func moved(
        from origin: WalkPoint,
        deltaX: Double,
        deltaZ: Double,
        solids: [WalkSolid],
        radius: Double = defaultRadius
    ) -> WalkPoint {
        let distance = (deltaX * deltaX + deltaZ * deltaZ).squareRoot()
        guard distance > 1e-9 else {
            return separated(origin, solids: solids, radius: radius)
        }
        let step = max(radius * 0.45, 0.04)
        let count = max(1, Int((distance / step).rounded(.up)))
        let sx = deltaX / Double(count)
        let sz = deltaZ / Double(count)
        var current = separated(origin, solids: solids, radius: radius)
        for _ in 0..<count {
            current = slide(from: current, deltaX: sx, deltaZ: sz, solids: solids, radius: radius)
        }
        return current
    }

    /// True when the circle at `point` overlaps a solid.
    public static func hits(
        _ point: WalkPoint,
        solids: [WalkSolid],
        radius: Double = defaultRadius
    ) -> Bool {
        solids.contains { penetration(point, solid: $0, radius: radius) > 1e-6 }
    }

    /// Samples from `origin` toward `target`, stopping when a wall blocks further progress.
    public static func walkPath(
        from origin: WalkPoint,
        to target: WalkPoint,
        solids: [WalkSolid],
        radius: Double = defaultRadius,
        step: Double = 0.08
    ) -> [WalkPoint] {
        let dx = target.x - origin.x
        let dz = target.z - origin.z
        let distance = (dx * dx + dz * dz).squareRoot()
        guard distance > 1e-4 else { return [separated(origin, solids: solids, radius: radius)] }
        let count = max(1, Int((distance / max(step, 0.02)).rounded(.up)))
        var path = [separated(origin, solids: solids, radius: radius)]
        var current = path[0]
        for index in 1...count {
            let t = Double(index) / Double(count)
            let desired = WalkPoint(x: origin.x + dx * t, z: origin.z + dz * t)
            let next = moved(
                from: current,
                deltaX: desired.x - current.x,
                deltaZ: desired.z - current.z,
                solids: solids,
                radius: radius
            )
            let advanced = hypot(next.x - current.x, next.z - current.z)
            path.append(next)
            current = next
            if advanced < 0.004, hypot(desired.x - next.x, desired.z - next.z) > radius {
                break
            }
        }
        return path
    }

    // MARK: - Internals

    private struct GapInterval {
        var start: Double
        var end: Double
        var openingHeight: Double
    }

    private static func spans(
        on wall: WallSegment,
        openings: [Opening],
        offset: Vec3,
        passableOnly: Bool
    ) -> [(start: Vec3, end: Vec3)] {
        let start = wall.start + offset
        let end = wall.end + offset
        let dx = end.x - start.x
        let dz = end.z - start.z
        let length = (dx * dx + dz * dz).squareRoot()
        guard length > 0.02 else { return [] }
        let ux = dx / length
        let uz = dz / length
        let gaps = passableOnly ? gapIntervals(on: wall, openings: openings, offset: offset) : []
        var spans: [(Vec3, Vec3)] = []
        var cursor = 0.0
        for gap in gaps {
            if gap.start - cursor > 0.02 {
                spans.append((
                    Vec3(x: start.x + ux * cursor, y: start.y, z: start.z + uz * cursor),
                    Vec3(x: start.x + ux * gap.start, y: start.y, z: start.z + uz * gap.start)
                ))
            }
            cursor = max(cursor, gap.end)
        }
        if length - cursor > 0.02 {
            spans.append((
                Vec3(x: start.x + ux * cursor, y: start.y, z: start.z + uz * cursor),
                end
            ))
        }
        return spans
    }

    private static func gapIntervals(on wall: WallSegment, openings: [Opening], offset: Vec3) -> [GapInterval] {
        let start = wall.start + offset
        let end = wall.end + offset
        let dx = end.x - start.x
        let dz = end.z - start.z
        let length = (dx * dx + dz * dz).squareRoot()
        guard length > 0.02 else { return [] }
        let ux = dx / length
        let uz = dz / length
        let slack = max(wall.thickness, 0.12) + 0.1
        var gaps: [GapInterval] = []
        for opening in openings where isPassable(opening) {
            let center = opening.center + offset
            let projected = closestOnSegment(
                WalkPoint(center),
                start: WalkPoint(start),
                end: WalkPoint(end)
            )
            let dist = hypot(center.x - projected.point.x, center.z - projected.point.z)
            guard dist <= slack else { continue }
            let openingDirX = Trig.cos(opening.yaw)
            let openingDirZ = Trig.sin(opening.yaw)
            let alignment = abs(openingDirX * ux + openingDirZ * uz)
            guard alignment > 0.55 else { continue }
            let ends = opening.widthEndpoints
            let a = projectT(WalkPoint(ends.start + offset), start: WalkPoint(start), ux: ux, uz: uz)
            let b = projectT(WalkPoint(ends.end + offset), start: WalkPoint(start), ux: ux, uz: uz)
            var t0 = min(a, b)
            var t1 = max(a, b)
            t0 = max(0, t0)
            t1 = min(length, t1)
            guard t1 - t0 > 0.08 else { continue }
            gaps.append(GapInterval(start: t0, end: t1, openingHeight: opening.height))
        }
        gaps.sort { $0.start < $1.start }
        var merged: [GapInterval] = []
        for gap in gaps {
            if var last = merged.last, gap.start <= last.end + 0.02 {
                last.end = max(last.end, gap.end)
                last.openingHeight = max(last.openingHeight, gap.openingHeight)
                merged[merged.count - 1] = last
            } else {
                merged.append(gap)
            }
        }
        return merged
    }

    private static func piece(
        start: Vec3,
        ux: Double,
        uz: Double,
        from: Double,
        to: Double,
        baseY: Double,
        height: Double,
        thickness: Double,
        kind: WalkWallPiece.Kind
    ) -> WalkWallPiece {
        WalkWallPiece(
            start: Vec3(x: start.x + ux * from, y: start.y, z: start.z + uz * from),
            end: Vec3(x: start.x + ux * to, y: start.y, z: start.z + uz * to),
            baseY: baseY,
            height: height,
            thickness: thickness,
            kind: kind
        )
    }

    private static func slide(
        from origin: WalkPoint,
        deltaX: Double,
        deltaZ: Double,
        solids: [WalkSolid],
        radius: Double
    ) -> WalkPoint {
        var current = WalkPoint(x: origin.x + deltaX, z: origin.z + deltaZ)
        var remainX = deltaX
        var remainZ = deltaZ
        for _ in 0..<6 {
            var hit: WalkSolid?
            var deepest = 0.0
            for solid in solids {
                let depth = penetration(current, solid: solid, radius: radius)
                if depth > deepest {
                    deepest = depth
                    hit = solid
                }
            }
            guard let solid = hit, deepest > 1e-6 else { break }
            current = pushOut(current, from: solid, radius: radius)
            let tx = solid.end.x - solid.start.x
            let tz = solid.end.z - solid.start.z
            let length = (tx * tx + tz * tz).squareRoot()
            guard length > 1e-9 else { break }
            let ux = tx / length
            let uz = tz / length
            let along = remainX * ux + remainZ * uz
            remainX = ux * along
            remainZ = uz * along
            current = WalkPoint(x: origin.x + remainX, z: origin.z + remainZ)
            current = separated(current, solids: solids, radius: radius)
        }
        return separated(current, solids: solids, radius: radius)
    }

    private static func pushOut(_ point: WalkPoint, from solid: WalkSolid, radius: Double) -> WalkPoint {
        let closest = closestOnSegment(point, start: solid.start, end: solid.end)
        let clearance = radius + max(solid.thickness, 0.04) / 2
        var dx = point.x - closest.point.x
        var dz = point.z - closest.point.z
        var dist = (dx * dx + dz * dz).squareRoot()
        if dist < 1e-8 {
            let tx = solid.end.x - solid.start.x
            let tz = solid.end.z - solid.start.z
            let length = (tx * tx + tz * tz).squareRoot()
            if length > 1e-9 {
                dx = -tz / length
                dz = tx / length
            } else {
                dx = 1
                dz = 0
            }
            dist = 0
        }
        guard dist < clearance else { return point }
        let nx = dist < 1e-8 ? dx : dx / dist
        let nz = dist < 1e-8 ? dz : dz / dist
        return WalkPoint(x: closest.point.x + nx * clearance, z: closest.point.z + nz * clearance)
    }

    private static func penetration(_ point: WalkPoint, solid: WalkSolid, radius: Double) -> Double {
        let closest = closestOnSegment(point, start: solid.start, end: solid.end)
        let dist = hypot(point.x - closest.point.x, point.z - closest.point.z)
        return radius + max(solid.thickness, 0.04) / 2 - dist
    }

    private static func closestOnSegment(
        _ point: WalkPoint,
        start: WalkPoint,
        end: WalkPoint
    ) -> (point: WalkPoint, t: Double) {
        let dx = end.x - start.x
        let dz = end.z - start.z
        let length2 = dx * dx + dz * dz
        guard length2 > 1e-12 else { return (start, 0) }
        var t = ((point.x - start.x) * dx + (point.z - start.z) * dz) / length2
        t = min(1, max(0, t))
        return (WalkPoint(x: start.x + dx * t, z: start.z + dz * t), t)
    }

    private static func projectT(_ point: WalkPoint, start: WalkPoint, ux: Double, uz: Double) -> Double {
        (point.x - start.x) * ux + (point.z - start.z) * uz
    }
}
