import Foundation

/// Places consecutive device blocks on the common output timeline without seams.
///
/// Rounding every block's own timestamp leaves one-frame holes (audible clicks)
/// whenever a device clock differs slightly from the host clock. Instead each
/// block continues exactly where the previous one ended, and its length is
/// stretched imperceptibly so that it follows the timestamps over time. Only a
/// large discrepancy (lost buffers, a restarted device) re-aligns the timeline.
public struct BlockPlacer {
    /// Discrepancy, in seconds, treated as a real discontinuity.
    public static let resyncSeconds = 0.020
    /// Share of the timing error corrected per block, and the largest stretch.
    private static let correction = 0.02
    private static let maxStretch = 0.002

    private let rate: Double
    private var position: Double?
    private var previousLeft: Float = 0
    private var previousRight: Float = 0

    public init(outputRate: Double) { rate = outputRate }

    /// `time` is the block's start in seconds on the shared timeline.
    /// `sample(frame, channel)` reads the input; channel is 0 or 1.
    public mutating func place(time: Double, frames: Int, sampleRate: Double,
                               sample: (Int, Int) -> Float) -> StereoBlock? {
        guard time.isFinite, frames > 0, sampleRate.isFinite, sampleRate > 0 else { return nil }
        let target = time * rate
        let nominal = Double(frames) * rate / sampleRate
        let begin: Double
        let length: Double
        if let position, abs(target - position) <= Self.resyncSeconds * rate {
            begin = position
            let limit = nominal * Self.maxStretch
            length = nominal + max(-limit, min(limit, (target - position) * Self.correction))
        } else {
            begin = target
            length = nominal
            previousLeft = sample(0, 0)
            previousRight = sample(0, 1)
        }
        let end = begin + length
        position = end

        let first = Int64(begin.rounded(.up))
        let count = Int(Int64(end.rounded(.up)) - first)
        var left = [Float](repeating: 0, count: max(0, count)), right = left
        let ratio = Double(frames) / length
        for i in 0..<left.count {
            // One input frame of history lets interpolation cross block edges.
            let source = (Double(first) + Double(i) - begin) * ratio
            let index = min(frames - 1, max(0, Int(source)))
            let fraction = Float(min(1, max(0, source - Double(index))))
            let l = index == 0 ? previousLeft : sample(index - 1, 0)
            let r = index == 0 ? previousRight : sample(index - 1, 1)
            left[i] = l + (sample(index, 0) - l) * fraction
            right[i] = r + (sample(index, 1) - r) * fraction
        }
        previousLeft = sample(frames - 1, 0)
        previousRight = sample(frames - 1, 1)
        return left.isEmpty ? nil : StereoBlock(start: first, left: left, right: right)
    }
}
