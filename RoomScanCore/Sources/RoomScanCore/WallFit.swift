import Foundation

/// Compares a coloured LiDAR cloud with RoomPlan's wall planes.
/// Points within 60 mm of a wall are grouped into 250 mm patches. Each patch
/// reports its median perpendicular offset. Patches past the tolerance are drift.
public enum WallFitCheck {
    public static let bandMeters: Double = 0.060
    public static let patchMeters: Double = 0.250
    public static let defaultToleranceMillimeters: Double = 10
    public static let minimumSamples = 4

    public static func clampTolerance(_ millimeters: Double) -> Double {
        let finite = millimeters.isFinite ? millimeters : defaultToleranceMillimeters
        return min(60, max(1, finite))
    }

    public static func evaluate(
        plan: FloorPlan,
        cloud: ColoredPointCloud,
        patchMeters: Double = WallFitCheck.patchMeters,
        bandMeters: Double = WallFitCheck.bandMeters
    ) -> WallFitReport {
        let patch = max(patchMeters, 0.05)
        let band = max(bandMeters, 0.001)
        var walls: [WallFitWall] = []
        walls.reserveCapacity(plan.walls.count)
        for (index, wall) in plan.walls.enumerated() {
            guard let frame = WallFrame(wall) else { continue }
            let openings = plan.openings.compactMap { frame.span(of: $0) }
            walls.append(measure(
                frame: frame,
                index: index,
                openings: openings,
                cloud: cloud,
                patch: patch,
                band: band
            ))
        }
        let expected = walls.reduce(0) { $0 + $1.expectedPatchCount }
        let covered = walls.reduce(0) { $0 + $1.coveredPatchCount }
        let coverage = expected == 0 ? 0 : Double(covered) / Double(expected)
        return WallFitReport(bandMeters: band, walls: walls, coverage: coverage)
    }

    private static func measure(
        frame: WallFrame,
        index: Int,
        openings: [OpeningSpan],
        cloud: ColoredPointCloud,
        patch: Double,
        band: Double
    ) -> WallFitWall {
        let columns = max(1, Int(ceil(frame.length / patch)))
        let rows = max(1, Int(ceil(frame.wall.height / patch)))
        var excluded = Array(repeating: false, count: columns * rows)
        var samples = Array(repeating: [Double](), count: columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let cell = cellBounds(column: column, row: row, columns: columns, rows: rows, frame: frame, patch: patch)
                let centerU = (cell.u0 + cell.u1) / 2
                let centerV = (cell.v0 + cell.v1) / 2
                if openings.contains(where: { $0.contains(u: centerU, v: centerV) }) {
                    excluded[row * columns + column] = true
                }
            }
        }
        for point in cloud.points {
            let rel = point.position - frame.origin
            let along = rel.dot(frame.direction)
            let height = point.position.y - frame.origin.y
            let signed = rel.dot(frame.normal)
            guard abs(signed) <= band else { continue }
            guard along >= -0.001, along <= frame.length + 0.001 else { continue }
            guard height >= -0.001, height <= frame.wall.height + 0.001 else { continue }
            var column = Int(floor(along / patch))
            var row = Int(floor(max(0, height) / patch))
            column = min(columns - 1, max(0, column))
            row = min(rows - 1, max(0, row))
            let slot = row * columns + column
            guard !excluded[slot] else { continue }
            samples[slot].append(signed * 1000)
        }
        var patches: [WallFitPatch] = []
        var expected = 0
        for row in 0..<rows {
            for column in 0..<columns {
                let slot = row * columns + column
                if excluded[slot] { continue }
                expected += 1
                let values = samples[slot]
                guard values.count >= minimumSamples else { continue }
                let cell = cellBounds(column: column, row: row, columns: columns, rows: rows, frame: frame, patch: patch)
                patches.append(WallFitPatch(
                    column: column,
                    row: row,
                    sampleCount: values.count,
                    medianOffsetMillimeters: median(values),
                    corners: frame.patchCorners(u0: cell.u0, u1: cell.u1, v0: cell.v0, v1: cell.v1)
                ))
            }
        }
        return WallFitWall(
            id: frame.wall.id,
            index: index,
            expectedPatchCount: expected,
            coveredPatchCount: patches.count,
            wallCorners: frame.wallCorners(),
            patches: patches
        )
    }

    private static func cellBounds(
        column: Int,
        row: Int,
        columns: Int,
        rows: Int,
        frame: WallFrame,
        patch: Double
    ) -> (u0: Double, u1: Double, v0: Double, v1: Double) {
        let u0 = Double(column) * patch
        let v0 = Double(row) * patch
        let u1 = column == columns - 1 ? frame.length : min(frame.length, u0 + patch)
        let v1 = row == rows - 1 ? frame.wall.height : min(frame.wall.height, v0 + patch)
        return (u0, max(u0, u1), v0, max(v0, v1))
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[middle - 1] + sorted[middle]) / 2
        }
        return sorted[middle]
    }
}

