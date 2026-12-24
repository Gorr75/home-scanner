import Foundation

/// One row in the wall-tablet room panel.
public struct RoomPanelItem: Equatable, Sendable, Identifiable {
    public var pinId: UUID
    public var name: String
    public var kind: DeviceKind
    public var domain: String?
    public var stateText: String
    public var isToggleable: Bool
    public var isOn: Bool
    public var brightness: Double?
    public var red: Double?
    public var green: Double?
    public var blue: Double?
    public var showsBrightness: Bool

    public var id: UUID { pinId }

    public init(
        pinId: UUID,
        name: String,
        kind: DeviceKind,
        domain: String?,
        stateText: String,
        isToggleable: Bool,
        isOn: Bool,
        brightness: Double?,
        red: Double?,
        green: Double?,
        blue: Double?,
        showsBrightness: Bool
    ) {
        self.pinId = pinId
        self.name = name
        self.kind = kind
        self.domain = domain
        self.stateText = stateText
        self.isToggleable = isToggleable
        self.isOn = isOn
        self.brightness = brightness
        self.red = red
        self.green = green
        self.blue = blue
        self.showsBrightness = showsBrightness
    }
}

public enum RoomPanelModel {
    /// Toggleable lights, switches, and fans first, then read-only door, window, lock, climate, and energy rows.
    public static func items(
        pins: [DevicePin],
        snapshots: [String: EntitySnapshot]
    ) -> [RoomPanelItem] {
        let rows = pins.map { item(pin: $0, snapshot: RoomStatusSummary.snapshot(for: $0, in: snapshots)) }
        let toggles = rows.filter(\.isToggleable)
        let readouts = rows.filter { !$0.isToggleable && isPanelReadout($0) }
        return toggles + readouts
    }

    public static func item(pin: DevicePin, snapshot: EntitySnapshot?) -> RoomPanelItem {
        let toggleable = snapshot?.isToggleable == true
            || (snapshot == nil && EntitySnapshot.toggleableDomains.contains(domain(for: pin)))
        let domain = snapshot?.domain ?? domain(for: pin)
        return RoomPanelItem(
            pinId: pin.id,
            name: pin.name,
            kind: pin.kind,
            domain: snapshot?.domain,
            stateText: snapshot?.displayState ?? (pin.entityId == nil ? "Not linked" : "—"),
            isToggleable: toggleable && pin.entityId != nil,
            isOn: snapshot?.isOn == true,
            brightness: snapshot?.brightness,
            red: snapshot?.red,
            green: snapshot?.green,
            blue: snapshot?.blue,
            showsBrightness: domain == "light" && pin.entityId != nil
        )
    }

    public static func isPanelReadout(_ item: RoomPanelItem) -> Bool {
        if item.isToggleable { return false }
        switch item.kind {
        case .lock, .climate, .cover:
            return true
        case .sensor:
            return true
        default:
            break
        }
        let domain = item.domain ?? ""
        if ["lock", "climate", "cover", "binary_sensor", "sensor"].contains(domain) {
            return true
        }
        return false
    }

    /// Door, window, lock, climate, or energy. Used by tests and the panel grouping.
    public static func readoutRole(pin: DevicePin, snapshot: EntitySnapshot?) -> String? {
        if pin.kind == .lock || snapshot?.domain == "lock" { return "lock" }
        if pin.kind == .climate || snapshot?.domain == "climate" { return "climate" }
        if pin.kind == .cover || snapshot?.domain == "cover" { return "window" }
        let haystack = "\(pin.name) \(pin.entityId ?? "") \(snapshot?.friendlyName ?? "")".lowercased()
        if haystack.contains("door") { return "door" }
        if haystack.contains("window") { return "window" }
        if isEnergy(pin, snapshot: snapshot) { return "energy" }
        if let snapshot, RoomStatusSummary.isTemperature(pin, snapshot: snapshot) { return "climate" }
        if pin.kind == .sensor { return "sensor" }
        return nil
    }

    static func isEnergy(_ pin: DevicePin, snapshot: EntitySnapshot?) -> Bool {
        let unit = (snapshot?.unit ?? "").lowercased()
        if ["w", "kw", "wh", "kwh", "%"].contains(unit) { return true }
        if unit.contains("kwh") || unit.contains("watt") { return true }
        let haystack = "\(pin.name) \(pin.entityId ?? "") \(snapshot?.friendlyName ?? "")".lowercased()
        return haystack.contains("energy")
            || haystack.contains("battery")
            || haystack.contains("power")
            || haystack.contains("consumption")
    }

    private static func domain(for pin: DevicePin) -> String {
        if let raw = pin.entityId, case .valid(let id) = EntityIDRules.check(raw) {
            return String(id.split(separator: ".").first ?? "unknown")
        }
        switch pin.kind {
        case .light: return "light"
        case .switch: return "switch"
        case .fan: return "fan"
        case .lock: return "lock"
        case .climate: return "climate"
        case .cover: return "cover"
        case .sensor: return "sensor"
        case .mediaPlayer: return "media_player"
        case .other: return "unknown"
        }
    }
}
