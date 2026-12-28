import Foundation

/// Decides by capture time, not arrival time, which audio falls in a pause.
/// Mixed audio reaches the writer about half a second after it was captured, so
/// acting on arrival would drop wanted audio and keep audio from the pause.
public struct PauseTimeline {
    public struct Run: Equatable {
        public let offset: Int
        public let count: Int
        public let recorded: Bool
        public init(offset: Int, count: Int, recorded: Bool) {
            self.offset = offset; self.count = count; self.recorded = recorded
        }
    }

    private var changes: [(time: TimeInterval, paused: Bool)] = []

    public init() {}

    public mutating func set(paused: Bool, at time: TimeInterval) {
        guard time.isFinite, paused != (changes.last?.paused ?? false) else { return }
        changes.append((max(time, changes.last?.time ?? time), paused))
    }

    /// Split a block that starts at `start` into recorded and paused runs.
    public func runs(start: TimeInterval, frames: Int, sampleRate: Double) -> [Run] {
        guard frames > 0 else { return [] }
        var result: [Run] = []
        var offset = 0
        var recorded = true
        for change in changes {
            // Round so that a frame partly inside the pause is never recorded.
            let position = ((change.time - start) * sampleRate).rounded(change.paused ? .down : .up)
            let boundary = Int(max(0, min(Double(frames), position)))
            if boundary > offset {
                result.append(Run(offset: offset, count: boundary - offset, recorded: recorded))
                offset = boundary
            }
            recorded = !change.paused
        }
        if offset < frames { result.append(Run(offset: offset, count: frames - offset, recorded: recorded)) }
        return result
    }
}
