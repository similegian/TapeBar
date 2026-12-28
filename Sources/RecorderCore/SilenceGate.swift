import Foundation

public enum SilenceAction: String, CaseIterable, Codable, Sendable {
    case split = "New file"
    case pause = "Pause same file"
}

public struct SilenceGate: Sendable {
    public enum State: Equatable, Sendable { case waiting, recording, paused }
    public enum Decision: Equatable, Sendable { case buffer, start, write, split, pause, resume }

    public private(set) var state: State = .waiting
    public private(set) var quietSeconds: Double = 0
    public let threshold: Double
    public let holdSeconds: Double
    public let action: SilenceAction

    public init(threshold: Double, holdSeconds: Double, action: SilenceAction) {
        self.threshold = threshold
        self.holdSeconds = max(0, holdSeconds)
        self.action = action
    }

    /// Evaluate one consecutive audio block; quiet hold is measured in captured audio time.
    public mutating func advance(db: Double, seconds: Double) -> Decision {
        guard seconds > 0, seconds.isFinite else { return .buffer }
        let audible = db.isFinite && db >= threshold
        switch state {
        case .waiting:
            if audible {
                state = .recording
                quietSeconds = 0
                return .start
            }
            return .buffer
        case .paused:
            if audible {
                state = .recording
                quietSeconds = 0
                return .resume
            }
            return .buffer
        case .recording:
            if audible {
                quietSeconds = 0
                return .write
            }
            quietSeconds += seconds
            if quietSeconds + 0.000001 >= holdSeconds {
                quietSeconds = 0
                if action == .split {
                    state = .waiting
                    return .split
                }
                state = .paused
                return .pause
            }
            return .write
        }
    }
}
