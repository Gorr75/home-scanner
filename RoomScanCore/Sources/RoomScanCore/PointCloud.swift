import Foundation

/// 8-bit colour sampled from a camera frame.
public struct PointColor: Equatable, Sendable, Hashable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public static let neutral = PointColor(red: 180, green: 180, blue: 180)
}

/// One LiDAR sample in scan space, meters, Y up.
public struct ColoredPoint: Equatable, Sendable, Hashable {
    public var position: Vec3
    public var color: PointColor

    public init(position: Vec3, color: PointColor) {
        self.position = position
        self.color = color
    }
}

public struct ColoredPointCloud: Equatable, Sendable {
    public var points: [ColoredPoint]

    public init(points: [ColoredPoint]) {
        self.points = points
    }

    public static let empty = ColoredPointCloud(points: [])

    public var isEmpty: Bool { points.isEmpty }

    public func translated(by offset: Vec3) -> ColoredPointCloud {
        guard offset != .zero else { return self }
        return ColoredPointCloud(points: points.map { point in
            ColoredPoint(position: point.position + offset, color: point.color)
        })
    }
}

/// How densely a capture is kept. The iPhone scan budget is a 2 cm voxel and
/// 120 000 points, which stays around a couple of megabytes on an iPhone 18 Pro.
public struct PointCloudBudget: Equatable, Sendable {
    public var voxelSize: Double
    public var maxPoints: Int

    public init(voxelSize: Double, maxPoints: Int) {
        self.voxelSize = max(voxelSize, 0.001)
        self.maxPoints = max(maxPoints, 1)
    }

    public static let iphoneScan = PointCloudBudget(voxelSize: 0.02, maxPoints: 120_000)
}

public enum PointCloudSampling {
    /// Collapses samples that share a voxel, then coarsens the grid until the count fits.
    /// The first sample in a voxel is the one that is kept.
    public static func downsample(
        _ points: [ColoredPoint],
        budget: PointCloudBudget = .iphoneScan
    ) -> ColoredPointCloud {
        var accumulator = PointCloudAccumulator(budget: budget)
        accumulator.insert(points)
        return accumulator.cloud()
    }
}

/// Running voxel filter used while a scan is open.
public struct PointCloudAccumulator: Sendable {
    public let maxPoints: Int
    public private(set) var voxelSize: Double
    private var points: [ColoredPoint]
    private var occupied: Set<VoxelKey>
    private var saturated = false

    public init(budget: PointCloudBudget = .iphoneScan) {
        maxPoints = budget.maxPoints
        voxelSize = budget.voxelSize
        points = []
        occupied = []
        points.reserveCapacity(min(budget.maxPoints, 8_192))
    }

    public var count: Int { points.count }

    public mutating func insert(_ incoming: [ColoredPoint]) {
        for point in incoming where Self.finite(point.position) {
            add(point)
        }
    }

    public func cloud() -> ColoredPointCloud {
        ColoredPointCloud(points: points)
    }

    private mutating func add(_ point: ColoredPoint) {
        if store(point) { return }
        guard !saturated else { return }
        coarsen()
        if !store(point) {
            saturated = true
        }
    }

    /// True when the point is stored, or when its voxel is already represented.
    private mutating func store(_ point: ColoredPoint) -> Bool {
        let key = Self.key(point.position, voxel: voxelSize)
        if occupied.contains(key) { return true }
        guard points.count < maxPoints else { return false }
        occupied.insert(key)
        points.append(point)
        return true
    }

    /// Doubles the voxel until the stored set is under the cap, or the voxel reaches 16 cm.
    private mutating func coarsen() {
        let ceiling = 0.16
        var size = min(ceiling, voxelSize * 2)
        while true {
            let collapsed = Self.collapse(points, voxel: size)
            voxelSize = size
            points = collapsed.points
            occupied = collapsed.keys
            if points.count < maxPoints || size >= ceiling - 1e-9 {
                return
            }
            let next = min(ceiling, size * 2)
            if next <= size + 1e-12 { return }
            size = next
        }
    }

    private static func collapse(
        _ points: [ColoredPoint],
        voxel: Double
    ) -> (points: [ColoredPoint], keys: Set<VoxelKey>) {
        var kept: [ColoredPoint] = []
        var keys = Set<VoxelKey>()
        kept.reserveCapacity(points.count)
        for point in points {
            if keys.insert(key(point.position, voxel: voxel)).inserted {
                kept.append(point)
            }
        }
        return (kept, keys)
    }

    private static func finite(_ position: Vec3) -> Bool {
        position.x.isFinite && position.y.isFinite && position.z.isFinite
    }

