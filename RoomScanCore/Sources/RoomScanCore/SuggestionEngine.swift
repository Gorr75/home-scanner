import Foundation

/// Toggleable local rules over Home Assistant (or mock) state.
public struct SuggestionRuleSettings: Equatable, Sendable, Codable {
    public var climateWithOpening: Bool
    public var gateOpenEnabled: Bool
    /// Minutes a gate or garage may stay open before the card appears.
    public var gateOpenMinutes: Double
    public var emptyRoomLightsEnabled: Bool
    /// Minutes with no motion while lights stay on.
    public var emptyRoomMinutes: Double

    public init(
        climateWithOpening: Bool = true,
        gateOpenEnabled: Bool = true,
        gateOpenMinutes: Double = 10,
        emptyRoomLightsEnabled: Bool = true,
        emptyRoomMinutes: Double = 15
    ) {
        self.climateWithOpening = climateWithOpening
        self.gateOpenEnabled = gateOpenEnabled
        self.gateOpenMinutes = gateOpenMinutes
        self.emptyRoomLightsEnabled = emptyRoomLightsEnabled
        self.emptyRoomMinutes = emptyRoomMinutes
    }

    public static let `default` = SuggestionRuleSettings()
}

public enum SuggestionPreference {
    public static let climateKey = "se.jansson.homescan.suggest.climateOpening"
    public static let gateKey = "se.jansson.homescan.suggest.gateOpen"
    public static let gateMinutesKey = "se.jansson.homescan.suggest.gateMinutes"
    public static let emptyLightsKey = "se.jansson.homescan.suggest.emptyLights"
    public static let emptyMinutesKey = "se.jansson.homescan.suggest.emptyMinutes"

    public static func load(defaults: UserDefaults = .standard) -> SuggestionRuleSettings {
        var settings = SuggestionRuleSettings.default
        if defaults.object(forKey: climateKey) != nil {
            settings.climateWithOpening = defaults.bool(forKey: climateKey)
        }
        if defaults.object(forKey: gateKey) != nil {
            settings.gateOpenEnabled = defaults.bool(forKey: gateKey)
        }
        let gateMinutes = defaults.double(forKey: gateMinutesKey)
        if gateMinutes > 0 { settings.gateOpenMinutes = gateMinutes }
        if defaults.object(forKey: emptyLightsKey) != nil {
            settings.emptyRoomLightsEnabled = defaults.bool(forKey: emptyLightsKey)
        }
        let emptyMinutes = defaults.double(forKey: emptyMinutesKey)
        if emptyMinutes > 0 { settings.emptyRoomMinutes = emptyMinutes }
        return settings
    }
}

/// One card the 3D view can offer. The action is a Home Assistant service call.
public struct HomeSuggestion: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var detail: String
    public var actionTitle: String
    public var pinID: UUID?
    public var entityId: String
    public var serviceDomain: String
    public var service: String
    /// Lock and gate actions need the hold-to-confirm control.
    public var requiresHold: Bool

    public init(
        id: String,
        title: String,
        detail: String,
        actionTitle: String,
        pinID: UUID?,
        entityId: String,
        serviceDomain: String,
        service: String,
        requiresHold: Bool
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.actionTitle = actionTitle
        self.pinID = pinID
        self.entityId = entityId
        self.serviceDomain = serviceDomain
        self.service = service
        self.requiresHold = requiresHold
    }
}

/// Small local rule engine. No Home Assistant connection still evaluates mock snapshots.
public enum SuggestionEngine {
    public static func suggestions(
        pins: [DevicePin],
        rooms: [Room],
        snapshots: [String: EntitySnapshot],
        settings: SuggestionRuleSettings = .default,
        now: Date = Date()
    ) -> [HomeSuggestion] {
        var cards: [HomeSuggestion] = []
        if settings.climateWithOpening {
            cards.append(contentsOf: climateOpeningCards(pins: pins, snapshots: snapshots))
        }
        if settings.gateOpenEnabled {
            cards.append(contentsOf: gateOpenCards(
                pins: pins,
                snapshots: snapshots,
                minutes: settings.gateOpenMinutes,
                now: now
            ))
        }
        if settings.emptyRoomLightsEnabled {
            cards.append(contentsOf: emptyRoomLightCards(
                pins: pins,
                rooms: rooms,
                snapshots: snapshots,
                minutes: settings.emptyRoomMinutes,
                now: now
            ))
        }
        return cards
    }

