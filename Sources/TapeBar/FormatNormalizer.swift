import AVFoundation
import RecorderCore

/// Gives a whole recording one format, chosen from its first buffer, so that
/// switching devices does not split the file and compressed formats accept
/// high-sample-rate devices (audio interfaces can run at 96 kHz).
final class FormatNormalizer {
    private let compressed: Bool
    private var target: AVAudioFormat?
    private var source: AVAudioFormat?
    private var converter: AVAudioConverter?

    init(compressed: Bool) { self.compressed = compressed }

    /// Forget audio held back by the resampler, so none of it crosses a pause.
    func reset() { converter?.reset() }

    /// Returns nil if the converter needs more input before producing audio.
    func normalize(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer? {
        if target == nil {
            let rate = ExportPolicy.recordingRate(native: buffer.format.sampleRate, compressed: compressed)
            let channels = compressed ? min(2, buffer.format.channelCount) : buffer.format.channelCount
            let same = rate == buffer.format.sampleRate && channels == buffer.format.channelCount
            target = same ? buffer.format : AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)
        }
        guard let target else { throw RecorderError.message("Unsupported capture format.") }
        if buffer.format == target { return buffer }
        if source != buffer.format {
            source = buffer.format
            converter = AVAudioConverter(from: buffer.format, to: target)
            converter?.downmix = true
        }
        guard let converter,
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity:
                AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 1024) else {
            throw RecorderError.message("Could not convert the audio format.")
        }
        var supplied = false
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, input in
            input.pointee = supplied ? .noDataNow : .haveData
            defer { supplied = true }
            return supplied ? nil : buffer
        }
        if status == .error { throw failure ?? RecorderError.message("Could not convert the audio format.") }
        return output.frameLength > 0 ? output : nil
    }
}
