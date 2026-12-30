import Foundation

/// Corner math for nested rounded rectangles. Outer radius equals inner radius plus padding.
public enum ConcentricCorner {
    public static func outer(inner: Double, padding: Double) -> Double {
        max(0, inner) + max(0, padding)
    }

    public static func inner(outer: Double, padding: Double) -> Double {
        max(0, outer - max(0, padding))
    }
}

/// Press-and-hold timing for destructive actions.
public enum HoldToConfirm {
    public static let duration: TimeInterval = 1.5
    /// Fast drain after the finger lifts before the hold completes.
    public static let drainDuration: TimeInterval = 0.18
    public static let undoWindow: TimeInterval = 4

    public static func fillProgress(elapsed: TimeInterval, duration: TimeInterval = duration) -> Double {
        guard duration > 0 else { return 1 }
        return min(1, max(0, elapsed / duration))
    }

    public static func drainProgress(
        from start: Double,
        elapsed: TimeInterval,
        drainDuration: TimeInterval = drainDuration
    ) -> Double {
        let clampedStart = min(1, max(0, start))
        guard drainDuration > 0 else { return 0 }
        let remaining = 1 - min(1, max(0, elapsed / drainDuration))
        return clampedStart * remaining
    }

    public static func isComplete(elapsed: TimeInterval, duration: TimeInterval = duration) -> Bool {
        fillProgress(elapsed: elapsed, duration: duration) >= 1
    }
}

/// In-memory edit that can roll back if the later disk write fails.
public struct OptimisticEdit<Value: Equatable>: Equatable {
    public private(set) var committed: Value
    public private(set) var displayed: Value

    public init(_ value: Value) {
        committed = value
        displayed = value
    }

    public var isDirty: Bool { displayed != committed }

    public mutating func apply(_ value: Value) {
        displayed = value
    }

    public mutating func commitSucceeded(_ value: Value? = nil) {
        let next = value ?? displayed
        committed = next
        displayed = next
    }

    public mutating func rollback() {
        displayed = committed
    }
}

public enum OptimisticHomeEdit {
    public static func applying(_ home: Home, _ body: (inout Home) -> Void) -> Home {
        var copy = home
        body(&copy)
        return copy
    }

    public static func failureMessage(_ error: Error) -> String {
        "Couldn't save that change. The last saved version is back. \(error.localizedDescription)"
    }
}
