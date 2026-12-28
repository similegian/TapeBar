import Testing
@testable import RecorderCore

struct ExportPolicyTests {
    @Test func choosesBitrateTheEncoderSupports() {
        let headset = [12_000, 16_000, 24_000, 32_000, 48_000]
        #expect(ExportPolicy.bitrate(requested: 96_000, supported: headset) == 48_000)
        #expect(ExportPolicy.bitrate(requested: 32_000, supported: headset) == 32_000)
        #expect(ExportPolicy.bitrate(requested: 8_000, supported: headset) == 12_000)
        #expect(ExportPolicy.bitrate(requested: 96_000, supported: []) == nil)
    }

    @Test func choosesOneRatePerRecording() {
        #expect(ExportPolicy.recordingRate(native: 44_100, compressed: true) == 44_100)
        #expect(ExportPolicy.recordingRate(native: 96_000, compressed: true) == 48_000)
        #expect(ExportPolicy.recordingRate(native: 96_000, compressed: false) == 96_000)
        #expect(ExportPolicy.recordingRate(native: 16_000, compressed: false) == 48_000)
        #expect(ExportPolicy.recordingRate(native: 16_000, compressed: true) == 48_000)
    }

    @Test func startsNewFileBeforeWavLimit() {
        let limit = ExportPolicy.maxWavBytes
        #expect(limit < 4_000_000_000)
        #expect(!ExportPolicy.needsNewFile(stagedBytes: limit - 100, adding: 100))
        #expect(ExportPolicy.needsNewFile(stagedBytes: limit - 100, adding: 101))
        #expect(!ExportPolicy.needsNewFile(stagedBytes: 0, adding: limit + 1))
    }
}
