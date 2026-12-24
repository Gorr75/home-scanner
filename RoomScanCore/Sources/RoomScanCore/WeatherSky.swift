import Foundation

/// Sky drawn over the kiosk on top of the existing daylight tint.
public enum WeatherSkyKind: String, Equatable, Sendable {
    case day
    case dusk
    case night
    case rain
    case snow
}

/// What the SceneKit kiosk should draw for weather.
public struct WeatherSkyLook: Equatable, Sendable {
    public var kind: WeatherSkyKind
    public var showsStars: Bool
    public var showsRain: Bool
    public var showsSnow: Bool
    public var duskGradient: Bool
    /// False while the picture is dimmed or idle, so particles stop on older iPads.
    public var particlesActive: Bool

    public init(
        kind: WeatherSkyKind,
        showsStars: Bool,
        showsRain: Bool,
        showsSnow: Bool,
        duskGradient: Bool,
        particlesActive: Bool
    ) {
        self.kind = kind
        self.showsStars = showsStars
        self.showsRain = showsRain
        self.showsSnow = showsSnow
        self.duskGradient = duskGradient
        self.particlesActive = particlesActive
    }

    public static let idleDay = WeatherSkyLook(
        kind: .day,
        showsStars: false,
        showsRain: false,
        showsSnow: false,
        duskGradient: false,
        particlesActive: false
    )
}

/// Maps a Home Assistant weather condition and the daylight phase onto a sky.
/// Standalone (no connection, or no weather entity) uses the clock / `sun.sun` phase only.
public enum WeatherSky {
    public static func isRain(_ condition: String) -> Bool {
        switch normalized(condition) {
        case "rainy", "pouring", "lightning", "lightning-rainy", "hail":
            return true
        default:
            return false
        }
    }

    public static func isSnow(_ condition: String) -> Bool {
        switch normalized(condition) {
        case "snowy", "snowy-rainy":
            return true
        default:
            return false
        }
    }

    /// Precipitation wins over the time of day. Dusk covers sunrise and sunset.
    public static func kind(
        condition: String?,
        daylight: DaylightPhase,
        connected: Bool
    ) -> WeatherSkyKind {
        if connected, let condition, !condition.isEmpty {
            if isSnow(condition) { return .snow }
            if isRain(condition) { return .rain }
        }
        switch daylight {
        case .night:
            return .night
        case .sunrise, .sunset:
            return .dusk
        case .day:
            return .day
        }
    }

    public static func look(
        condition: String?,
        daylight: DaylightPhase,
        connected: Bool,
        renderingPaused: Bool,
        enabled: Bool = true
    ) -> WeatherSkyLook {
        guard enabled else {
            return WeatherSkyLook(
                kind: kind(condition: nil, daylight: daylight, connected: false),
                showsStars: false,
                showsRain: false,
                showsSnow: false,
                duskGradient: false,
                particlesActive: false
            )
        }
        let resolved = kind(condition: condition, daylight: daylight, connected: connected)
        let nightLike = resolved == .night || daylight == .night
        return WeatherSkyLook(
            kind: resolved,
            showsStars: nightLike && resolved != .rain && resolved != .snow,
            showsRain: resolved == .rain,
            showsSnow: resolved == .snow,
            duskGradient: resolved == .dusk,
            particlesActive: !renderingPaused && (resolved == .rain || resolved == .snow)
        )
    }

    private static func normalized(_ condition: String) -> String {
        condition.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
