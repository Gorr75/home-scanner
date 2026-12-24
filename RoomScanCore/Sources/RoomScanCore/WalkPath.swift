import Foundation

/// One camera sample on a recorded walk. Time is seconds from the start of the clip.
public struct WalkPathSample: Codable, Equatable, Sendable {
    public var time: Double
    public var x: Double
    public var y: Double
    public var z: Double
    public var yaw: Double
    public var pitch: Double

    public init(time: Double, x: Double, y: Double, z: Double, yaw: Double, pitch: Double) {
        self.time = time
        self.x = x
        self.y = y
        self.z = z
        self.yaw = yaw
        self.pitch = pitch
    }

    public init(time: Double, pose: WalkPose) {
        self.time = time
        self.x = pose.x
        self.y = pose.position.y
        self.z = pose.z
        self.yaw = pose.yaw
        self.pitch = pose.pitch
    }
}

/// Linear interpolation along a recorded camera path.
public enum WalkPathMath {
    public static func sample(_ samples: [WalkPathSample], at time: Double) -> WalkPathSample? {
        guard let first = samples.first else { return nil }
        if time <= first.time { return first }
        guard let last = samples.last else { return first }
        if time >= last.time { return last }
        for index in 1..<samples.count {
            let right = samples[index]
            let left = samples[index - 1]
            guard time <= right.time else { continue }
            let span = right.time - left.time
            let t = span > 1e-9 ? (time - left.time) / span : 1
            return WalkPathSample(
                time: time,
                x: left.x + (right.x - left.x) * t,
                y: left.y + (right.y - left.y) * t,
                z: left.z + (right.z - left.z) * t,
                yaw: lerpAngle(left.yaw, right.yaw, t: t),
                pitch: left.pitch + (right.pitch - left.pitch) * t
            )
        }
        return last
    }

    public static func duration(of samples: [WalkPathSample]) -> Double {
        guard let first = samples.first, let last = samples.last else { return 0 }
        return max(0, last.time - first.time)
    }

    private static func lerpAngle(_ from: Double, _ to: Double, t: Double) -> Double {
        var delta = to - from
        while delta > .pi { delta -= 2 * .pi }
        while delta < -.pi { delta += 2 * .pi }
        return from + delta * t
    }
}
