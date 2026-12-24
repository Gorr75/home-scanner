import Foundation
import RoomScanCore

/// Wall-tablet Phase 2 preferences. Camera links and trigger maps stay on this
/// device and are not written into `layout.json`.
enum KioskPhase2Preference {
    static let hudClockKey = "se.jansson.homescan.kiosk.hud.clock"
    static let hudWeatherKey = "se.jansson.homescan.kiosk.hud.weather"
    static let hudCalendarKey = "se.jansson.homescan.kiosk.hud.calendar"
    static let weatherEntityKey = "se.jansson.homescan.kiosk.hud.weatherEntity"
    static let calendarEntityKey = "se.jansson.homescan.kiosk.hud.calendarEntity"
    static let weatherSkyKey = "se.jansson.homescan.kiosk.weatherSky"
    static let eventZoomKey = "se.jansson.homescan.kiosk.eventZoom"
    static let eventTimeoutKey = "se.jansson.homescan.kiosk.eventTimeout"
    static let eventCooldownKey = "se.jansson.homescan.kiosk.eventCooldown"

    static func camerasKey(homeID: UUID) -> String {
        "se.jansson.homescan.kiosk.cameras.\(homeID.uuidString)"
    }

    static func triggersKey(homeID: UUID) -> String {
        "se.jansson.homescan.kiosk.triggers.\(homeID.uuidString)"
    }

    static func loadCameras(homeID: UUID, defaults: UserDefaults = .standard) -> [RoomCameraLink] {
        decode([RoomCameraLink].self, key: camerasKey(homeID: homeID), defaults: defaults) ?? []
    }

    static func saveCameras(_ links: [RoomCameraLink], homeID: UUID, defaults: UserDefaults = .standard) {
        encode(links, key: camerasKey(homeID: homeID), defaults: defaults)
    }

    static func loadTriggers(homeID: UUID, defaults: UserDefaults = .standard) -> [KioskTriggerMapping] {
        decode([KioskTriggerMapping].self, key: triggersKey(homeID: homeID), defaults: defaults) ?? []
    }

    static func saveTriggers(_ mappings: [KioskTriggerMapping], homeID: UUID, defaults: UserDefaults = .standard) {
        encode(mappings, key: triggersKey(homeID: homeID), defaults: defaults)
    }

    private static func decode<T: Decodable>(_ type: T.Type, key: String, defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func encode<T: Encodable>(_ value: T, key: String, defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Overlay the bottom bar can open without leaving the 3D home.
enum KioskOverlayKind: String, Identifiable, Equatable {
    case cameras
    case lights
    case climate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cameras: return "Cameras"
        case .lights: return "Lights"
        case .climate: return "Climate"
        }
    }

    var symbolName: String {
        switch self {
        case .cameras: return "video"
        case .lights: return "lightbulb"
        case .climate: return "thermometer.medium"
        }
    }
}