    private static func climateOpeningCards(
        pins: [DevicePin],
        snapshots: [String: EntitySnapshot]
    ) -> [HomeSuggestion] {
        let openings = pins.compactMap { pin -> (DevicePin, EntitySnapshot)? in
            guard let snapshot = snapshot(for: pin, in: snapshots) else { return nil }
            guard CoverMotion.isOpen(snapshot) || (CoverMotion.openFraction(snapshot: snapshot, pin: pin) ?? 0) > 0.02 else {
                return nil
            }
            guard isWindowOrDoor(pin: pin, snapshot: snapshot) else { return nil }
            return (pin, snapshot)
        }
        guard let opening = openings.first else { return [] }
        let climates = pins.compactMap { pin -> (DevicePin, EntitySnapshot)? in
            guard let snapshot = snapshot(for: pin, in: snapshots) else { return nil }
            guard isClimateOn(snapshot) else { return nil }
            return (pin, snapshot)
        }
        guard let climate = climates.first else { return [] }
        let openPercent = Int(((CoverMotion.openFraction(snapshot: opening.1, pin: opening.0) ?? 1) * 100).rounded())
        return [
            HomeSuggestion(
                id: "climate-opening:\(opening.0.id.uuidString):\(climate.0.id.uuidString)",
                title: "\(opening.0.name) is open",
                detail: "Open \(openPercent)% while \(climate.0.name) is on.",
                actionTitle: "Turn off heating",
                pinID: opening.0.id,
                entityId: climate.1.entityId,
                serviceDomain: "climate",
                service: "turn_off",
                requiresHold: false
            )
        ]
    }

    private static func gateOpenCards(
        pins: [DevicePin],
        snapshots: [String: EntitySnapshot],
        minutes: Double,
        now: Date
    ) -> [HomeSuggestion] {
        let threshold = max(1, minutes) * 60
        var cards: [HomeSuggestion] = []
        for pin in pins {
            guard let snapshot = snapshot(for: pin, in: snapshots) else { continue }
            guard isGateOrGarage(pin: pin, snapshot: snapshot) else { continue }
            guard CoverMotion.isOpen(snapshot) || (CoverMotion.openFraction(snapshot: snapshot, pin: pin) ?? 0) > 0.02 else {
                continue
            }
            let changed = snapshot.lastChanged ?? now
            guard now.timeIntervalSince(changed) >= threshold else { continue }
            let hold = isGate(pin: pin, snapshot: snapshot) || snapshot.domain == "lock"
            let domain = snapshot.domain == "cover" ? "cover" : snapshot.domain
            let service = snapshot.domain == "cover" ? "close_cover" : "turn_off"
            cards.append(
                HomeSuggestion(
                    id: "gate-open:\(pin.id.uuidString)",
                    title: "\(pin.name) is open",
                    detail: "Open longer than \(Int(minutes.rounded())) min.",
                    actionTitle: "Close",
                    pinID: pin.id,
                    entityId: snapshot.entityId,
                    serviceDomain: domain,
                    service: service,
                    requiresHold: hold
                )
            )
        }
        return cards
    }

