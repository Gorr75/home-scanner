import Foundation

/// Compact whole-house label for one room. Pure formatting over pins and snapshots.
public struct RoomStatusPill: Equatable, Sendable, Identifiable {
    public var roomId: UUID
    public var roomName: String
    /// Text drawn on the floating pill.
    public var text: String
    public var lightsOn: Int
    public var lightCount: Int
    public var temperature: String?
    public var hasLinkedPins: Bool

    public var id: UUID { roomId }

    public init(
        roomId: UUID,
        roomName: String,
        text: String,
        lightsOn: Int,
        lightCount: Int,
        temperature: String?,
        hasLinkedPins: Bool
    ) {
        self.roomId = roomId
        self.roomName = roomName
        self.text = text
        self.lightsOn = lightsOn
        self.lightCount = lightCount
        self.temperature = temperature
        self.hasLinkedPins = hasLinkedPins
    }
}

public enum RoomStatusSummary {
    /// Builds one pill per room. Rooms with no Home Assistant pins show the room name.
    public static func pills(
        rooms: [Room],
        pins: [DevicePin],
        snapshots: [String: EntitySnapshot]
    ) -> [RoomStatusPill] {
        rooms.map { room in
            pill(room: room, pins: pins.filter { $0.roomId == room.id }, snapshots: snapshots)
        }
    }

    public static func pill(
        room: Room,
        pins: [DevicePin],
        snapshots: [String: EntitySnapshot]
    ) -> RoomStatusPill {
        let linked = pins.filter { pin in
            guard let raw = pin.entityId else { return false }
            if case .valid = EntityIDRules.check(raw) { return true }
            return false
        }
        guard !linked.isEmpty else {
            return RoomStatusPill(
                roomId: room.id,
                roomName: room.name,
                text: room.name,
                lightsOn: 0,
                lightCount: 0,
                temperature: nil,
                hasLinkedPins: false
            )
        }

        var lightsOn = 0
        var lightCount = 0
        var temperature: String?
        for pin in linked {
            let snapshot = snapshot(for: pin, in: snapshots)
            if isLight(pin, snapshot: snapshot) {
                lightCount += 1
                if snapshot?.isOn == true { lightsOn += 1 }
            }
            if temperature == nil, let reading = climateReading(pin, snapshot: snapshot) {
                temperature = reading
            }
        }

        var parts: [String] = []
        if lightCount > 0 {
            parts.append(lightsOn == 1 ? "1 light on" : "\(lightsOn) lights on")
        }
        if let temperature {
            parts.append(temperature)
        }
        if parts.isEmpty {
            parts.append(room.name)
        }
        return RoomStatusPill(
            roomId: room.id,
            roomName: room.name,
            text: parts.joined(separator: " · "),
            lightsOn: lightsOn,
            lightCount: lightCount,
            temperature: temperature,
            hasLinkedPins: true
        )
    }

    public static func snapshot(
        for pin: DevicePin,
        in snapshots: [String: EntitySnapshot]
    ) -> EntitySnapshot? {
        guard let raw = pin.entityId else { return nil }
        if let exact = snapshots[raw] { return exact }
        if case .valid(let id) = EntityIDRules.check(raw) {
            return snapshots[id]
        }
        return nil
    }

    private static func isLight(_ pin: DevicePin, snapshot: EntitySnapshot?) -> Bool {
        if snapshot?.domain == "light" { return true }
        return pin.kind == .light
    }

    private static func climateReading(_ pin: DevicePin, snapshot: EntitySnapshot?) -> String? {
        if pin.kind == .climate || snapshot?.domain == "climate" {
            if let snapshot {
                return snapshot.displayState
            }
        }
        guard let snapshot else { return nil }
        if isTemperature(pin, snapshot: snapshot) {
            return snapshot.displayState
        }
        return nil
    }

    static func isTemperature(_ pin: DevicePin, snapshot: EntitySnapshot) -> Bool {
        if pin.kind == .climate { return true }
        if snapshot.domain == "climate" { return true }
        let unit = (snapshot.unit ?? "").lowercased()
        if unit.contains("°") || unit == "c" || unit == "f" || unit.contains("celsius") || unit.contains("fahrenheit") {
            return true
        }
        let haystack = "\(pin.name) \(pin.entityId ?? "") \(snapshot.friendlyName ?? "") \(snapshot.entityId)".lowercased()
        return haystack.contains("temp")
    }
}
