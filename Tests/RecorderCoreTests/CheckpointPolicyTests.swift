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
        #expect(CheckpointPolicy.diskStatus(free: reserve + 600 * mb, staged: staged) == .ok)
        #expect(CheckpointPolicy.diskStatus(free: reserve + 400 * mb, staged: staged) == .warning)
        #expect(CheckpointPolicy.diskStatus(free: reserve + 128 * mb, staged: staged) == .stop)
        #expect(CheckpointPolicy.diskStatus(free: 64 * mb, staged: 0) == .stop)
    }
}