    private static func emptyRoomLightCards(
        pins: [DevicePin],
        rooms: [Room],
        snapshots: [String: EntitySnapshot],
        minutes: Double,
        now: Date
    ) -> [HomeSuggestion] {
        let threshold = max(1, minutes) * 60
        var cards: [HomeSuggestion] = []
        for room in rooms {
            let roomPins = pins.filter { $0.roomId == room.id }
            let lights = roomPins.compactMap { pin -> (DevicePin, EntitySnapshot)? in
                guard let snapshot = snapshot(for: pin, in: snapshots) else { return nil }
                guard snapshot.domain == "light", snapshot.state == "on" else { return nil }
                return (pin, snapshot)
            }
            guard let light = lights.first else { continue }
            let motions = roomPins.compactMap { pin -> EntitySnapshot? in
                guard let snapshot = snapshot(for: pin, in: snapshots) else { return nil }
                guard isMotion(snapshot) else { return nil }
                return snapshot
            }
            guard !motions.isEmpty else { continue }
            let occupied = motions.contains { $0.state == "on" }
            guard !occupied else { continue }
            let quietSince = motions.compactMap(\.lastChanged).min() ?? now
            guard now.timeIntervalSince(quietSince) >= threshold else { continue }
            cards.append(
                HomeSuggestion(
                    id: "empty-lights:\(room.id.uuidString)",
                    title: "Lights on in \(room.name)",
                    detail: "No motion for \(Int(minutes.rounded())) min.",
                    actionTitle: "Turn off",
                    pinID: light.0.id,
                    entityId: light.1.entityId,
                    serviceDomain: "light",
                    service: "turn_off",
                    requiresHold: false
                )
            )
        }
        return cards
    }

    public static func isClimateOn(_ snapshot: EntitySnapshot) -> Bool {
        guard snapshot.domain == "climate" else { return false }
        let state = snapshot.state.lowercased()
        if ["off", "unavailable", "unknown"].contains(state) { return false }
        if let action = snapshot.hvacAction?.lowercased(), ["heating", "cooling", "fan"].contains(action) {
            return true
        }
        return ["heat", "cool", "heat_cool", "auto", "dry", "fan_only", "on"].contains(state)
    }

    public static func isMotion(_ snapshot: EntitySnapshot) -> Bool {
        guard snapshot.domain == "binary_sensor" else { return false }
        let device = (snapshot.deviceClass ?? "").lowercased()
        if device == "motion" || device == "occupancy" || device == "presence" { return true }
        let name = ((snapshot.friendlyName ?? "") + " " + snapshot.entityId).lowercased()
        return name.contains("motion") || name.contains("occupancy")
    }

    private static func isWindowOrDoor(pin: DevicePin, snapshot: EntitySnapshot) -> Bool {
        if isGateOrGarage(pin: pin, snapshot: snapshot) { return false }
        if CoverMotion.isOpeningSensor(snapshot) { return true }
        let haystack = (pin.name + " " + (pin.entityId ?? "")).lowercased()
        return haystack.contains("window") || haystack.contains("door") || pin.kind == .cover
    }

    private static func isGateOrGarage(pin: DevicePin, snapshot: EntitySnapshot) -> Bool {
        isGate(pin: pin, snapshot: snapshot) || isGarage(pin: pin, snapshot: snapshot)
    }

    private static func isGate(pin: DevicePin, snapshot: EntitySnapshot) -> Bool {
        let haystack = haystack(pin: pin, snapshot: snapshot)
        return haystack.contains("gate")
    }

    private static func isGarage(pin: DevicePin, snapshot: EntitySnapshot) -> Bool {
        let haystack = haystack(pin: pin, snapshot: snapshot)
        return haystack.contains("garage") || (snapshot.deviceClass ?? "").lowercased() == "garage_door"
    }

    private static func haystack(pin: DevicePin, snapshot: EntitySnapshot) -> String {
        [
            pin.name,
            pin.entityId ?? "",
            snapshot.friendlyName ?? "",
            snapshot.deviceClass ?? "",
            snapshot.entityId
        ].joined(separator: " ").lowercased()
    }

    private static func snapshot(for pin: DevicePin, in snapshots: [String: EntitySnapshot]) -> EntitySnapshot? {
        guard let raw = pin.entityId else { return nil }
        if let exact = snapshots[raw] { return exact }
        if case .valid(let id) = EntityIDRules.check(raw) {
            return snapshots[id]
        }
        return nil
    }
}