public struct WallFitReport: Equatable, Sendable {
    public var bandMeters: Double
    public var walls: [WallFitWall]
    /// Covered patches divided by patches that are on a wall and not inside an opening.
    public var coverage: Double

    public init(bandMeters: Double, walls: [WallFitWall], coverage: Double) {
        self.bandMeters = bandMeters
        self.walls = walls
        self.coverage = coverage
    }

    public func summary(toleranceMillimeters: Double) -> WallFitSummary {
        let tolerance = WallFitCheck.clampTolerance(toleranceMillimeters)
        var flagged = 0
        var covered = 0
        var expected = 0
        var worst: WallFitHighlight?
        for wall in walls {
            expected += wall.expectedPatchCount
            covered += wall.coveredPatchCount
            for patch in wall.patches {
                let over = abs(patch.medianOffsetMillimeters) > tolerance + 0.05
                if over { flagged += 1 }
                let candidate = WallFitHighlight(
                    wallID: wall.id,
                    wallIndex: wall.index,
                    wallCorners: wall.wallCorners,
                    patch: patch,
                    flagged: over
                )
                if worst == nil || abs(patch.medianOffsetMillimeters) > abs(worst!.patch.medianOffsetMillimeters) {
                    worst = candidate
                }
            }
        }
        return WallFitSummary(
            toleranceMillimeters: tolerance,
            bandMillimeters: Int((bandMeters * 1000).rounded()),
            wallCount: walls.count,
            expectedPatchCount: expected,
            coveredPatchCount: covered,
            flaggedPatchCount: flagged,
            coverage: expected == 0 ? 0 : Double(covered) / Double(expected),
            worst: worst
        )
    }
}

public struct WallFitWall: Equatable, Sendable, Identifiable {
    public var id: UUID
    /// Position in the floor plan, starting at 0.
    public var index: Int
    public var expectedPatchCount: Int
    public var coveredPatchCount: Int
    public var wallCorners: [Vec3]
    public var patches: [WallFitPatch]

    public init(
        id: UUID,
        index: Int,
        expectedPatchCount: Int,
        coveredPatchCount: Int,
        wallCorners: [Vec3],
        patches: [WallFitPatch]
    ) {
        self.id = id
        self.index = index
        self.expectedPatchCount = expectedPatchCount
        self.coveredPatchCount = coveredPatchCount
        self.wallCorners = wallCorners
        self.patches = patches
    }
}

public struct WallFitPatch: Equatable, Sendable {
    public var column: Int
    public var row: Int
    public var sampleCount: Int
    public var medianOffsetMillimeters: Double
    public var corners: [Vec3]

    public init(
        column: Int,
        row: Int,
        sampleCount: Int,
        medianOffsetMillimeters: Double,
        corners: [Vec3]
    ) {
        self.column = column
        self.row = row
        self.sampleCount = sampleCount
        self.medianOffsetMillimeters = medianOffsetMillimeters
        self.corners = corners
    }
}

public struct WallFitHighlight: Equatable, Sendable {
    public var wallID: UUID
    public var wallIndex: Int
    public var wallCorners: [Vec3]
    public var patch: WallFitPatch
    public var flagged: Bool

    public init(
        wallID: UUID,
        wallIndex: Int,
        wallCorners: [Vec3],
        patch: WallFitPatch,
        flagged: Bool
    ) {
        self.wallID = wallID
        self.wallIndex = wallIndex
        self.wallCorners = wallCorners
        self.patch = patch
        self.flagged = flagged
    }
}

