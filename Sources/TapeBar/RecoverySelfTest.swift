import AVFoundation
import Foundation
import Darwin

/// Opt-in native integration test. Uses synthetic PCM values only, with no
/// microphone, system capture, permissions, or access to real recordings.
enum RecoverySelfTest {
    private static let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!

    private static func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw RecorderError.message("Recovery self-test: " + message) }
    }

    private static func writeSeconds(_ count: Int, value: Float, to journal: RecordingJournal) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000),
              let samples = buffer.floatChannelData else {
            throw RecorderError.message("Test buffer allocation failed.")
        }
        buffer.frameLength = 48_000
        for c in 0..<2 {
            for f in 0..<48_000 { samples[c][f] = value }
        }
        for _ in 0..<count { try journal.write(buffer, event: { _ in }) }
    }

    private static func tone(_ format: AVAudioFormat, seconds: Double) -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(format.sampleRate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for c in 0..<Int(format.channelCount) {
            for f in 0..<Int(frames) { buffer.floatChannelData![c][f] = 0.2 * sin(Float(f) * 0.1) }
        }
        return buffer
    }

    private final class SyntheticSource: CaptureSource {
        let buffers: [AVAudioPCMBuffer]
        init(_ buffers: [AVAudioPCMBuffer]) { self.buffers = buffers }
        func start(handler: @escaping BufferHandler) throws { buffers.forEach(handler) }
        func stop() {}
    }

    /// Switching devices mid-recording changes the sample rate and channels. It
    /// must stay one file of full length, audible throughout, without an error.
    private static func formatChange(directory: URL) throws {
        let headset = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        let speakers = AVAudioFormat(standardFormatWithSampleRate: 96_000, channels: 2)!
        let source = SyntheticSource([tone(speakers, seconds: 1), tone(headset, seconds: 1), tone(format, seconds: 1)])
        let config = RecordingConfiguration(source: .microphone, application: nil, microphoneUID: nil, trigger: .manual,
            format: .m4a, directory: directory, filenameTemplate: "Switch_{app}", bitrate: 96, speakerGain: 0.5, micGain: 0.5,
            threshold: -35, quietSeconds: 3, silenceAction: .split, durationMinutes: 0, scheduledDate: Date())
        let lock = NSLock()
        var events: [String] = []
        var saved: String?
        let session = try RecordingSession(config, testSource: source) { message in
            lock.lock(); events.append(message["event"] as? String ?? "")
            saved = message["path"] as? String ?? saved
            lock.unlock()
        }
        try session.start()
        session.stop()
        try require(events.filter { $0 == "saved" }.count == 1 && !events.contains("error") && !events.contains("warning"),
                    "a format change lost audio: \(events)")
        let url = URL(fileURLWithPath: saved ?? "")
        try require(url.lastPathComponent == "Switch_Microphone.m4a", "unexpected name " + url.lastPathComponent)
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        try require(rate == 48_000 && abs(Double(file.length) / rate - 3) < 0.1, "wrong length after format changes")
        for second in 0..<3 {
            let part = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_800)!
            file.framePosition = AVAudioFramePosition((Double(second) + 0.5) * rate)
            try file.read(into: part, frameCount: 4_800)
            for c in 0..<Int(part.format.channelCount) {
                let peak = (0..<Int(part.frameLength)).map { abs(part.floatChannelData![c][$0]) }.max() ?? 0
                try require(peak > 0.1 && peak < 0.4, "second \(second) has level \(peak) after a format change")
            }
        }
    }

    /// Simulate a hard crash: six committed checkpoints plus a seven-second
    /// unsealed tail. _exit deliberately bypasses Swift object destruction.
    static func interrupt(directory: URL) throws {
        let existing = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        try require(existing.isEmpty, "use a new empty test directory")
        let journal = try RecordingJournal.create(directory: directory, base: "RecoveryTest", format: .wav, bitrate: 96, input: format)
        try writeSeconds(30, value: 0.125, to: journal)
        try writeSeconds(30, value: -0.125, to: journal)
        try writeSeconds(7, value: 0.25, to: journal)
        try require(journal.checkpointSeconds == 60, "expected six sealed 10-second checkpoints")
        let listed = try RecordingJournal.list(directory: directory)
        try require(listed.isEmpty, "live journal must not be recoverable")
        Darwin._exit(86)
    }

    static func verify(directory: URL) throws {
        let fm = FileManager.default
        let items = try RecordingJournal.list(directory: directory)
        try require(items.count == 1, "expected one interrupted journal")
        guard let id = items[0]["id"] as? String, let count = items[0]["checkpoints"] as? Int else {
            throw RecorderError.message("Missing recovery metadata.")
        }
        try require(count == 6, "expected six recoverable checkpoints")
        // A collision must not overwrite an earlier recording.
        let occupied = directory.appendingPathComponent("RecoveryTest.wav")
        let marker = Data("existing file".utf8)
        try marker.write(to: occupied, options: .withoutOverwriting)
        let result = try RecordingJournal.recover(directory: directory, id: id, asWAV: false)
        let original = try Data(contentsOf: occupied)
        try require(original == marker, "existing recording was overwritten")
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: result.path), commonFormat: .pcmFormatFloat32, interleaved: false)
        try require(file.length == 60 * 48_000, "recovered WAV length was not exactly 60 seconds")
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2),
              let data = buffer.floatChannelData else { throw RecorderError.message("Test read allocation failed.") }
        file.framePosition = 30 * 48_000 - 1
        try file.read(into: buffer, frameCount: 2)
        try require(buffer.frameLength == 2 && abs(data[0][0] - 0.125) < 0.001 && abs(data[0][1] + 0.125) < 0.001,
                    "checkpoint seam contains missing or reordered samples")
        let remaining = try RecordingJournal.list(directory: directory)
        try require(remaining.isEmpty, "successful recovery left a pending journal")
        let names = try fm.contentsOfDirectory(atPath: directory.path)
        try require(names.contains(where: { $0.hasPrefix(".tapebar-unsealed-") }), "unsealed tail was not retained")

        // Normal stop must consolidate a partial segment too. Exercise each
        // export path using the same journal implementation as live recording.
        let formats: [RecordingFormat] = [.wav, .m4a]
        for kind in formats {
            let journal = try RecordingJournal.create(directory: directory, base: "Normal-" + kind.ext, format: kind, bitrate: 96, input: format)
            try writeSeconds(2, value: 0.1, to: journal)
            try journal.seal(event: { _ in })
            let exported = try journal.export()
            let url = URL(fileURLWithPath: exported.path)
            try require(url.pathExtension == kind.ext, "unexpected fallback in " + kind.ext + " export")
            let test = try AVAudioFile(forReading: url)
            let duration = Double(test.length) / test.fileFormat.sampleRate
            try require(abs(duration - 2) < 0.15, "incorrect duration for " + kind.ext)
        }

        // Bluetooth headset microphones run at rates where the AAC encoder
        // rejects ordinary bitrates. These must still export as M4A.
        for (rate, bitrate) in [(8_000.0, 64), (16_000, 96), (16_000, 192), (24_000, 96), (24_000, 128)] {
            let input = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let journal = try RecordingJournal.create(directory: directory, base: "Headset", format: .m4a, bitrate: bitrate, input: input)
            try journal.write(tone(input, seconds: 2), event: { _ in })
            try journal.seal(event: { _ in })
            let exported = try journal.export()
            try require(exported.path.hasSuffix(".m4a") && exported.warning == nil, "M4A failed at \(Int(rate)) Hz, bitrate \(bitrate)")
        }

        // A recording that is in use must not be discardable.
        let live = try RecordingJournal.create(directory: directory, base: "Live", format: .wav, bitrate: 96, input: format)
        let liveID = String(live.folder.lastPathComponent.dropFirst(RecordingJournal.prefix.count))
        var refused = false
        do { try RecordingJournal.discard(directory: directory, id: liveID) } catch { refused = true }
        try require(refused && fm.fileExists(atPath: live.folder.path), "a live recording could be discarded")

        // Leftovers of a saved recording are removed; anything else is not.
        let leftover = directory.appendingPathComponent(".tapebar-completed-" + UUID().uuidString)
        let foreign = directory.appendingPathComponent(".tapebar-completed-notes")
        for folder in [leftover, foreign] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("x".utf8).write(to: folder.appendingPathComponent("segment-00000001.wav"))
        }
        _ = try RecordingJournal.list(directory: directory)
        try require(!fm.fileExists(atPath: leftover.path), "leftover checkpoints were not removed")
        try require(fm.fileExists(atPath: foreign.path), "an unrelated folder was removed")

        try formatChange(directory: directory)
        print("PASS: crash recovery, journal lock, checkpoint seam, collision protection, tail retention, normal formats, headset rates and mid-recording format changes.")
    }
}
