import Foundation

/// Pixel offset applied while the kiosk is dimmed, in points.
public struct KioskShift: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = KioskShift(x: 0, y: 0)
}

/// What the wall-tablet view should draw at one instant.
public struct KioskIdleSnapshot: Equatable, Sendable {
    public var dimmed: Bool
    /// Black overlay opacity. Zero while the picture is awake.
    public var overlayOpacity: Double
    public var shift: KioskShift
    /// True while SceneKit should stop drawing new frames.
    public var renderingPaused: Bool

    public init(dimmed: Bool, overlayOpacity: Double, shift: KioskShift, renderingPaused: Bool) {
        self.dimmed = dimmed
        self.overlayOpacity = overlayOpacity
        self.shift = shift
        self.renderingPaused = renderingPaused
    }

    public static let awake = KioskIdleSnapshot(
        dimmed: false,
        overlayOpacity: 0,
        shift: .zero,
        renderingPaused: false
    )
}

/// Idle dimming and burn-in shift. The view supplies `now` and the last tap.
public enum KioskIdle {
    /// Quiet time before the picture dims. One minute is long enough to use a room panel.
    public static let defaultInterval: TimeInterval = 60
    public static let dimOverlayOpacity: Double = 0.42
    /// A few points, enough to move static labels off the same pixels.
    public static let shiftAmplitude: Double = 4
    /// Full cycle of the eight-step drift.
    public static let shiftPeriod: TimeInterval = 24

    public static let intervalChoices: [TimeInterval] = [30, 60, 120, 300]

    public static func clampedInterval(_ value: TimeInterval) -> TimeInterval {
        min(600, max(15, value))
    }

    public static func snapshot(
        now: Date,
        lastInteraction: Date,
        idleInterval: TimeInterval = defaultInterval
    ) -> KioskIdleSnapshot {
        let interval = clampedInterval(idleInterval)
        let quiet = now.timeIntervalSince(lastInteraction)
        guard quiet >= interval else { return .awake }
        let dimmedFor = quiet - interval
        return KioskIdleSnapshot(
            dimmed: true,
            overlayOpacity: dimOverlayOpacity,
            shift: shift(dimmedFor: dimmedFor),
            renderingPaused: true
        )
    }

    /// Eight positions around a small square. Step 0 is already shifted so labels leave their rest pixels.
    public static func shift(dimmedFor elapsed: TimeInterval) -> KioskShift {
        let period = max(shiftPeriod, 1)
        let wrapped = elapsed.truncatingRemainder(dividingBy: period)
        let positive = wrapped < 0 ? wrapped + period : wrapped
        let step = Int((positive / period) * 8) % 8
        let a = shiftAmplitude
        let corners: [(Double, Double)] = [
            (a, 0), (a, a), (0, a), (-a, a),
            (-a, 0), (-a, -a), (0, -a), (a, -a)
        ]
        let corner = corners[step]
        return KioskShift(x: corner.0, y: corner.1)
    }
}

/// Tiny connection label for the kiosk chrome.
public enum KioskConnectionStatus: String, Equatable, Sendable {
    case mock
    case connecting
    case live
    case polling
    case reconnecting

    public var label: String {
        switch self {
        case .mock: return "Sample"
        case .connecting: return "Connecting"
        case .live: return "Live"
        case .polling: return "Polling"
        case .reconnecting: return "Reconnecting"
        }
    }
}
