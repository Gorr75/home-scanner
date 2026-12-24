import Foundation

/// One trigger entity mapped onto a room. Stored in kiosk preferences.
public struct KioskTriggerMapping: Equatable, Sendable, Codable, Identifiable {
    public var entityId: String
    public var roomId: UUID

    public var id: String { entityId }

    public init(entityId: String, roomId: UUID) {
        self.entityId = entityId
        self.roomId = roomId
    }
}

/// Rising-edge memory for event zoom. The view owns one copy and feeds snapshots in.
public struct KioskEventZoomMemory: Equatable, Sendable {
    public var previousStates: [String: String]
    public var lastFiredAt: [String: Date]
    public var activeRoomId: UUID?
    public var returnAt: Date?

    public init(
        previousStates: [String: String] = [:],
        lastFiredAt: [String: Date] = [:],
        activeRoomId: UUID? = nil,
        returnAt: Date? = nil
    ) {
        self.previousStates = previousStates
        self.lastFiredAt = lastFiredAt
        self.activeRoomId = activeRoomId
        self.returnAt = returnAt
    }

    public static let empty = KioskEventZoomMemory()
}

public enum KioskEventZoomAction: Equatable, Sendable {
    case none
    /// Fly to this room and open its panel. `cameraEntityId` is the room camera when one is linked.
    case focus(roomId: UUID, cameraEntityId: String?)
    case returnToHouse
}

/// Pure trigger, mapping, cooldown, and timeout logic for wall-tablet event zoom.
public enum KioskEventZoom {
    public static let defaultTimeout: TimeInterval = 45
    public static let defaultCooldown: TimeInterval = 20
    public static let timeoutChoices: [TimeInterval] = [20, 45, 90, 180]
    public static let cooldownChoices: [TimeInterval] = [10, 20, 45, 90]

    public static func clampedTimeout(_ value: TimeInterval) -> TimeInterval {
        min(300, max(10, value))
    }

    public static func clampedCooldown(_ value: TimeInterval) -> TimeInterval {
        min(300, max(5, value))
    }

    /// Canonical ids from a mapping list, dropping invalid or duplicate entries.
    public static func watchedIDs(_ mappings: [KioskTriggerMapping]) -> [String] {
        var seen = Set<String>()
        var ids: [String] = []
        for mapping in mappings {
            guard case .valid(let id) = EntityIDRules.check(mapping.entityId) else { continue }
            guard seen.insert(id).inserted else { continue }
            ids.append(id)
        }
        return ids
    }

    public static func mapping(
        for entityId: String,
        in mappings: [KioskTriggerMapping]
    ) -> KioskTriggerMapping? {
        guard case .valid(let id) = EntityIDRules.check(entityId) else { return nil }
        return mappings.first { mapping in
            if case .valid(let mapped) = EntityIDRules.check(mapping.entityId) {
                return mapped == id
            }
            return false
        }
    }

    /// Active means the trigger is "on" for zoom: binary sensors and switches,
    /// an unlocked lock, an open cover, or a generic `on`.
    public static func isActive(state: String, domain: String) -> Bool {
        let value = state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch domain {
        case "lock":
            return value == "unlocked" || value == "unlocking" || value == "open" || value == "opening"
        case "cover":
            return value == "open" || value == "opening"
        case "binary_sensor", "switch", "input_boolean", "light", "fan":
            return value == "on"
        default:
            return value == "on" || value == "open" || value == "unlocked" || value == "home"
        }
    }

    public static func isActive(_ snapshot: EntitySnapshot) -> Bool {
        isActive(state: snapshot.state, domain: snapshot.domain)
    }

    /// First sample never fires, so a doorbell that is already on at launch stays quiet.
    public static func isRisingEdge(previous: String?, current: String, domain: String) -> Bool {
        guard let previous else { return false }
        return !isActive(state: previous, domain: domain) && isActive(state: current, domain: domain)
    }

    /// Observe the latest snapshots. Returns at most one action per call.
    /// A timeout return wins over a new trigger in the same tick so the house
    /// is restored before another fly-in.
    public static func observe(
        memory: KioskEventZoomMemory,
        snapshots: [String: EntitySnapshot],
        mappings: [KioskTriggerMapping],
        cameras: [RoomCameraLink],
        now: Date,
        timeout: TimeInterval = defaultTimeout,
        cooldown: TimeInterval = defaultCooldown,
        enabled: Bool
    ) -> (KioskEventZoomMemory, KioskEventZoomAction) {
        var next = memory
        let currentStates = states(from: snapshots, mappings: mappings)

        if !enabled {
            next.previousStates = currentStates
            next.activeRoomId = nil
            next.returnAt = nil
            return (next, .none)
        }

        if let returnAt = next.returnAt, now >= returnAt {
            next.previousStates = currentStates
            next.activeRoomId = nil
            next.returnAt = nil
            return (next, .returnToHouse)
        }

        let hold = clampedTimeout(timeout)
        let quiet = clampedCooldown(cooldown)

        for mapping in mappings {
            guard case .valid(let entityId) = EntityIDRules.check(mapping.entityId) else { continue }
            guard let snapshot = snapshot(for: entityId, in: snapshots) else { continue }
            let previous = next.previousStates[entityId]
            guard isRisingEdge(previous: previous, current: snapshot.state, domain: snapshot.domain) else {
                continue
            }
            if let last = next.lastFiredAt[entityId], now.timeIntervalSince(last) < quiet {
                continue
            }
            next.lastFiredAt[entityId] = now
            next.activeRoomId = mapping.roomId
            next.returnAt = now.addingTimeInterval(hold)
            next.previousStates = currentStates
            let camera = CameraLink.camera(for: mapping.roomId, in: cameras)?.entityId
            return (next, .focus(roomId: mapping.roomId, cameraEntityId: camera))
        }

        next.previousStates = currentStates
        return (next, .none)
    }

    /// User tap or overlay interaction cancels the pending auto-return.
    public static func cancelReturn(_ memory: KioskEventZoomMemory) -> KioskEventZoomMemory {
        var next = memory
        next.returnAt = nil
        return next
    }

    private static func states(
        from snapshots: [String: EntitySnapshot],
        mappings: [KioskTriggerMapping]
    ) -> [String: String] {
        var map: [String: String] = [:]
        for mapping in mappings {
            guard case .valid(let entityId) = EntityIDRules.check(mapping.entityId) else { continue }
            if let snapshot = snapshot(for: entityId, in: snapshots) {
                map[entityId] = snapshot.state
            }
        }
        return map
    }

    private static func snapshot(
        for entityId: String,
        in snapshots: [String: EntitySnapshot]
    ) -> EntitySnapshot? {
        if let exact = snapshots[entityId] { return exact }
        return snapshots.first { key, value in
            if case .valid(let id) = EntityIDRules.check(key) { return id == entityId }
            return value.entityId == entityId
        }?.value
    }
}
