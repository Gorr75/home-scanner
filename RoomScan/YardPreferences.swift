import CoreLocation
import Foundation
import RoomScanCore

/// Season, latitude, snow linger, and the standalone detection demo.
enum YardPreference {
    static let seasonChoiceKey = "se.jansson.homescan.yard.seasonChoice"
    static let latitudeKey = "se.jansson.homescan.yard.latitude"
    static let latitudeSetKey = "se.jansson.homescan.yard.latitudeSet"
    static let snowLingerKey = "se.jansson.homescan.yard.snowLinger"
    static let demoDetectionsKey = "se.jansson.homescan.yard.demoDetections"
    static let snowMemoryKey = "se.jansson.homescan.yard.snowMemory"

    static func seasonChoice(defaults: UserDefaults = .standard) -> YardSeasonChoice {
        YardSeasonChoice(rawValue: defaults.string(forKey: seasonChoiceKey) ?? "") ?? .automatic
    }

    static func latitude(defaults: UserDefaults = .standard) -> Double {
        if defaults.bool(forKey: latitudeSetKey) {
            return SeasonMath.clampedLatitude(defaults.double(forKey: latitudeKey))
        }
        return SeasonMath.fallbackLatitude
    }

    static func storeLatitude(_ value: Double, defaults: UserDefaults = .standard) {
        defaults.set(SeasonMath.clampedLatitude(value), forKey: latitudeKey)
        defaults.set(true, forKey: latitudeSetKey)
    }

    static func snowLinger(defaults: UserDefaults = .standard) -> TimeInterval {
        let stored = defaults.object(forKey: snowLingerKey) as? Double
        return SeasonMath.clampedLinger(stored ?? SeasonMath.defaultLinger)
    }

    static func demoEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: demoDetectionsKey)
    }

    static func loadSnowMemory(defaults: UserDefaults = .standard) -> SnowCoverMemory {
        let stamp = defaults.object(forKey: snowMemoryKey) as? Double
        guard let stamp else { return .empty }
        return SnowCoverMemory(lastActiveAt: Date(timeIntervalSince1970: stamp))
    }

    static func saveSnowMemory(_ memory: SnowCoverMemory, defaults: UserDefaults = .standard) {
        if let date = memory.lastActiveAt {
            defaults.set(date.timeIntervalSince1970, forKey: snowMemoryKey)
        } else {
            defaults.removeObject(forKey: snowMemoryKey)
        }
    }
}

/// Reads the device latitude once so seasons follow the home's hemisphere.
final class YardLatitudeReader: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var onFix: ((Double) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func request(onFix: @escaping (Double) -> Void) {
        self.onFix = onFix
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            manager.requestLocation()
        default:
            break
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
            manager.requestLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latitude = locations.last?.coordinate.latitude else { return }
        YardPreference.storeLatitude(latitude)
        onFix?(latitude)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

enum YardSeasonPaint {
    static func look(
        now: Date,
        weather: WeatherSample?,
        connected: Bool,
        paused: Bool,
        memory: inout SnowCoverMemory
    ) -> YardSeasonLook {
        let season = SeasonMath.resolvedSeason(
            on: now,
            latitude: YardPreference.latitude(),
            choice: YardPreference.seasonChoice()
        )
        let temperature = SeasonMath.temperatureCelsius(weather?.temperature, unit: weather?.temperatureUnit)
        let observed = SeasonMath.observeSnow(
            memory: memory,
            condition: weather?.condition,
            temperatureC: temperature,
            now: now,
            linger: YardPreference.snowLinger(),
            connected: connected
        )
        memory = observed.0
        return SeasonMath.look(season: season, snowCover: observed.1, paused: paused)
    }

    static func tint(_ daylight: DaylightTint?, look: YardSeasonLook) -> DaylightTint? {
        guard let daylight else { return nil }
        return SeasonMath.warmed(daylight, look: look)
    }
}

/// Shared snapshot merge for live detections and the Settings demo.
enum YardDetectionFeed {
    static func cameras(in home: Home, demo: Bool) -> [YardCameraPin] {
        let placed = home.placedYardCameras
        return demo ? YardDetection.camerasForDemo(placed) : placed
    }

    static func snapshots(
        live: [String: EntitySnapshot],
        cameras: [YardCameraPin],
        demo: Bool,
        now: Date
    ) -> [String: EntitySnapshot] {
        guard demo else { return live }
        var merged = live
        for (id, snapshot) in YardDetection.demoSnapshots(cameras: cameras, now: now) {
            merged[id] = snapshot
        }
        return merged
    }

    static func watchIDs(cameras: [YardCameraPin], extra: [String] = []) -> [String] {
        var ids = extra
        for camera in cameras {
            for id in camera.watchedEntityIDs where !ids.contains(id) {
                ids.append(id)
            }
        }
        return ids
    }
}
