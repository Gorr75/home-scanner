import Foundation

/// Meteorological season for the outdoor scene.
public enum YardSeason: String, Codable, Sendable, Equatable, CaseIterable {
    case winter
    case spring
    case summer
    case autumn

    public var label: String {
        switch self {
        case .winter: return "Winter"
        case .spring: return "Spring"
        case .summer: return "Summer"
        case .autumn: return "Autumn"
        }
    }
}

/// Settings override. `automatic` follows the date and latitude.
public enum YardSeasonChoice: String, Codable, Sendable, Equatable, CaseIterable {
    case automatic
    case winter
    case spring
    case summer
    case autumn

    public var label: String {
        switch self {
        case .automatic: return "Automatic"
        case .winter: return "Winter"
        case .spring: return "Spring"
        case .summer: return "Summer"
        case .autumn: return "Autumn"
        }
    }

    public var forcedSeason: YardSeason? {
        switch self {
        case .automatic: return nil
        case .winter: return .winter
        case .spring: return .spring
        case .summer: return .summer
        case .autumn: return .autumn
        }
    }
}

/// Ground, vegetation, snow, and daylight warmth for the outdoor model.
public struct YardSeasonLook: Equatable, Sendable {
    public var season: YardSeason
    public var groundRed: Double
    public var groundGreen: Double
    public var groundBlue: Double
    public var vegetationRed: Double
    public var vegetationGreen: Double
    public var vegetationBlue: Double
    public var snowCover: Double
    /// Added to daylight red and subtracted from blue. Winter is negative.
    public var warmth: Double
    public var paused: Bool

    public init(
        season: YardSeason,
        groundRed: Double,
        groundGreen: Double,
        groundBlue: Double,
        vegetationRed: Double,
        vegetationGreen: Double,
        vegetationBlue: Double,
        snowCover: Double,
        warmth: Double,
        paused: Bool
    ) {
        self.season = season
        self.groundRed = groundRed
        self.groundGreen = groundGreen
        self.groundBlue = groundBlue
        self.vegetationRed = vegetationRed
        self.vegetationGreen = vegetationGreen
        self.vegetationBlue = vegetationBlue
        self.snowCover = snowCover
        self.warmth = warmth
        self.paused = paused
    }
}

public struct SnowCoverMemory: Equatable, Sendable {
    public var lastActiveAt: Date?

    public init(lastActiveAt: Date? = nil) {
        self.lastActiveAt = lastActiveAt
    }

    public static let empty = SnowCoverMemory()
}

/// Season from the date and latitude, plus snow cover from the weather entity.
public enum SeasonMath {
    public static let defaultLinger: TimeInterval = 2 * 60 * 60
    public static let lingerChoices: [TimeInterval] = [30 * 60, 60 * 60, 2 * 60 * 60, 6 * 60 * 60, 12 * 60 * 60]
    public static let snowTemperatureC = 1.0
    /// Used only until Settings stores a latitude from the device.
    public static let fallbackLatitude = 59.3

    public static func clampedLatitude(_ value: Double) -> Double {
        guard value.isFinite else { return fallbackLatitude }
        return min(90, max(-90, value))
    }

    public static func clampedLinger(_ value: TimeInterval) -> TimeInterval {
        min(24 * 60 * 60, max(5 * 60, value))
    }

