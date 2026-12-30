import Foundation

/// Simple stand-in drawn at a pin for a cover, window, door, gate, garage, or blind.
public enum OpeningProxyKind: String, Codable, CaseIterable, Hashable, Sendable {
    case hinged
    case sliding
    case rolling
    case slats

    public var label: String {
        switch self {
        case .hinged: return "Hinged panel"
        case .sliding: return "Sliding gate"
        case .rolling: return "Rolling blind"
        case .slats: return "Slats"
        }
    }
}

/// Size of the proxy in meters. Defaults fit a typical interior door or window.
public struct OpeningProxySize: Equatable, Sendable, Codable {
    public var width: Double
    public var height: Double
    public var depth: Double

    public init(width: Double = 0.9, height: Double = 2.0, depth: Double = 0.06) {
        self.width = width
        self.height = height
        self.depth = depth
    }

    public static let `default` = OpeningProxySize()

    public func clamped() -> OpeningProxySize {
        OpeningProxySize(
            width: min(6, max(0.3, width)),
            height: min(4, max(0.3, height)),
            depth: min(0.4, max(0.02, depth))
        )
    }
}

/// Pose of a proxy for a 0...1 open fraction. SceneKit applies these as local transforms.
public struct OpeningProxyPose: Equatable, Sendable {
    /// 0 closed, 1 fully open.
    public var openFraction: Double
    /// Hinged yaw in radians. Zero when closed.
    public var hingeRadians: Double
    /// Sliding travel along local X, meters.
    public var slideMeters: Double
    /// Rolling remaining height, 0...1 of the closed height.
    public var remainingHeight: Double
    /// Slat tilt in radians.
    public var slatRadians: Double

    public init(
        openFraction: Double,
        hingeRadians: Double,
        slideMeters: Double,
        remainingHeight: Double,
        slatRadians: Double
    ) {
        self.openFraction = openFraction
        self.hingeRadians = hingeRadians
        self.slideMeters = slideMeters
        self.remainingHeight = remainingHeight
        self.slatRadians = slatRadians
    }
}

/// Maps Home Assistant cover position and door/window sensors onto a 0...1 open fraction.
public enum CoverMotion {
    public static let hingeOpenRadians = Double.pi * 0.5
    public static let slatOpenRadians = Double.pi * 0.42

    /// Nil when the entity is not an opening this view animates.
    public static func openFraction(snapshot: EntitySnapshot, pin: DevicePin? = nil) -> Double? {
        if snapshot.domain == "light" { return nil }
        switch snapshot.domain {
        case "cover":
            return coverFraction(snapshot)
        case "binary_sensor":
            return binaryFraction(snapshot)
        case "lock":
            return nil
        default:
            if pin?.kind == .cover || pin?.proxyKind != nil {
                return coverFraction(snapshot) ?? binaryFraction(snapshot)
            }
            return nil
        }
    }

    public static func inferredKind(pin: DevicePin, snapshot: EntitySnapshot?) -> OpeningProxyKind? {
        if let stored = pin.proxyKind { return stored }
        let haystack = [
            pin.name,
            pin.entityId ?? "",
            snapshot?.deviceClass ?? "",
            snapshot?.friendlyName ?? ""
        ].joined(separator: " ").lowercased()
        if haystack.contains("blind") || haystack.contains("shade") || haystack.contains("shutter") {
            return haystack.contains("slat") || haystack.contains("venetian") ? .slats : .rolling
        }
        if haystack.contains("garage") {
            return .rolling
        }
        if haystack.contains("gate") {
            return .sliding
        }
        if haystack.contains("window") || haystack.contains("door") || pin.kind == .cover {
            return .hinged
        }
        if snapshot?.domain == "cover" { return .hinged }
        if snapshot?.domain == "binary_sensor", isOpeningSensor(snapshot) { return .hinged }
        return nil
    }

    public static func pose(
        kind: OpeningProxyKind,
        openFraction: Double,
        size: OpeningProxySize = .default
    ) -> OpeningProxyPose {
        let fraction = min(1, max(0, openFraction))
        let clamped = size.clamped()
        switch kind {
        case .hinged:
            return OpeningProxyPose(
                openFraction: fraction,
                hingeRadians: hingeOpenRadians * fraction,
                slideMeters: 0,
                remainingHeight: 1,
                slatRadians: 0
            )
        case .sliding:
            return OpeningProxyPose(
                openFraction: fraction,
                hingeRadians: 0,
                slideMeters: clamped.width * fraction,
                remainingHeight: 1,
                slatRadians: 0
            )
        case .rolling:
            return OpeningProxyPose(
                openFraction: fraction,
                hingeRadians: 0,
                slideMeters: 0,
                remainingHeight: 1 - fraction,
                slatRadians: 0
            )
        case .slats:
            return OpeningProxyPose(
                openFraction: fraction,
                hingeRadians: 0,
                slideMeters: 0,
                remainingHeight: 1,
                slatRadians: slatOpenRadians * fraction
            )
        }
    }

    public static func isOpeningSensor(_ snapshot: EntitySnapshot?) -> Bool {
        guard let snapshot, snapshot.domain == "binary_sensor" else { return false }
        let device = (snapshot.deviceClass ?? "").lowercased()
        if ["door", "window", "garage_door", "opening", "gate"].contains(device) {
            return true
        }
        let name = ((snapshot.friendlyName ?? "") + " " + snapshot.entityId).lowercased()
        return name.contains("door") || name.contains("window") || name.contains("gate") || name.contains("garage")
    }

    public static func isOpen(_ snapshot: EntitySnapshot) -> Bool {
        (openFraction(snapshot: snapshot) ?? 0) > 0.02
    }

    /// Cover `current_position` is 0 closed ... 100 open. Missing position uses the state string.
    public static func coverFraction(_ snapshot: EntitySnapshot) -> Double? {
        guard snapshot.domain == "cover" || snapshot.coverPosition != nil else {
            if snapshot.domain != "cover" { return nil }
            return stateFraction(snapshot.state)
        }
        if let position = snapshot.coverPosition {
            return min(1, max(0, position / 100))
        }
        return stateFraction(snapshot.state)
    }

    public static func binaryFraction(_ snapshot: EntitySnapshot) -> Double? {
        guard snapshot.domain == "binary_sensor" else { return nil }
        guard isOpeningSensor(snapshot) else { return nil }
        switch snapshot.state.lowercased() {
        case "on", "open", "opening":
            return 1
        case "off", "closed", "closing":
            return 0
        default:
            return nil
        }
    }

    private static func stateFraction(_ state: String) -> Double? {
        switch state.lowercased() {
        case "open", "opening":
            return 1
        case "closed", "closing":
            return 0
        default:
            return nil
        }
    }
}
