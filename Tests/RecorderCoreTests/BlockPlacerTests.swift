import Foundation
import Testing
@testable import RecorderCore

struct BlockPlacerTests {
    /// Feed a steady tone through the placer and mixer as a device would.
    private func render(sampleRate: Double, ppm: Double, jitter: Double, seconds: Double = 20) -> [Float] {
        var placer = BlockPlacer(outputRate: 48_000)
        var mixer = TimelineMixer(speakerGain: 1, micGain: 1)
        var output: [Float] = []
        let actualRate = sampleRate * (1 + ppm / 1_000_000)
        var frame = 0, block = 0
        while Double(frame) / actualRate < seconds {
            // Deterministic pseudo-random timestamp jitter.
            let noise = sin(Double(block) * 12.9898) * jitter
            let first = frame
            if let placed = placer.place(time: Double(frame) / actualRate + noise, frames: 512, sampleRate: sampleRate,
                                         sample: { i, _ in Float(0.5 * sin(2 * Double.pi * 200 * Double(first + i) / sampleRate)) }) {
                mixer.insert(placed, from: .speaker)
            }
            while let cursor = mixer.cursor, let end = mixer.latestEnd, cursor + 1024 <= end - 4800,
                  let taken = mixer.take(1024) { output += taken.left }
            frame += 512; block += 1
        }
        return output
    }

    @Test(arguments: [(48_000.0, 0.0, 0.0), (48_000, -10, 0), (48_000, -50, 0), (48_000, 50, 0),
                      (48_000, 0, 0.000_02), (48_000, -50, 0.001), (44_100, -20, 0), (24_000, 30, 0.000_1), (16_000, 0, 0)])
    func consecutiveBlocksHaveNoClicks(sampleRate: Double, ppm: Double, jitter: Double) {
        let audio = render(sampleRate: sampleRate, ppm: ppm, jitter: jitter)
        #expect(audio.count > 900_000)
        // A 200 Hz tone at 0.5 moves at most 0.0131 per output frame.
        let steepest = zip(audio.dropFirst(), audio).map { abs($0 - $1) }.max() ?? 1
        #expect(steepest < 0.015, "largest step \(steepest)")
    }

    @Test func followsClockDriftInsteadOfAccumulatingIt() throws {
        var placer = BlockPlacer(outputRate: 48_000)
        let actualRate = 48_000 * (1 - 0.000_1)
        var last: StereoBlock?, time = 0.0
        // Uncorrected, 100 ppm over ten minutes would be 2,880 frames.
        for block in 0..<56_250 {
            time = Double(block) * 512 / actualRate
            last = placer.place(time: time, frames: 512, sampleRate: 48_000, sample: { _, _ in 0 })
        }
        let start = try #require(last).start
        #expect(abs(Double(start) - time * 48_000) < 10)
    }

    @Test func lostBuffersRealignTheTimeline() throws {
        var placer = BlockPlacer(outputRate: 48_000)
        let firstBlock = placer.place(time: 0, frames: 480, sampleRate: 48_000, sample: { _, _ in 1 })
        let first = try #require(firstBlock)
        let secondBlock = placer.place(time: 1, frames: 480, sampleRate: 48_000, sample: { _, _ in 1 })
        let second = try #require(secondBlock)
        #expect(first.start == 0 && first.end == 480)
        #expect(second.start == 48_000)
        #expect(second.left.allSatisfy { $0 == 1 })
    }

    @Test func rejectsInvalidBlocks() {
        var placer = BlockPlacer(outputRate: 48_000)
        #expect(placer.place(time: .nan, frames: 10, sampleRate: 48_000, sample: { _, _ in 0 }) == nil)
        #expect(placer.place(time: 0, frames: 0, sampleRate: 48_000, sample: { _, _ in 0 }) == nil)
        #expect(placer.place(time: 0, frames: 10, sampleRate: 0, sample: { _, _ in 0 }) == nil)
    }
}
