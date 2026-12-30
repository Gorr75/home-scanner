import Foundation

/// Scale, yaw around Y, and a translation. Photogrammetry models may need a uniform scale.
public struct SimilarityYaw: Equatable, Sendable {
    public var scale: Double
    public var yaw: Double
    public var translation: Vec3

    public init(scale: Double, yaw: Double, translation: Vec3) {
        self.scale = scale
        self.yaw = yaw
        self.translation = translation
    }

    public static let identity = SimilarityYaw(scale: 1, yaw: 0, translation: .zero)

    public func applying(_ point: Vec3) -> Vec3 {
        let scaled = point.scaled(scale)
        return RigidYaw(yaw: yaw, translation: translation).applying(scaled)
    }

    public func inverseApplying(_ point: Vec3) -> Vec3 {
        let local = RigidYaw(yaw: yaw, translation: translation).inverse().applying(point)
        let factor = abs(scale) < 1e-9 ? 1 : 1 / scale
        return local.scaled(factor)
    }

    public func nudged(dx: Double = 0, dy: Double = 0, dz: Double = 0, yawDelta: Double = 0, scaleFactor: Double = 1) -> SimilarityYaw {
        SimilarityYaw(
            scale: max(0.01, scale * scaleFactor),
            yaw: PhotogrammetryAlign.wrap(yaw + yawDelta),
            translation: Vec3(x: translation.x + dx, y: translation.y + dy, z: translation.z + dz)
        )
    }
}

public struct SimilarityYawRecord: Codable, Equatable, Sendable {
    public var scale: Double
    public var yaw: Double
    public var translation: Vec3

    public init(scale: Double, yaw: Double, translation: Vec3) {
        self.scale = scale
        self.yaw = yaw
        self.translation = translation
    }

    public init(_ value: SimilarityYaw) {
        scale = value.scale
        yaw = value.yaw
        translation = value.translation
    }

    public static let identity = SimilarityYawRecord(scale: 1, yaw: 0, translation: .zero)

    public var similarity: SimilarityYaw {
        SimilarityYaw(scale: scale, yaw: yaw, translation: translation)
    }
}

public enum PhotogrammetryAlignMethod: String, Codable, Sendable, Equatable {
    case gps
    case icp
    case plane
    case threePoint
    case footprint
    case manual
}

public struct PhotogrammetryAlignResult: Equatable, Sendable {
    public var transform: SimilarityYaw
    public var method: PhotogrammetryAlignMethod
    /// Root-mean-square residual after alignment, in meters.
    public var errorMeters: Double
    public var summary: String

    public init(transform: SimilarityYaw, method: PhotogrammetryAlignMethod, errorMeters: Double, summary: String) {
        self.transform = transform
        self.method = method
        self.errorMeters = errorMeters
        self.summary = summary
    }

    public var errorCentimeters: Double { errorMeters * 100 }
}

public enum PhotogrammetryAlign {
    /// GPS when the mesh was georeferenced, otherwise ICP or a plane fit against the exterior.
    public static func auto(
        mesh: PhotogrammetryMesh,
        exterior: SiteMesh?,
        indoorFootprint: [Vec3],
        georeference: PhotogrammetryGeoreference?,
        homeOrigin: Georeference?
    ) -> PhotogrammetryAlignResult {
        if georeference?.origin != nil, homeOrigin != nil || georeference?.projectedVertices == true {
            let fitted = againstTarget(mesh: mesh, exterior: exterior, indoorFootprint: indoorFootprint, allowScale: false)
            let error = fitted.errorMeters
            return PhotogrammetryAlignResult(
                transform: fitted.transform,
                method: .gps,
                errorMeters: error,
                summary: "Georeferenced mesh placed in local meters, then fitted to the existing scans. Error \(formatCM(error))."
            )
        }
        if let exterior, !exterior.isEmpty {
            let icp = icp(source: mesh.samplePoints(), target: exterior.vertices, allowScale: needsScale(mesh))
            return PhotogrammetryAlignResult(
                transform: icp.transform,
                method: .icp,
                errorMeters: icp.errorMeters,
                summary: "ICP against the outdoor LiDAR mesh. Error \(formatCM(icp.errorMeters))."
            )
        }
        let plane = planeFit(mesh: mesh)
        let footprint = footprintFit(mesh: mesh.applying(plane.transform), indoor: indoorFootprint)
        let combined = SimilarityYaw(
            scale: plane.transform.scale * footprint.scale,
            yaw: wrap(plane.transform.yaw + footprint.yaw),
            translation: footprint.applying(plane.transform.translation)
        )
        let moved = mesh.applying(combined)
        let error = rmsToFootprint(moved.samplePoints(limit: 400), indoorFootprint)
        return PhotogrammetryAlignResult(
            transform: combined,
            method: indoorFootprint.count >= 2 ? .footprint : .plane,
            errorMeters: error,
            summary: "Ground plane and indoor outline. Error \(formatCM(error))."
        )
    }

