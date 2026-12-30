import Foundation

/// How a light pin casts into the scanned mesh.
public enum SceneLightShape: String, Codable, CaseIterable, Hashable, Sendable {
    /// Omni at the pin. Default for lamps and unknown fittings.
    case point
    /// Cone pointing down. Default for ceiling pins.
    case spot

    public var label: String {
        switch self {
        case .point: return "Point"
        case .spot: return "Spot"
        }
    }
}

/// One Home Assistant light mapped onto a SceneKit light.
public struct SceneLightSample: Equatable, Sendable {
    public var entityId: String
    public var isOn: Bool
    /// 0...1 from Home Assistant `brightness`.
    public var brightness: Double
    public var kelvin: Double?
    public var red: Double
    public var green: Double
    public var blue: Double
    /// SceneKit intensity. Zero when the light is off.
    public var intensity: Double
    public var shape: SceneLightShape
    public var attenuationEnd: Double

    public init(
        entityId: String,
        isOn: Bool,
        brightness: Double,
        kelvin: Double?,
        red: Double,
        green: Double,
        blue: Double,
        intensity: Double,
        shape: SceneLightShape,
        attenuationEnd: Double
    ) {
        self.entityId = entityId
        self.isOn = isOn
        self.brightness = brightness
        self.kelvin = kelvin
        self.red = red
        self.green = green
        self.blue = blue
        self.intensity = intensity
        self.shape = shape
        self.attenuationEnd = attenuationEnd
    }
}

/// Warm fill added when several lamps are on.
public struct AmbientWarmShift: Equatable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    /// Extra ambient intensity, 0 when fewer than `SceneLightMapping.warmAmbientThreshold` lights are on.
    public var intensity: Double

    public init(red: Double, green: Double, blue: Double, intensity: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.intensity = intensity
    }

    public static let none = AmbientWarmShift(red: 1, green: 1, blue: 1, intensity: 0)
}

/// Which on-lights get a real scene light, and which fall back to pin glow.
public struct SceneLightAllocation: Equatable, Sendable {
    public var lit: [SceneLightSample]
    public var glowOnly: [SceneLightSample]
    public var ambient: AmbientWarmShift

    public init(lit: [SceneLightSample], glowOnly: [SceneLightSample], ambient: AmbientWarmShift) {
        self.lit = lit
        self.glowOnly = glowOnly
        self.ambient = ambient
    }
}

/// Maps Home Assistant kelvin and brightness onto a scene light, and caps how many stay active.
public enum SceneLightMapping {
    /// iPad and phone SceneKit stay smooth with this many omni/spot lights.
    public static let activeLightCap = 8
    /// Warm ambient starts once this many lights are on.
    public static let warmAmbientThreshold = 3
    public static let defaultKelvin = 2700.0
    public static let defaultAttenuation = 4.2

    public static func sample(
        from snapshot: EntitySnapshot,
        pin: DevicePin? = nil,
        daylightKey: Double = 1
    ) -> SceneLightSample? {
        guard snapshot.domain == "light" || pin?.kind == .light else { return nil }
        let on = snapshot.state == "on"
        let brightness = min(1, max(0, snapshot.brightness ?? (on ? 1 : 0)))
        let kelvin = snapshot.colorTempKelvin
        let rgb = colour(snapshot: snapshot, kelvin: kelvin)
        let shape = pin?.lightShape ?? inferredShape(pin: pin)
        let key = min(1, max(0, daylightKey))
        let presence = on ? (0.35 + 0.65 * brightness) : 0
        let intensity = presence * (320 + 980 * (1 - key))
        return SceneLightSample(
            entityId: snapshot.entityId,
            isOn: on && brightness > 0.004,
            brightness: brightness,
            kelvin: kelvin,
            red: rgb.0,
            green: rgb.1,
            blue: rgb.2,
            intensity: intensity,
            shape: shape,
            attenuationEnd: defaultAttenuation
        )
    }

    /// Brightest on-lights keep a real scene light. The rest stay as emissive pin glow.
    public static func allocate(
        _ samples: [SceneLightSample],
        cap: Int = activeLightCap
    ) -> SceneLightAllocation {
        let on = samples.filter(\.isOn).sorted { lhs, rhs in
            if lhs.brightness != rhs.brightness { return lhs.brightness > rhs.brightness }
            return lhs.entityId < rhs.entityId
        }
        let limit = max(0, cap)
        let lit = Array(on.prefix(limit))
        let glow = Array(on.dropFirst(limit))
        return SceneLightAllocation(lit: lit, glowOnly: glow, ambient: ambientWarmShift(onCount: on.count))
    }

    public static func ambientWarmShift(onCount: Int) -> AmbientWarmShift {
        guard onCount >= warmAmbientThreshold else { return .none }
        let extra = min(1, Double(onCount - warmAmbientThreshold + 1) / 5)
        return AmbientWarmShift(
            red: 1,
            green: 0.86,
            blue: 0.68,
            intensity: 80 + 140 * extra
        )
    }

    public static func inferredShape(pin: DevicePin?) -> SceneLightShape {
        guard let pin else { return .point }
        if let stored = pin.lightShape { return stored }
        return pin.position.y >= 2.0 ? .spot : .point
    }

    /// Colour from RGB attributes, otherwise from kelvin, otherwise warm white.
    public static func colour(snapshot: EntitySnapshot, kelvin: Double?) -> (Double, Double, Double) {
        if let red = snapshot.red, let green = snapshot.green, let blue = snapshot.blue {
            return (clamp(red), clamp(green), clamp(blue))
        }
        if let kelvin {
            return LightColorMath.rgb(kelvin: kelvin)
        }
        return LightColorMath.rgb(kelvin: defaultKelvin)
    }

    private static func clamp(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }
}
