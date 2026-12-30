import Foundation

/// A named camera saved from the 3D view, such as Kitchen or Yard.
public struct CameraBookmark: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var viewpoint: CameraViewpoint

    public init(id: UUID = UUID(), name: String, viewpoint: CameraViewpoint) {
        self.id = id
        self.name = name
        self.viewpoint = viewpoint
    }
}

/// A Home Assistant scene or script shown on the living-home bottom bar.
public struct SceneShortcut: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var entityId: String

    public init(id: UUID = UUID(), name: String, entityId: String) {
        self.id = id
        self.name = name
        self.entityId = entityId
    }

    public var domain: String {
        entityId.split(separator: ".").first.map(String.init) ?? "scene"
    }

    public var service: String {
        domain == "script" ? "turn_on" : "turn_on"
    }
}
