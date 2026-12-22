import Foundation

/// Decides what to do when a running capture session stops delivering frames.
/// Pure state machine: the caller supplies time and frame arrival, so it can be tested without a card.
struct CaptureWatchdog: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case none
        /// Rebuild the session (attempt number, starting at 1).
        case restart(attempt: Int)
        /// A manually selected mode never produced a frame: go back to automatic.
        case revertMode
        /// Automatic restarts are exhausted. The session is left running in case the signal returns.
        case signalLost
        /// Frames are flowing again after a restart or a lost signal.
        case recovered
    }

    static let maxAttempts = 3
    /// Time allowed for the first frame after the session is (re)built.
    static let startupTimeout: Double = 6
    /// Time without frames that counts as a hang once video has been flowing.
    static let stallTimeout: Double = 3

    private(set) var attempts = 0
    private(set) var isSignalLost = false
    private var configuredAt: Double = 0
    private var isManualMode = false

    /// Call whenever a session is (re)configured. `isRecovery` keeps the attempt count.
    mutating func sessionConfigured(at time: Double, manualMode: Bool, isRecovery: Bool = false) {
        configuredAt = time
        isManualMode = manualMode
        if !isRecovery {
            attempts = 0
            isSignalLost = false
        }
    }

    mutating func evaluate(now: Double, lastFrame: Double?) -> Action {
        let frame = lastFrame.flatMap { $0 >= configuredAt ? $0 : nil }
        if let frame, now - frame < Self.stallTimeout {
            guard attempts > 0 || isSignalLost else { return .none }
            attempts = 0
            isSignalLost = false
            return .recovered
        }
        guard !isSignalLost else { return .none }

        if let frame {
            guard now - frame >= Self.stallTimeout else { return .none }
        } else {
            guard now - configuredAt >= Self.startupTimeout else { return .none }
            if isManualMode {
                isManualMode = false
                return .revertMode
            }
        }
        guard attempts < Self.maxAttempts else {
            isSignalLost = true
            return .signalLost
        }
        attempts += 1
        return .restart(attempt: attempts)
    }
}
