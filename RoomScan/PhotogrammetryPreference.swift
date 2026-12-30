import Foundation

/// Photogrammetry stays on the phone. The Home Assistant GLB uses it only when this is on.
enum PhotogrammetryPreference {
    static let includeInHAGLBKey = "se.jansson.homescan.photogrammetry.includeInHAGLB"
    static let layerVisibleKey = "se.jansson.homescan.photogrammetry.layerVisible"
    static let opacityKey = "se.jansson.homescan.photogrammetry.opacity"

    static func includeInHAGLB(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: includeInHAGLBKey)
    }

    static func layerVisible(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: layerVisibleKey) == nil { return true }
        return defaults.bool(forKey: layerVisibleKey)
    }

    static func opacity(defaults: UserDefaults = .standard) -> Double {
        let stored = defaults.object(forKey: opacityKey) as? Double
        return min(1, max(0.05, stored ?? 1))
    }
}