    private static func key(_ position: Vec3, voxel: Double) -> VoxelKey {
        let scale = max(voxel, 0.001)
        return VoxelKey(
            x: Int(floor(position.x / scale)),
            y: Int(floor(position.y / scale)),
            z: Int(floor(position.z / scale))
        )
    }

    private struct VoxelKey: Hashable {
        var x: Int
        var y: Int
        var z: Int
    }
}

/// BT.601 YCbCr to RGB. Video range matches ARKit's bi-planar camera buffers.
public enum CameraColor {
    public enum Range: Sendable {
        case video
        case full
    }

    public static func rgb(y: UInt8, cb: UInt8, cr: UInt8, range: Range = .video) -> PointColor {
        let luma: Double
        let blue: Double
        let red: Double
        switch range {
        case .video:
            luma = (Double(y) - 16) / 219
            blue = (Double(cb) - 128) / 224
            red = (Double(cr) - 128) / 224
        case .full:
            luma = Double(y) / 255
            blue = (Double(cb) - 128) / 128
            red = (Double(cr) - 128) / 128
        }
        return PointColor(
            red: channel(luma + 1.402 * red),
            green: channel(luma - 0.344136 * blue - 0.714136 * red),
            blue: channel(luma + 1.772 * blue)
        )
    }

    private static func channel(_ value: Double) -> UInt8 {
        let scaled = (value * 255).rounded()
        if scaled <= 0 { return 0 }
        if scaled >= 255 { return 255 }
        return UInt8(scaled)
    }
}

/// One depth-map pixel. `x` and `y` are in the depth image, origin top-left.
public struct DepthPixel: Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var meters: Double

    public init(x: Int, y: Int, meters: Double) {
        self.x = x
        self.y = y
        self.meters = meters
    }
}

/// Intrinsics are for the colour image. The depth map is a scaled copy of that image.
/// `cameraToWorld` is column-major, the same layout as `ScanCameraPose.columns`.
public struct DepthCamera: Equatable, Sendable {
    public var imageWidth: Double
    public var imageHeight: Double
    public var depthWidth: Double
    public var depthHeight: Double
    public var fx: Double
    public var fy: Double
    public var cx: Double
    public var cy: Double
    public var cameraToWorld: [Double]

    public init(
        imageWidth: Double,
        imageHeight: Double,
        depthWidth: Double,
        depthHeight: Double,
        fx: Double,
        fy: Double,
        cx: Double,
        cy: Double,
        cameraToWorld: [Double]
    ) {
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.depthWidth = depthWidth
        self.depthHeight = depthHeight
        self.fx = fx
        self.fy = fy
        self.cx = cx
        self.cy = cy
        self.cameraToWorld = cameraToWorld
    }
}

public enum DepthUnprojection {
    /// World position in meters, and a normalized image coordinate (origin top-left) for the colour sample.
    /// ARKit's camera looks down -Z. Image +Y is down, camera +Y is up.
    public static func unproject(
        _ pixel: DepthPixel,
        camera: DepthCamera
    ) -> (position: Vec3, image: ImagePoint)? {
        guard pixel.meters.isFinite, pixel.meters > 0.05, pixel.meters < 8 else { return nil }
        guard camera.imageWidth > 1, camera.imageHeight > 1 else { return nil }
        guard camera.depthWidth > 1, camera.depthHeight > 1 else { return nil }
        guard camera.cameraToWorld.count == 16 else { return nil }
        guard pixel.x >= 0, pixel.y >= 0 else { return nil }
        guard Double(pixel.x) < camera.depthWidth, Double(pixel.y) < camera.depthHeight else { return nil }

        let scaleX = camera.depthWidth / camera.imageWidth
        let scaleY = camera.depthHeight / camera.imageHeight
        let fx = camera.fx * scaleX
        let fy = camera.fy * scaleY
        let cx = camera.cx * scaleX
        let cy = camera.cy * scaleY
        guard abs(fx) > 1e-6, abs(fy) > 1e-6 else { return nil }

        let depth = pixel.meters
        let xCamera = (Double(pixel.x) + 0.5 - cx) * depth / fx
        let yImage = (Double(pixel.y) + 0.5 - cy) * depth / fy
        let local = Vec3(x: xCamera, y: -yImage, z: -depth)
        let world = Mat4(m: camera.cameraToWorld).multiplyPoint(local)
        let image = ImagePoint(
            x: (Double(pixel.x) + 0.5) / camera.depthWidth,
            y: (Double(pixel.y) + 0.5) / camera.depthHeight
        )
        return (world, image)
    }
}
