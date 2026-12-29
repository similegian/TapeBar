import Foundation

/// Stereo blocks placed on a common, integer frame timeline. The audio front end
/// converts device sample rates and host timestamps before feeding this mixer.
/// Missing portions of either input are represented by zeroes rather than compressing time.
public struct StereoBlock {
    public let start: Int64
    public let left: [Float]
    public let right: [Float]
    public var end: Int64 { start + Int64(left.count) }
    public init(start: Int64, left: [Float], right: [Float]) {
        self.start = start
        let n = min(left.count,right.count)
        self.left = Array(left.prefix(n)); self.right = Array(right.prefix(n))
    }
}

/// How two mixed inputs share the stereo output.
public enum ChannelLayout: String {
    /// Both inputs in both channels, scaled by their gains.
    case mixed
    /// Microphone on the left, playback on the right. Each becomes mono and keeps
    /// its own level: nothing is summed, so no headroom is needed.
    case separate
}

public struct TimelineMixer {
    public enum Input { case speaker, microphone }
    private var speaker: [StereoBlock] = []
    private var mic: [StereoBlock] = []
    public private(set) var cursor: Int64?
    public private(set) var latestEnd: Int64?
    public private(set) var rendered = false
    /// Frames of each input that arrived after their place was already written.
    public private(set) var lostSpeaker: Int64 = 0
    public private(set) var lostMic: Int64 = 0
    private var speakerEnd = Int64.min
    private var micEnd = Int64.min
    public let speakerGain: Float
    public let micGain: Float
    public let layout: ChannelLayout
    public init(speakerGain: Float = 0.5, micGain: Float = 0.5, layout: ChannelLayout = .mixed) {
        self.speakerGain = speakerGain; self.micGain = micGain; self.layout = layout
    }

    public mutating func insert(_ block: StereoBlock, from input: Input) {
        guard block.end > block.start else { return }
        // Frames that repeat what the same input already delivered are not a loss.
        let written = rendered ? cursor : nil
        func lost(after end: Int64) -> Int64 {
            guard let written else { return 0 }
            return max(0, min(block.end, written) - max(block.start, end))
        }
        switch input {
        case .speaker:
            lostSpeaker += lost(after: speakerEnd)
            speakerEnd = max(speakerEnd, block.end)
        case .microphone:
            lostMic += lost(after: micEnd)
            micEnd = max(micEnd, block.end)
        }
        if let written, block.end <= written { return }
        if cursor == nil { cursor = block.start }
        else if !rendered, let old = cursor { cursor = min(old,block.start) }
        latestEnd = max(latestEnd ?? block.end,block.end)
        switch input {
        case .speaker: speaker.append(block)
        case .microphone: mic.append(block)
        }
    }

    /// Continue at a later position after neither input delivered anything. The
    /// interval in between is left out of the recording.
    public mutating func skip(to frame: Int64) {
        guard let cursor, frame > cursor, frame >= (latestEnd ?? cursor) else { return }
        self.cursor = frame
        latestEnd = frame
        speaker.removeAll(); mic.removeAll()
    }

    /// Read a fixed chronological block. Later overlapping data from the same
    /// input replaces earlier data, not summed twice.
    public mutating func take(_ count: Int) -> StereoBlock? {
        guard let start = cursor, count > 0 else { return nil }
        let end = start + Int64(count)
        var sl = [Float](repeating:0,count:count), sr = sl, ml = sl, mr = sl
        Self.paint(speaker, start: start, end: end, left: &sl, right: &sr)
        Self.paint(mic, start: start, end: end, left: &ml, right: &mr)
        switch layout {
        case .mixed:
            for i in 0..<count {
                sl[i] = max(-1,min(1, sl[i]*speakerGain + ml[i]*micGain))
                sr[i] = max(-1,min(1, sr[i]*speakerGain + mr[i]*micGain))
            }
        case .separate:
            for i in 0..<count {
                let playback = (sl[i] + sr[i]) / 2
                sl[i] = max(-1,min(1, (ml[i] + mr[i]) / 2))
                sr[i] = max(-1,min(1, playback))
            }
        }
        cursor = end; rendered = true
        speaker.removeAll { $0.end <= end }
        mic.removeAll { $0.end <= end }
        return StereoBlock(start:start,left:sl,right:sr)
    }

    private static func paint(_ blocks: [StereoBlock], start: Int64, end: Int64,
                              left: inout [Float], right: inout [Float]) {
        for b in blocks {
            let lo = max(start,b.start), hi = min(end,b.end)
            guard hi > lo else { continue }
            for frame in lo..<hi {
                let dst = Int(frame-start), src = Int(frame-b.start)
                left[dst] = b.left[src].isFinite ? b.left[src] : 0
                right[dst] = b.right[src].isFinite ? b.right[src] : 0
            }
        }
    }
}
