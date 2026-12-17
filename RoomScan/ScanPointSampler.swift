import ARKit
import CoreVideo
import Foundation
import Metal
import RoomScanCore

/// Samples the live ARKit depth map and scene mesh, then colours each point from the camera frame.
enum ScanPointSampler {
    static let depthStride = 4
    static let maxSamplesPerFrame = 4_000

    static func sample(frame: ARFrame) -> [ColoredPoint] {
        let pose = ScanFrameImage.pose(from: frame)
        let colors = FrameColors(buffer: frame.capturedImage)
        defer { colors.close() }
        var points: [ColoredPoint] = []
        points.reserveCapacity(2_048)
        if let depth = frame.sceneDepth ?? frame.smoothedSceneDepth {
            points.append(contentsOf: sampleDepth(depth, pose: pose, colors: colors))
        }
        if points.count < maxSamplesPerFrame {
            points.append(contentsOf: sampleMesh(
                frame: frame,
                pose: pose,
                colors: colors,
                limit: maxSamplesPerFrame - points.count
            ))
        }
        return points
    }

    private static func sampleDepth(
        _ depth: ARDepthData,
        pose: ScanCameraPose,
        colors: FrameColors
    ) -> [ColoredPoint] {
        let map = depth.depthMap
        CVPixelBufferLockBaseAddress(map, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(map)
        guard format == kCVPixelFormatType_DepthFloat32 || format == kCVPixelFormatType_DisparityFloat32 else {
            return []
        }
        guard format == kCVPixelFormatType_DepthFloat32 else { return [] }
        guard let base = CVPixelBufferGetBaseAddress(map) else { return [] }
        let width = CVPixelBufferGetWidth(map)
        let height = CVPixelBufferGetHeight(map)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(map)
        let confidence = lockedConfidence(depth.confidenceMap)
        defer { confidence?.close() }

        let camera = DepthCamera(
            imageWidth: pose.imageWidth,
            imageHeight: pose.imageHeight,
            depthWidth: Double(width),
            depthHeight: Double(height),
            fx: pose.fx,
            fy: pose.fy,
            cx: pose.cx,
            cy: pose.cy,
            cameraToWorld: pose.columns
        )
        var points: [ColoredPoint] = []
        var y = 0
        while y < height {
            let row = base.advanced(by: y * bytesPerRow)
            var x = 0
            while x < width {
                if confidence?.accepts(x: x, y: y) != false {
                    let meters = Double(row.load(fromByteOffset: x * MemoryLayout<Float>.size, as: Float.self))
                    if let sample = DepthUnprojection.unproject(DepthPixel(x: x, y: y, meters: meters), camera: camera) {
                        points.append(ColoredPoint(position: sample.position, color: colors.color(at: sample.image)))
                        if points.count >= maxSamplesPerFrame { return points }
                    }
                }
                x += depthStride
            }
            y += depthStride
        }
        return points
    }

    private static func sampleMesh(
        frame: ARFrame,
        pose: ScanCameraPose,
        colors: FrameColors,
        limit: Int
    ) -> [ColoredPoint] {
        guard limit > 0 else { return [] }
        let meshes = frame.anchors.compactMap { $0 as? ARMeshAnchor }
        let total = meshes.reduce(0) { $0 + $1.geometry.vertices.count }
        guard total > 0 else { return [] }
        let step = max(1, total / limit)
        var points: [ColoredPoint] = []
        for mesh in meshes {
            let vertices = mesh.geometry.vertices
            guard vertices.componentsPerVector >= 3, vertices.stride >= 12 else { continue }
            let base = vertices.buffer.contents()
            var index = 0
            while index < vertices.count {
                let pointer = base.advanced(by: vertices.offset + index * vertices.stride)
                let local = SIMD4<Float>(
                    pointer.load(fromByteOffset: 0, as: Float.self),
                    pointer.load(fromByteOffset: 4, as: Float.self),
                    pointer.load(fromByteOffset: 8, as: Float.self),
                    1
                )
                let world4 = mesh.transform * local
                let world = Vec3(x: Double(world4.x), y: Double(world4.y), z: Double(world4.z))
                if let image = TextureProjection.project(world, pose: pose) {
                    points.append(ColoredPoint(position: world, color: colors.color(at: image)))
                    if points.count >= limit { return points }
                }
                index += step
            }
        }
        return points
    }

    private static func lockedConfidence(_ buffer: CVPixelBuffer?) -> ConfidenceMap? {
        guard let buffer else { return nil }
        return ConfidenceMap(buffer: buffer)
    }
}

private final class FrameColors {
    private let buffer: CVPixelBuffer
    private let locked: Bool
    private let width: Int
    private let height: Int
    private let yBase: UnsafeMutableRawPointer?
    private let yStride: Int
    private let uvBase: UnsafeMutableRawPointer?
    private let uvStride: Int
    private let range: CameraColor.Range

    init(buffer: CVPixelBuffer) {
        self.buffer = buffer
        let format = CVPixelBufferGetPixelFormatType(buffer)
        let biPlanar = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        if biPlanar {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            locked = true
            yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)
            yStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)
            uvStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        } else {
            locked = false
            yBase = nil
            yStride = 0
            uvBase = nil
            uvStride = 0
        }
        width = CVPixelBufferGetWidth(buffer)
        height = CVPixelBufferGetHeight(buffer)
        range = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ? .full : .video
    }

    func color(at image: ImagePoint) -> PointColor {
        guard let yBase, let uvBase, width > 0, height > 0 else { return .neutral }
        let x = min(width - 1, max(0, Int(image.x * Double(width))))
        let y = min(height - 1, max(0, Int(image.y * Double(height))))
        let luma = yBase.advanced(by: y * yStride).load(fromByteOffset: x, as: UInt8.self)
        let uv = uvBase.advanced(by: (y / 2) * uvStride)
        let cb = uv.load(fromByteOffset: (x / 2) * 2, as: UInt8.self)
        let cr = uv.load(fromByteOffset: (x / 2) * 2 + 1, as: UInt8.self)
        return CameraColor.rgb(y: luma, cb: cb, cr: cr, range: range)
    }

    func close() {
        if locked {
            CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        }
    }
}

private final class ConfidenceMap {
    private let buffer: CVPixelBuffer
    private let base: UnsafeMutableRawPointer?
    private let width: Int
    private let height: Int
    private let bytesPerRow: Int

    init(buffer: CVPixelBuffer) {
        self.buffer = buffer
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        base = CVPixelBufferGetBaseAddress(buffer)
        width = CVPixelBufferGetWidth(buffer)
        height = CVPixelBufferGetHeight(buffer)
        bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
    }

    func accepts(x: Int, y: Int) -> Bool {
        guard let base, x >= 0, y >= 0, x < width, y < height else { return true }
        let value = base.advanced(by: y * bytesPerRow).load(fromByteOffset: x, as: UInt8.self)
        return value != 0
    }

    func close() {
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
    }
}