    /// Northern meteorological seasons. South of the equator the calendar is shifted by six months.
    public static func season(
        on date: Date,
        latitude: Double,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> YardSeason {
        var calendar = calendar
        if calendar.timeZone.secondsFromGMT() != 0 {
            calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        }
        let month = calendar.component(.month, from: date)
        let northern = northernSeason(month: month)
        if clampedLatitude(latitude) < 0 {
            return opposite(northern)
        }
        return northern
    }

    public static func resolvedSeason(
        on date: Date,
        latitude: Double,
        choice: YardSeasonChoice,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) -> YardSeason {
        choice.forcedSeason ?? season(on: date, latitude: latitude, calendar: calendar)
    }

    public static func temperatureCelsius(_ value: Double?, unit: String?) -> Double? {
        guard let value, value.isFinite else { return nil }
        let label = (unit ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if label.contains("f") { return (value - 32) * 5 / 9 }
        return value
    }

    public static func snowIsFalling(condition: String?, temperatureC: Double?) -> Bool {
        guard let condition, WeatherSky.isSnow(condition) else { return false }
        guard let temperatureC, temperatureC.isFinite else { return false }
        return temperatureC < snowTemperatureC
    }

    /// Cover stays at 1 while snow is reported cold, then lingers, then clears.
    public static func observeSnow(
        memory: SnowCoverMemory,
        condition: String?,
        temperatureC: Double?,
        now: Date,
        linger: TimeInterval = defaultLinger,
        connected: Bool
    ) -> (SnowCoverMemory, Double) {
        var next = memory
        guard connected else {
            return (next, lingeringCover(memory: next, now: now, linger: linger))
        }
        if snowIsFalling(condition: condition, temperatureC: temperatureC) {
            next.lastActiveAt = now
            return (next, 1)
        }
        return (next, lingeringCover(memory: next, now: now, linger: linger))
    }

    public static func look(
        season: YardSeason,
        snowCover: Double,
        paused: Bool
    ) -> YardSeasonLook {
        let cover = min(1, max(0, snowCover))
        let palette = palette(for: season)
        return YardSeasonLook(
            season: season,
            groundRed: mix(palette.ground.0, 0.92, cover),
            groundGreen: mix(palette.ground.1, 0.94, cover),
            groundBlue: mix(palette.ground.2, 0.96, cover),
            vegetationRed: mix(palette.vegetation.0, 0.78, cover * 0.55),
            vegetationGreen: mix(palette.vegetation.1, 0.82, cover * 0.55),
            vegetationBlue: mix(palette.vegetation.2, 0.80, cover * 0.55),
            snowCover: cover,
            warmth: palette.warmth,
            paused: paused
        )
    }

    public static func warmed(_ tint: DaylightTint, look: YardSeasonLook) -> DaylightTint {
        var copy = tint
        copy.red = min(1, max(0, tint.red + look.warmth * 0.08))
        copy.blue = min(1, max(0, tint.blue - look.warmth * 0.08))
        return copy
    }

    private static func lingeringCover(memory: SnowCoverMemory, now: Date, linger: TimeInterval) -> Double {
        guard let last = memory.lastActiveAt else { return 0 }
        let hold = clampedLinger(linger)
        let elapsed = now.timeIntervalSince(last)
        if elapsed <= 0 { return 1 }
        if elapsed >= hold { return 0 }
        return 1 - elapsed / hold
    }

    private static func northernSeason(month: Int) -> YardSeason {
        switch month {
        case 12, 1, 2: return .winter
        case 3, 4, 5: return .spring
        case 6, 7, 8: return .summer
        default: return .autumn
        }
    }

    private static func opposite(_ season: YardSeason) -> YardSeason {
        switch season {
        case .winter: return .summer
        case .spring: return .autumn
        case .summer: return .winter
        case .autumn: return .spring
        }
    }

    private static func palette(for season: YardSeason) -> (
        ground: (Double, Double, Double),
        vegetation: (Double, Double, Double),
        warmth: Double
    ) {
        switch season {
        case .winter:
            return ((0.55, 0.58, 0.52), (0.28, 0.36, 0.30), -0.7)
        case .spring:
            return ((0.42, 0.58, 0.34), (0.34, 0.62, 0.28), 0.15)
        case .summer:
            return ((0.38, 0.55, 0.28), (0.26, 0.52, 0.22), 0.55)
        case .autumn:
            return ((0.52, 0.46, 0.28), (0.62, 0.40, 0.18), 0.35)
        }
    }

    private static func mix(_ from: Double, _ to: Double, _ amount: Double) -> Double {
        from + (to - from) * min(1, max(0, amount))
    }
}

extension SiteMesh {
    /// Faces whose classification is in `classes`. Vertices are compacted.
    public func faces(classifiedAs classes: Set<MeshClass>) -> SiteMesh {
        var remap: [Int: Int] = [:]
        var vertices: [Vec3] = []
        var kept: [SiteMeshFace] = []
        for face in faces where classes.contains(face.classification) {
            var corners: [Int] = []
            for index in [face.a, face.b, face.c] {
                guard self.vertices.indices.contains(index) else {
                    corners = []
                    break
                }
                if remap[index] == nil {
                    remap[index] = vertices.count
                    vertices.append(self.vertices[index])
                }
                corners.append(remap[index]!)
            }
            guard corners.count == 3 else { continue }
            kept.append(SiteMeshFace(a: corners[0], b: corners[1], c: corners[2], classification: face.classification))
        }
        return SiteMesh(vertices: vertices, faces: kept)
    }
}