    /// Three matching points on the photogrammetry model and on the existing home.
    public static func threePoint(source: [Vec3], target: [Vec3]) -> PhotogrammetryAlignResult? {
        guard source.count >= 3, target.count >= 3 else { return nil }
        let transform = similarity(source: Array(source.prefix(3)), target: Array(target.prefix(3)), allowScale: true)
        let moved = source.prefix(3).map { transform.applying($0) }
        let error = rmsPairs(Array(moved), Array(target.prefix(3)))
        return PhotogrammetryAlignResult(
            transform: transform,
            method: .threePoint,
            errorMeters: error,
            summary: "Three matching points. Error \(formatCM(error))."
        )
    }

    public static func icp(
        source: [Vec3],
        target: [Vec3],
        allowScale: Bool,
        iterations: Int = 12
    ) -> (transform: SimilarityYaw, errorMeters: Double) {
        guard source.count >= 3, target.count >= 3 else {
            return (.identity, .infinity)
        }
        var transform = centroidGuess(source: source, target: target, allowScale: allowScale)
        var error = Double.infinity
        let sample = subsample(source, limit: 800)
        for _ in 0..<iterations {
            var matchedSource: [Vec3] = []
            var matchedTarget: [Vec3] = []
            matchedSource.reserveCapacity(sample.count)
            matchedTarget.reserveCapacity(sample.count)
            for point in sample {
                let moved = transform.applying(point)
                matchedSource.append(point)
                matchedTarget.append(nearest(moved, in: target))
            }
            transform = similarity(source: matchedSource, target: matchedTarget, allowScale: allowScale)
            error = rmsPairs(matchedSource.map { transform.applying($0) }, matchedTarget)
        }
        return (transform, error)
    }

    public static func planeFit(mesh: PhotogrammetryMesh) -> PhotogrammetryAlignResult {
        let points = mesh.samplePoints(limit: 1_200)
        guard points.count >= 3 else {
            return PhotogrammetryAlignResult(transform: .identity, method: .plane, errorMeters: 0, summary: "Not enough points to fit a ground plane.")
        }
        let ground = lowestBand(points)
        let normal = planeNormal(ground)
        let tilt = Trig.atan2(normal.x, normal.y)
        // Yaw stays; height slides so the plane sits on Y = 0. A full tilt needs a 3D rotation,
        // which SimilarityYaw does not store, so a steep tilt is reported in the error.
        let height = ground.map(\.y).reduce(0, +) / Double(ground.count)
        let transform = SimilarityYaw(scale: 1, yaw: 0, translation: Vec3(x: 0, y: -height, z: 0))
        let residual = ground.map { abs(($0.y - height)) }.reduce(0, +) / Double(ground.count)
        let tiltError = abs(tilt) * 0.5
        return PhotogrammetryAlignResult(
            transform: transform,
            method: .plane,
            errorMeters: residual + tiltError,
            summary: "Ground plane shifted onto Y = 0. Error \(formatCM(residual + tiltError))."
        )
    }

    public static func errorMeters(mesh: PhotogrammetryMesh, transform: SimilarityYaw, target: [Vec3]) -> Double {
        guard !target.isEmpty else { return 0 }
        let moved = mesh.samplePoints(limit: 600).map { transform.applying($0) }
        guard !moved.isEmpty else { return 0 }
        let sum = moved.reduce(0.0) { partial, point in
            let match = nearest(point, in: target)
            let delta = point - match
            return partial + delta.dot(delta)
        }
        return (sum / Double(moved.count)).squareRoot()
    }

    public static func formatCM(_ meters: Double) -> String {
        guard meters.isFinite else { return "unknown" }
        return String(format: "%.1f cm", meters * 100)
    }

    private static func againstTarget(
        mesh: PhotogrammetryMesh,
        exterior: SiteMesh?,
        indoorFootprint: [Vec3],
        allowScale: Bool
    ) -> (transform: SimilarityYaw, errorMeters: Double) {
        if let exterior, !exterior.isEmpty {
            return icp(source: mesh.samplePoints(), target: exterior.vertices, allowScale: allowScale)
        }
        let fitted = footprintFit(mesh: mesh, indoor: indoorFootprint)
        let error = rmsToFootprint(mesh.applying(fitted).samplePoints(limit: 400), indoorFootprint)
        return (fitted, error)
    }

    private static func needsScale(_ mesh: PhotogrammetryMesh) -> Bool {
        guard let box = mesh.bounds else { return false }
        let longest = max(box.size.x, box.size.z)
        return longest < 2 || longest > 250
    }

    private static func footprintFit(mesh: PhotogrammetryMesh, indoor: [Vec3]) -> SimilarityYaw {
        let rigid = ExteriorAlign.footprintFit(exterior: mesh.footprint(), indoor: indoor)
        return SimilarityYaw(scale: 1, yaw: rigid.yaw, translation: rigid.translation)
    }

