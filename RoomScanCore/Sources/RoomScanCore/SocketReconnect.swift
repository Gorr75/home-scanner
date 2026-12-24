import Foundation

public enum SocketReconnectPhase: Equatable, Sendable {
    case idle
    case connecting
    case connected
    /// Waiting `delay` seconds before the next attempt. `attempt` is 1-based.
    case waiting(attempt: Int, delay: TimeInterval)
    /// Token rejected, or the caller cancelled. No further retries.
    case stopped
}

/// Exponential backoff for the Home Assistant websocket.
/// Attempt 1 waits 1 s, then 2, 4, 8, 16, and 30 s after that.
public struct SocketReconnectMachine: Equatable, Sendable {
    public static let initialDelay: TimeInterval = 1
    public static let maxDelay: TimeInterval = 30
    public static let multiplier: Double = 2

    public private(set) var phase: SocketReconnectPhase
    /// Failed attempts since the last successful connection. Zero while connected.
    public private(set) var failedAttempts: Int

    public init(phase: SocketReconnectPhase = .idle, failedAttempts: Int = 0) {
        self.phase = phase
        self.failedAttempts = failedAttempts
    }

    public static func delay(forAttempt attempt: Int) -> TimeInterval {
        let step = max(attempt, 1) - 1
        let raw = initialDelay * pow(multiplier, Double(step))
        return min(maxDelay, raw)
    }

    public var isStopped: Bool {
        if case .stopped = phase { return true }
        return false
    }

    public var isConnected: Bool {
        if case .connected = phase { return true }
        return false
    }

    public mutating func start() {
        guard !isStopped else { return }
        phase = .connecting
    }

    public mutating func markConnected() {
        guard !isStopped else { return }
        failedAttempts = 0
        phase = .connected
    }

    /// Records a drop and returns the delay before the next connect.
    @discardableResult
    public mutating func markDropped() -> TimeInterval {
        guard !isStopped else { return 0 }
        failedAttempts += 1
        let delay = Self.delay(forAttempt: failedAttempts)
        phase = .waiting(attempt: failedAttempts, delay: delay)
        return delay
    }

    public mutating func markRetryDue() {
        guard case .waiting = phase else { return }
        phase = .connecting
    }

    public mutating func markUnauthorized() {
        phase = .stopped
    }

    public mutating func cancel() {
        phase = .stopped
    }
}
