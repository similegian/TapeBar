import Testing
@testable import RecorderCore

struct SwitchOnMuteTests {
    /// Runs one or more equal channels through the filter in blocks, as a device delivers them.
    private func run(_ input: [Float], rate: Double = 16_000, block: Int = 320, channels: Int = 1) -> [[Float]] {
        var mute = SwitchOnMute()
        var output = [[Float]](repeating: [], count: channels)
        for start in stride(from: 0, to: input.count, by: block) {
            let part = Array(input[start..<min(input.count, start + block)])
            let buffers = (0..<channels).map { _ -> UnsafeMutableBufferPointer<Float> in
                let buffer = UnsafeMutableBufferPointer<Float>.allocate(capacity: part.count)
                _ = buffer.initialize(from: part)
                return buffer
            }
            mute.process(buffers, sampleRate: rate)
            for (index, buffer) in buffers.enumerated() { output[index] += Array(buffer); buffer.deallocate() }
        }
        return output
    }
    private func silence(_ seconds: Double, rate: Double = 16_000) -> [Float] { [Float](repeating: 0, count: Int(seconds * rate)) }
    private func sound(_ seconds: Double, _ level: Float, rate: Double = 16_000) -> [Float] { [Float](repeating: level, count: Int(seconds * rate)) }

    @Test(arguments: [(16_000.0, 320), (24_000.0, 480), (16_000.0, 7), (48_000.0, 4096)])
    func burstAfterSwitchingOnIsSilenced(rate: Double, block: Int) {
        let quiet = silence(0.35, rate: rate), burst = sound(0.06, 1, rate: rate), voice = sound(1, 0.25, rate: rate)
        let input = quiet + burst + voice
        for output in run(input, rate: rate, block: block, channels: 2) {
            #expect(output.count == input.count)
            let muted = quiet.count + Int(0.079 * rate), full = quiet.count + Int(0.101 * rate)
            #expect(output[..<muted].allSatisfy { $0 == 0 })
            #expect(output[muted..<full].allSatisfy { $0 >= 0 && $0 <= 0.25 })
            #expect(output[full...].allSatisfy { $0 == 0.25 })
        }
    }

    @Test func microphoneAlreadyInUseIsUntouched() {
        // Its first samples can be exactly zero by chance.
        let input = silence(0.01) + sound(1, 0.5)
        #expect(run(input)[0] == input)
    }

    @Test func laterSilenceIsUntouched() {
        let input = sound(0.2, 0.5) + silence(1) + sound(0.5, 0.5)
        #expect(run(input)[0] == input)
        let switched = silence(0.3) + sound(0.5, 0.5) + silence(1) + sound(0.5, 0.5)
        #expect(Array(run(switched)[0].suffix(8_000)) == sound(0.5, 0.5))
    }

    @Test func mutedMicrophoneIsUntouchedWhenItIsUnmuted() {
        let input = silence(6) + sound(0.5, 0.5)
        #expect(run(input)[0] == input)
    }
}