    private static func centroidGuess(source: [Vec3], target: [Vec3], allowScale: Bool) -> SimilarityYaw {
        similarity(source: source, target: target, allowScale: allowScale)
    }

    /// Yaw-only similarity. Scale comes from horizontal RMS radii when asked.
    static func similarity(source: [Vec3], target: [Vec3], allowScale: Bool) -> SimilarityYaw {
        let count = min(source.count, target.count)
        guard count >= 1 else { return .identity }
        let sourceCenter = centroid(Array(source.prefix(count)))
        let targetCenter = centroid(Array(target.prefix(count)))
        var sourceRadius = 0.0
        var targetRadius = 0.0
        var cosine = 0.0
        var sine = 0.0
        for index in 0..<count {
            let s = source[index] - sourceCenter
            let t = target[index] - targetCenter
            sourceRadius += s.x * s.x + s.z * s.z
            targetRadius += t.x * t.x + t.z * t.z
            cosine += s.x * t.x + s.z * t.z
            sine += s.x * t.z - s.z * t.x
        }
        let yaw = Trig.atan2(sine, cosine)
        var scale = 1.0
        if allowScale, sourceRadius > 1e-8 {
            scale = (targetRadius / sourceRadius).squareRoot()
        }
        let rotated = SimilarityYaw(scale: scale, yaw: yaw, translation: .zero).applying(sourceCenter)
        return SimilarityYaw(
            scale: scale,
            yaw: yaw,
            translation: Vec3(
                x: targetCenter.x - rotated.x,
                y: targetCenter.y - rotated.y,
                z: targetCenter.z - rotated.z
            )
        )
    }

    private static func centroid(_ points: [Vec3]) -> Vec3 {
        guard !points.isEmpty else { return .zero }
        let sum = points.reduce(Vec3.zero, +)
        return sum.scaled(1 / Double(points.count))
    }

    private static func nearest(_ point: Vec3, in cloud: [Vec3]) -> Vec3 {
        var best = cloud[0]
        var bestDistance = Double.infinity
        let step = max(1, cloud.count / 4_000)
        var index = 0
        while index < cloud.count {
            let candidate = cloud[index]
            let delta = candidate - point
            let distance = delta.dot(delta)
            if distance < bestDistance {
                bestDistance = distance
                best = candidate
            }
            index += step
        }
        return best
    }

    private static func rmsPairs(_ source: [Vec3], _ target: [Vec3]) -> Double {
        let count = min(source.count, target.count)
        guard count > 0 else { return 0 }
        var sum = 0.0
        for index in 0..<count {
            let delta = source[index] - target[index]
            sum += delta.dot(delta)
        }
        return (sum / Double(count)).squareRoot()
    }

    private static func rmsToFootprint(_ points: [Vec3], _ footprint: [Vec3]) -> Double {
        guard !points.isEmpty, footprint.count >= 2 else { return 0 }
        let sum = points.reduce(0.0) { partial, point in
            let match = nearest(Vec3(x: point.x, y: 0, z: point.z), in: footprint.map { Vec3(x: $0.x, y: 0, z: $0.z) })
            let dx = point.x - match.x
            let dz = point.z - match.z
            return partial + dx * dx + dz * dz
        }
        return (sum / Double(points.count)).squareRoot()
    }

    private static func lowestBand(_ points: [Vec3]) -> [Vec3] {
        let sorted = points.sorted { $0.y < $1.y }
        let count = max(3, sorted.count / 5)
        return Array(sorted.prefix(count))
    }

    private static func planeNormal(_ points: [Vec3]) -> Vec3 {
        let center = centroid(points)
        var xx = 0.0, xz = 0.0, zz = 0.0, xy = 0.0, zy = 0.0
        for point in points {
            let dx = point.x - center.x
            let dz = point.z - center.z
            let dy = point.y - center.y
            xx += dx * dx
            zz += dz * dz
            xz += dx * dz
            xy += dx * dy
            zy += dz * dy
        }
        let determinant = xx * zz - xz * xz
        guard abs(determinant) > 1e-9 else { return Vec3(x: 0, y: 1, z: 0) }
        let a = (xy * zz - zy * xz) / determinant
        let b = (zy * xx - xy * xz) / determinant
        return Vec3(x: -a, y: 1, z: -b).normalized(fallback: Vec3(x: 0, y: 1, z: 0))
    }

    private static func subsample(_ points: [Vec3], limit: Int) -> [Vec3] {
        guard points.count > limit else { return points }
        let step = Double(points.count) / Double(limit)
        return (0..<limit).map { points[min(points.count - 1, Int(Double($0) * step))] }
    }

    static func wrap(_ angle: Double) -> Double {
        var value = angle
        while value > Double.pi { value -= 2 * Double.pi }
        while value < -Double.pi { value += 2 * Double.pi }
        return value
    }
}
