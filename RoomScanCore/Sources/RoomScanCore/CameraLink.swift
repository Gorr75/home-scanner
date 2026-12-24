import Foundation

/// A Home Assistant `camera.*` entity shown for one room on the wall tablet.
/// Links live in kiosk preferences, not in `layout.json`.
public struct RoomCameraLink: Equatable, Sendable, Codable, Identifiable {
    public var roomId: UUID
    public var entityId: String
    public var name: String

    public var id: String { "\(roomId.uuidString)|\(entityId)" }

    public init(roomId: UUID, entityId: String, name: String) {
        self.roomId = roomId
        self.entityId = entityId
        self.name = name
    }
}

/// Resolves which camera belongs to a room: an explicit room link, then a pin
/// whose `entity_id` is a `camera.*` entity.
public enum CameraLink {
    public static func isCameraEntity(_ raw: String?) -> Bool {
        guard let raw, case .valid(let id) = EntityIDRules.check(raw) else { return false }
        return domain(of: id) == "camera"
    }

    public static func canonicalCameraID(_ raw: String?) -> String? {
        guard let raw, case .valid(let id) = EntityIDRules.check(raw), domain(of: id) == "camera" else {
            return nil
        }
        return id
    }

    /// Home Assistant still-image path. The caller authorizes with the Keychain token.
    public static func proxyPath(entityId: String) -> String? {
        guard let id = canonicalCameraID(entityId) else { return nil }
        return "/api/camera_proxy/\(id)"
    }

    /// Cameras for the whole house. Explicit room links win over pins in the same room.
    /// A pin with a `camera.*` id is included even when the room has no stored link.
    public static func cameras(
        in home: Home,
        extra: [RoomCameraLink] = []
    ) -> [RoomCameraLink] {
        var seen = Set<String>()
        var links: [RoomCameraLink] = []

        for extraLink in extra {
            guard home.room(id: extraLink.roomId) != nil else { continue }
            guard let entityId = canonicalCameraID(extraLink.entityId) else { continue }
            let key = extraLink.roomId.uuidString + "|" + entityId
            guard seen.insert(key).inserted else { continue }
            let name = extraLink.name.trimmingCharacters(in: .whitespacesAndNewlines)
            links.append(RoomCameraLink(
                roomId: extraLink.roomId,
                entityId: entityId,
                name: name.isEmpty ? entityId : name
            ))
        }

        for pin in home.pins {
            guard let roomId = pin.roomId, home.room(id: roomId) != nil else { continue }
            guard let entityId = canonicalCameraID(pin.entityId) else { continue }
            let key = roomId.uuidString + "|" + entityId
            guard seen.insert(key).inserted else { continue }
            let name = pin.name.trimmingCharacters(in: .whitespacesAndNewlines)
            links.append(RoomCameraLink(
                roomId: roomId,
                entityId: entityId,
                name: name.isEmpty ? entityId : name
            ))
        }

        return links
    }

    public static func camera(for roomId: UUID, in links: [RoomCameraLink]) -> RoomCameraLink? {
        links.first { $0.roomId == roomId }
    }

    public static func cameras(for roomId: UUID, in links: [RoomCameraLink]) -> [RoomCameraLink] {
        links.filter { $0.roomId == roomId }
    }

    private static func domain(of entityId: String) -> String {
        String(entityId.split(separator: ".").first ?? "")
    }
}