public struct WallFitSummary: Equatable, Sendable {
    public var toleranceMillimeters: Double
    public var bandMillimeters: Int
    public var wallCount: Int
    public var expectedPatchCount: Int
    public var coveredPatchCount: Int
    public var flaggedPatchCount: Int
    public var coverage: Double
    public var worst: WallFitHighlight?

    public init(
        toleranceMillimeters: Double,
        bandMillimeters: Int,
        wallCount: Int,
        expectedPatchCount: Int,
        coveredPatchCount: Int,
        flaggedPatchCount: Int,
        coverage: Double,
        worst: WallFitHighlight?
    ) {
        self.toleranceMillimeters = toleranceMillimeters
        self.bandMillimeters = bandMillimeters
        self.wallCount = wallCount
        self.expectedPatchCount = expectedPatchCount
        self.coveredPatchCount = coveredPatchCount
        self.flaggedPatchCount = flaggedPatchCount
        self.coverage = coverage
        self.worst = worst
    }

    public var headline: String {
        if wallCount == 0 || expectedPatchCount == 0 {
            return "No wall surface to check"
        }
        if coveredPatchCount == 0 {
            return "No scan points within \(bandMillimeters) mm of the walls"
        }
        let percent = Int((coverage * 100).rounded())
        let tolerance = Self.millimeters(toleranceMillimeters)
        if flaggedPatchCount == 0 {
            return "Coverage \(percent)% · within \(tolerance) mm"
        }
        let patches = flaggedPatchCount == 1 ? "patch" : "patches"
        return "Coverage \(percent)% · \(flaggedPatchCount) \(patches) over \(tolerance) mm"
    }

    public var detail: String {
        guard coveredPatchCount > 0, let worst else {
            return coveredPatchCount == 0 ? "Scan the walls again to measure drift." : "Every covered patch is inside the tolerance."
        }
        let millimeters = Self.millimeters(abs(worst.patch.medianOffsetMillimeters))
        return "Worst wall \(worst.wallIndex + 1) · \(millimeters) mm off the plane"
    }

    private static func millimeters(_ value: Double) -> String {
        String(Int(abs(value).rounded()))
    }
}

private struct OpeningSpan {
    var u0: Double
    var u1: Double
    var v0: Double
    var v1: Double

    func contains(u: Double, v: Double) -> Bool {
        u >= u0 && u <= u1 && v >= v0 && v <= v1
    }
}

private struct WallFrame {
    var wall: WallSegment
    var origin: Vec3
    var direction: Vec3
    var normal: Vec3
    var length: Double

    init?(_ wall: WallSegment) {
        let delta = wall.end - wall.start
        let length = delta.horizontalLength
        guard length > 0.05, wall.height > 0.05 else { return nil }
        let direction = delta.flattened.normalized()
        self.wall = wall
        self.origin = wall.start
        self.direction = direction
        self.normal = Vec3(x: -direction.z, y: 0, z: direction.x)
        self.length = length
    }

    func span(of opening: Opening) -> OpeningSpan? {
        let rel = opening.center - origin
        let limit = max(wall.thickness, 0.2)
        guard abs(rel.dot(normal)) <= limit else { return nil }
        let along = rel.dot(direction)
        let halfWidth = opening.width / 2
        let halfHeight = opening.height / 2
        guard along + halfWidth >= 0, along - halfWidth <= length else { return nil }
        let height = opening.center.y - origin.y
        return OpeningSpan(
            u0: along - halfWidth,
            u1: along + halfWidth,
            v0: height - halfHeight,
            v1: height + halfHeight
        )
    }

    func wallCorners() -> [Vec3] {
        patchCorners(u0: 0, u1: length, v0: 0, v1: wall.height)
    }

    func patchCorners(u0: Double, u1: Double, v0: Double, v1: Double) -> [Vec3] {
        [
            point(u0, v0),
            point(u1, v0),
            point(u1, v1),
            point(u0, v1)
        ]
    }

    private func point(_ along: Double, _ height: Double) -> Vec3 {
        origin
            + direction.scaled(along)
            + Vec3(x: 0, y: height, z: 0)
            + normal.scaled(0.012)
    }
}
