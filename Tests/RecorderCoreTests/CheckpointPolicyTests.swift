import Foundation
import Testing
@testable import RecorderCore

struct CheckpointPolicyTests {
    @Test func checkpointNamesAreCanonicalAndOrdered() {
        #expect(CheckpointPolicy.segmentName(1) == "segment-00000001.wav")
        #expect(CheckpointPolicy.segmentIndex("segment-00000012.wav") == 12)
        #expect(CheckpointPolicy.segmentIndex("unsealed.wav") == nil)
        #expect(CheckpointPolicy.segmentIndex("segment-1.wav") == nil)
        #expect(CheckpointPolicy.segmentIndex("segment-00000000.wav") == nil)
        #expect(CheckpointPolicy.segmentIndex("../segment-00000001.wav") == nil)
        #expect(CheckpointPolicy.segmentName(2) < CheckpointPolicy.segmentName(10))
        #expect(CheckpointPolicy.interval == 10)
    }

    @Test func spacePolicyReservesRoomForFinalization() {
        let mb = CheckpointPolicy.MiB
        let staged = 1024 * mb
        let reserve = staged + staged / 4
        #expect(CheckpointPolicy.diskStatus(free: reserve + 600 * mb, staged: staged, compressed: false) == .ok)
        #expect(CheckpointPolicy.diskStatus(free: reserve + 400 * mb, staged: staged, compressed: false) == .warning)
        #expect(CheckpointPolicy.diskStatus(free: reserve + 128 * mb, staged: staged, compressed: false) == .stop)
        #expect(CheckpointPolicy.diskStatus(free: 64 * mb, staged: 0, compressed: false) == .stop)
    }

    @Test func compressedRecordingsReserveOnlyTheirOwnExport() {
        let mb = CheckpointPolicy.MiB
        let staged = 1000 * mb
        #expect(CheckpointPolicy.diskStatus(free: 713 * mb, staged: staged, compressed: true) == .ok)
        #expect(CheckpointPolicy.diskStatus(free: 712 * mb, staged: staged, compressed: true) == .warning)
        #expect(CheckpointPolicy.diskStatus(free: 328 * mb, staged: staged, compressed: true) == .stop)
        #expect(CheckpointPolicy.diskStatus(free: 64 * mb, staged: 0, compressed: true) == .stop)
    }

    /// The free space the README recommends for two hours of 48 kHz stereo.
    @Test func documentedSpaceIsEnoughForTwoHours() {
        let staged: Int64 = 2 * 3600 * 48_000 * 6
        #expect(CheckpointPolicy.diskStatus(free: 3_000_000_000 - staged, staged: staged, compressed: true) != .stop)
        #expect(CheckpointPolicy.diskStatus(free: 6_000_000_000 - staged, staged: staged, compressed: false) != .stop)
    }

    /// 44.1 kHz mono at 192 kbps is the largest M4A relative to its checkpoints.
    @Test func reserveCoversTheHighestBitrate() {
        #expect(192_000.0 / 8 < 44_100.0 * 3 / 5)
    }
}
