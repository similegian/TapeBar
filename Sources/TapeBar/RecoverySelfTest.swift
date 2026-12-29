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
        func startTimed(handler: @escaping TimedBufferHandler) throws {
            var time = 0.0
            for buffer in buffers {
                handler(buffer, time)
                time += Double(buffer.frameLength) / buffer.format.sampleRate
            }
        }
        func stop() {}
    }

    /// Delivers blocks when the test asks, with chosen capture times.
    private final class ManualSource: CaptureSource {
        private var handler: TimedBufferHandler?
        func startTimed(handler: @escaping TimedBufferHandler) throws { self.handler = handler }
        func stop() { handler = nil }
        func send(level: Float, at time: TimeInterval) {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
            buffer.frameLength = 4_800
            for c in 0..<2 { for f in 0..<4_800 { buffer.floatChannelData![c][f] = level } }
            handler?(buffer, time)
        }
        func send(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) { handler?(buffer, time) }
    }

    /// The mixer holds audio back for half a second. Pausing must keep all audio
    /// from before the pause and none from during it.
    /// `lost` seconds go missing just before the pause, which makes the mixer place
    /// the following audio slightly early.
    private static func mixedPause(directory: URL, lost: Double = 0) throws {
        let speaker = ManualSource(), microphone = ManualSource()
        let lock = NSLock()
        var events: [String] = []
        var saved: String?
        let record: ([String: Any]) -> Void = { message in
            lock.lock(); events.append(message["event"] as? String ?? "")
            saved = message["path"] as? String ?? saved
            lock.unlock()
        }
        let config = RecordingConfiguration(source: .systemMic, application: nil, microphoneUID: nil, trigger: .manual,
            format: .wav, directory: directory, filenameTemplate: "MixedPause", bitrate: 96, speakerGain: 0.5, micGain: 0.5,
            threshold: -35, quietSeconds: 3, silenceAction: .split, durationMinutes: 0, scheduledDate: Date())
        let mixed = MixedCapture(system: speaker, microphone: microphone, speakerGain: 0.5, micGain: 0.5, event: record)
        let session = try RecordingSession(config, testSource: mixed, event: record)
        try session.start()
        // One second before the pause, one during it and one after it.
        for (second, level) in [Float(0.1), 0.8, 0.3].enumerated() {
            if second > 0 { session.setPaused(second == 1, at: 100 + Double(second) + lost) }
            for block in 0..<10 {
                let time = 100 + Double(second) + Double(block) / 10 + (second > 0 ? lost : 0)
                speaker.send(level: level, at: time)
                microphone.send(level: level, at: time)
                usleep(5_000)
            }
        }
        session.stop()
        try require(events.filter { $0 == "saved" }.count == 1 && !events.contains("error") && !events.contains("warning"),
                    "pausing a mixed recording failed: \(events)")
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: saved ?? ""), commonFormat: .pcmFormatFloat32, interleaved: false)
        let tolerance = lost > 0 ? 1_920 : 4
        try require(abs(Int(file.length) - 94_080) <= tolerance, "paused mixed recording has \(file.length) frames instead of 94080")
        let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: audio)
        let samples = audio.floatChannelData![0]
        var early = 0, late = 0, leaked = 0
        for f in 0..<Int(audio.frameLength) {
            if abs(samples[f] - 0.1) < 0.01 { early += 1 }
            else if abs(samples[f] - 0.3) < 0.01 { late += 1 }
            else { leaked += 1 }
        }
        try require(leaked == 0, "\(leaked) frames captured during a pause were recorded")
        try require(abs(early - 47_040) <= tolerance && abs(late - 47_040) <= tolerance, "audio around a pause was lost: \(early), \(late)")
    }

    /// A tenth of a second of a tone that continues seamlessly in the next block.
    private static func sine(_ hertz: Double) -> AVAudioPCMBuffer {
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800)!
        buffer.frameLength = 4_800
        for c in 0..<2 {
            for f in 0..<4_800 { buffer.floatChannelData![c][f] = Float(0.4 * sin(2 * .pi * hertz * Double(f) / 48_000)) }
        }
        return buffer
    }

    /// Amplitude of one tone in one second from the middle of a channel.
    private static func amplitude(_ hertz: Double, in audio: AVAudioPCMBuffer, channel: Int) -> Double {
        let start = Int(audio.frameLength) / 2 - 24_000
        var a = 0.0, b = 0.0
        for f in 0..<48_000 {
            let sample = Double(audio.floatChannelData![channel][start + f]), angle = 2 * .pi * hertz * Double(f) / 48_000
            a += sample * cos(angle); b += sample * sin(angle)
        }
        return 2 * (a * a + b * b).squareRoot() / 48_000
    }

    /// The microphone must be only on the left and playback only on the right,
    /// both in the saved file and in one recovered after a crash.
    private static func separateSides(directory: URL, format kind: RecordingFormat, bitrate: Int, recovered: Bool) throws {
        let speaker = ManualSource(), microphone = ManualSource()
        let lock = NSLock()
        var problems: [String] = []
        var saved: String?
        let record: ([String: Any]) -> Void = { message in
            lock.lock()
            if let name = message["event"] as? String, ["error", "warning"].contains(name) { problems.append(name) }
            saved = message["path"] as? String ?? saved
            lock.unlock()
        }
        let config = RecordingConfiguration(source: .systemMic, application: nil, microphoneUID: nil, trigger: .manual,
            format: kind, directory: directory, filenameTemplate: "Separate", bitrate: bitrate, speakerGain: 0.5, micGain: 0.5,
            layout: .separate, threshold: -35, quietSeconds: 3, silenceAction: .split, durationMinutes: 0, scheduledDate: Date())
        let mixed = MixedCapture(system: speaker, microphone: microphone, speakerGain: 0.5, micGain: 0.5, layout: .separate, event: record)
        let voice = sine(1_000), playback = sine(440)
        func send() {
            for block in 0..<30 {
                speaker.send(playback, at: 100 + Double(block) / 10)
                microphone.send(voice, at: 100 + Double(block) / 10)
                usleep(2_000)
            }
        }
        if recovered {
            // Only the journal is involved in a crash, so leave one behind.
            var journal: RecordingJournal? = try RecordingJournal.create(directory: directory, base: "SeparateRecovered",
                                                                         format: kind, bitrate: bitrate, input: format, layout: .separate)
            let id = String(journal!.folder.lastPathComponent.dropFirst(RecordingJournal.prefix.count))
            var failure: Error?
            try mixed.startTimed { buffer, _ in
                do { try journal?.write(buffer, event: { _ in }) } catch { failure = error }
            }
            send()
            mixed.stop()
            if let failure { throw failure }
            try journal?.seal(event: { _ in })
            journal = nil
            let result = try RecordingJournal.recover(directory: directory, id: id, asWAV: false)
            try require(result.layout == .separate, "recovery forgot that the sides are separate")
            saved = result.path
        } else {
            let session = try RecordingSession(config, testSource: mixed, event: record)
            try session.start()
            send()
            // The layout must be on disk while recording, for recovery after a crash.
            var stored: String?
            for _ in 0..<100 where stored == nil {
                usleep(20_000)
                let folders = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                stored = folders.filter { $0.lastPathComponent.hasPrefix(RecordingJournal.prefix) }.lazy
                    .compactMap { try? Data(contentsOf: $0.appendingPathComponent("manifest.json")) }
                    .compactMap { try? JSONDecoder().decode(JournalManifest.self, from: $0) }
                    .first { $0.base == "Separate" }?.layout
            }
            session.stop()
            try require(stored == "separate", "a live recording does not store its channel layout")
        }
        let label = kind.rawValue + (kind == .m4a ? " \(bitrate) kbps" : "") + (recovered ? ", recovered" : "")
        try require(problems.isEmpty && saved?.hasSuffix("." + kind.ext) == true, "separate sides failed (\(label)): \(problems)")
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: saved ?? ""), commonFormat: .pcmFormatFloat32, interleaved: false)
        try require(file.processingFormat.channelCount == 2 && file.length >= 140_000, "separate sides are incomplete (\(label))")
        let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: audio)
        let mic = amplitude(1_000, in: audio, channel: 0), micLeak = amplitude(1_000, in: audio, channel: 1)
        let play = amplitude(440, in: audio, channel: 1), playLeak = amplitude(440, in: audio, channel: 0)
        try require(abs(mic - 0.4) < 0.02 && abs(play - 0.4) < 0.02, "separate sides have levels \(mic), \(play) (\(label))")
        let leak = 20 * log10(max(micLeak, playLeak, 1e-9) / 0.4)
        print("Separate sides, \(label): \(Int(leak.rounded())) dB crosstalk")
        try require(leak < -50, "the sides leak into each other at \(leak) dB (\(label))")
    }

    /// A recording can start before the application plays anything. Its audio must
    /// then join at the right moment, without disturbing the microphone.
    private static func latePlayback(directory: URL) throws {
        let speaker = ManualSource(), microphone = ManualSource()
        let lock = NSLock()
        var problems: [String] = []
        var saved: String?
        let record: ([String: Any]) -> Void = { message in
            lock.lock()
            if let name = message["event"] as? String, ["error", "warning"].contains(name) { problems.append(name) }
            saved = message["path"] as? String ?? saved
            lock.unlock()
        }
        let config = RecordingConfiguration(source: .systemMic, application: nil, microphoneUID: nil, trigger: .manual,
            format: .wav, directory: directory, filenameTemplate: "LatePlayback", bitrate: 96, speakerGain: 0.5, micGain: 0.5,
            layout: .separate, threshold: -35, quietSeconds: 3, silenceAction: .split, durationMinutes: 0, scheduledDate: Date())
        let mixed = MixedCapture(system: speaker, microphone: microphone, speakerGain: 0.5, micGain: 0.5, layout: .separate, event: record)
        let session = try RecordingSession(config, testSource: mixed, event: record)
        try session.start()
        for block in 0..<80 {
            let time = 100 + Double(block) / 10
            microphone.send(level: 0.1, at: time)
            if block >= 60 { speaker.send(level: 0.3, at: time) }
            usleep(2_000)
        }
        session.stop()
        try require(problems.isEmpty, "playback that starts late failed: \(problems)")
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: saved ?? ""), commonFormat: .pcmFormatFloat32, interleaved: false)
        try require(abs(file.length - 384_000) <= 4, "a recording with late playback has \(file.length) frames instead of 384000")
        let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: audio)
        let left = audio.floatChannelData![0], right = audio.floatChannelData![1]
        let frames = Int(audio.frameLength)
        let start = (0..<frames).first { abs(right[$0]) > 0.01 } ?? frames
        try require(abs(start - 288_000) <= 4, "late playback starts at frame \(start) instead of 288000")
        try require((4..<frames - 4).allSatisfy { abs(left[$0] - 0.1) < 0.01 }, "late playback disturbed the microphone")
    }

    /// If the devices stop delivering just before a pause, everything captured
    /// must still be sealed, and recording must continue after resuming.
    private static func stalledPause(directory: URL) throws {
        let speaker = ManualSource(), microphone = ManualSource()
        let lock = NSLock()
        var problems: [String] = []
        var saved: String?
        let record: ([String: Any]) -> Void = { message in
            lock.lock()
            if let name = message["event"] as? String, ["error", "warning"].contains(name) { problems.append(name) }
            saved = message["path"] as? String ?? saved
            lock.unlock()
        }
        let config = RecordingConfiguration(source: .systemMic, application: nil, microphoneUID: nil, trigger: .manual,
            format: .wav, directory: directory, filenameTemplate: "StalledPause", bitrate: 96, speakerGain: 0.5, micGain: 0.5,
            threshold: -35, quietSeconds: 3, silenceAction: .split, durationMinutes: 0, scheduledDate: Date())
        let mixed = MixedCapture(system: speaker, microphone: microphone, speakerGain: 0.5, micGain: 0.5, event: record)
        let session = try RecordingSession(config, testSource: mixed, event: record)
        func send(from start: Double) {
            for block in 0..<10 {
                speaker.send(level: 0.1, at: start + Double(block) / 10)
                microphone.send(level: 0.1, at: start + Double(block) / 10)
                usleep(5_000)
            }
        }
        let fm = FileManager.default
        let before = Set(try fm.contentsOfDirectory(atPath: directory.path))
        try session.start()
        send(from: 100)
        // Late enough that the pause margin does not reach the captured audio.
        session.setPaused(true, at: 101.1)
        usleep(3_500_000)
        let journals = try fm.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(RecordingJournal.prefix) && !before.contains($0) }
        try require(journals.count == 1, "expected one live journal during a stalled pause")
        let folder = directory.appendingPathComponent(journals[0])
        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "wav" }
        try require(!files.isEmpty && !files.contains { $0.lastPathComponent == "unsealed.wav" },
                    "a stalled pause left audio unsealed")
        let frames = try files.reduce(Int64(0)) { try $0 + AVAudioFile(forReading: $1).length }
        try require(abs(frames - 48_000) <= 4, "a stalled pause sealed \(frames) frames instead of 48000")
        session.setPaused(false, at: 110)
        send(from: 110)
        session.stop()
        try require(problems.isEmpty, "resuming after a stall failed: \(problems)")
        let length = try AVAudioFile(forReading: URL(fileURLWithPath: saved ?? "")).length
        try require(abs(length - 95_040) <= 4, "recording has \(length) frames after a stalled pause instead of 95040")
    }

    /// Without room for a WAV, nothing is written and the checkpoints are kept.
    private static func fullDisk(directory: URL) throws {
        let fm = FileManager.default
        let journal = try RecordingJournal.create(directory: directory, base: "FullDisk", format: .m4a, bitrate: 96, input: format)
        try writeSeconds(2, value: 0.1, to: journal)
        try journal.seal(event: { _ in })
        let actual = journal.freeSpace
        journal.freeSpace = { _ in 1_000_000 }
        var message = ""
        do { _ = try journal.export(asWAV: true) } catch { message = error.localizedDescription }
        try require(message.contains("Not enough disk space"), "a WAV export started on a full disk")
        let names = try fm.contentsOfDirectory(atPath: journal.folder.path)
        try require(names.contains("segment-00000001.wav") && !names.contains { $0.hasPrefix("export-") },
                    "a full disk lost checkpoints or left a partial export")
        journal.freeSpace = actual
        let saved = try journal.export(asWAV: true)
        try require(saved.path.hasSuffix(".wav"), "export failed after freeing space")
    }

    /// A recording that cannot save its metadata leaves no folder behind.
    /// A file size limit of zero makes the write fail, as on a full disk.
    private static func failedStart(directory: URL) throws {
        let fm = FileManager.default
        let folder = directory.appendingPathComponent("FailedStart")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        var limit = rlimit()
        try require(getrlimit(RLIMIT_FSIZE, &limit) == 0, "could not read the file size limit")
        let handler = signal(SIGXFSZ, SIG_IGN)
        var none = rlimit(rlim_cur: 0, rlim_max: limit.rlim_max)
        try require(setrlimit(RLIMIT_FSIZE, &none) == 0, "could not set the file size limit")
        var message = ""
        do { _ = try RecordingJournal.create(directory: folder, base: "FailedStart", format: .m4a, bitrate: 96, input: format) }
        catch { message = error.localizedDescription }
        let restored = setrlimit(RLIMIT_FSIZE, &limit) == 0
        signal(SIGXFSZ, handler)
        try require(restored, "could not restore the file size limit")
        try require(!message.isEmpty && !message.contains("recovery lock"), "saving metadata did not fail as expected: \(message)")
        let left = try fm.contentsOfDirectory(atPath: folder.path)
        try require(left.isEmpty, "a recording that never started left \(left) behind")
    }

    /// Stopping after the file is saved but before its journal is removed must not
    /// lead to a second copy. If that file is gone, the audio is exported again.
    private static func interruptedPublication(directory: URL) throws {
        let fm = FileManager.default
        for (kind, removed) in [(RecordingFormat.m4a, false), (.wav, false), (.m4a, true)] {
            let folder = directory.appendingPathComponent("Published-\(kind.ext)-\(removed)")
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            var journal: RecordingJournal? = try RecordingJournal.create(directory: folder, base: "Published", format: kind, bitrate: 96, input: format)
            let id = String(journal!.folder.lastPathComponent.dropFirst(RecordingJournal.prefix.count))
            try writeSeconds(2, value: 0.1, to: journal!)
            try journal!.seal(event: { _ in })
            journal!.afterPublish = { throw RecorderError.message("interrupted") }
            var interrupted = false
            do { _ = try journal!.export() } catch { interrupted = error.localizedDescription == "interrupted" }
            journal = nil
            let file = folder.appendingPathComponent("Published." + kind.ext)
            try require(interrupted && fm.fileExists(atPath: file.path), "the interruption did not happen after saving")
            try require(try RecordingJournal.list(directory: folder).count == 1, "the interrupted journal is not listed")
            if removed { // Another file with the same name is not this recording.
                try fm.removeItem(at: file)
                try Data("other".utf8).write(to: file)
            }
            let result = try RecordingJournal.recover(directory: folder, id: id, asWAV: false)
            let expected = removed ? "Published-001." + kind.ext : file.lastPathComponent
            try require(URL(fileURLWithPath: result.path).lastPathComponent == expected && result.warning == nil,
                        "recovery after saving returned \(result.path)")
            let names = try fm.contentsOfDirectory(atPath: folder.path)
            try require(names.count == (removed ? 2 : 1), "recovery after saving left \(names)")
        }
    }

    /// Blocks that arrive just behind the written audio cannot be used. The user
    /// must be told once, and the total reported at the end.
    private static func lateBlocks() throws {
        for lag in [3, 6] {
            let speaker = ManualSource(), microphone = ManualSource()
            let lock = NSLock()
            var notices: [String] = [], errors = 0
            var lost = (speaker: -1.0, mic: -1.0)
            let mixed = MixedCapture(system: speaker, microphone: microphone, speakerGain: 0.5, micGain: 0.5) { message in
                lock.lock(); defer { lock.unlock() }
                switch message["event"] as? String {
                case "inputChanged": notices.append(message["message"] as? String ?? "")
                case "error": errors += 1
                case "mixSummary": lost = (message["speakerLost"] as? Double ?? -1, message["micLost"] as? Double ?? -1)
                default: break
                }
            }
            try mixed.startTimed { _, _ in }
            for block in 0..<20 {
                speaker.send(level: 0.1, at: 100 + Double(block) / 10)
                if block >= lag { microphone.send(level: 0.1, at: 100 + Double(block - lag) / 10) }
                usleep(2_000)
            }
            mixed.stop()
            try require(errors == 0 && lost.speaker == 0, "late microphone blocks: \(errors) errors, \(lost)")
            if lag == 3 { try require(notices.isEmpty && lost.mic == 0, "audio within the reorder window counted as lost: \(lost)") }
            else { try require(notices.count == 1 && notices[0].contains("microphone") && lost.mic > 1, "lost audio was not reported: \(notices), \(lost)") }
        }
    }

    /// Damaged metadata must not be reported as a recording without audio.
    private static func unreadable(directory: URL) throws {
        let fm = FileManager.default
        let id = UUID().uuidString
        let folder = directory.appendingPathComponent(RecordingJournal.prefix + id)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data("damaged".utf8).write(to: folder.appendingPathComponent("manifest.json"))
        try Data("x".utf8).write(to: folder.appendingPathComponent("segment-00000001.wav"))
        let item = try RecordingJournal.list(directory: directory).first { $0["id"] as? String == id }
        try require(item?["unreadable"] as? Bool == true, "a damaged recording was not reported as unreadable")
        try fm.removeItem(at: folder)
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
        // Like every recording made before 0.7.1, this one does not say.
        try require(result.layout == nil, "recovery invented a channel layout")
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

        try unreadable(directory: directory)
        try failedStart(directory: directory)
        try interruptedPublication(directory: directory)
        try lateBlocks()
        try formatChange(directory: directory)
        try mixedPause(directory: directory)
        try mixedPause(directory: directory, lost: 0.01)
        try mixedPause(directory: directory, lost: 0.019)
        try separateSides(directory: directory, format: .wav, bitrate: 96, recovered: false)
        for bitrate in [64, 96] {
            try separateSides(directory: directory, format: .m4a, bitrate: bitrate, recovered: false)
        }
        try separateSides(directory: directory, format: .m4a, bitrate: 96, recovered: true)
        try latePlayback(directory: directory)
        try fullDisk(directory: directory)
        try stalledPause(directory: directory)
        print("PASS: crash recovery, journal lock, checkpoint seam, collision protection, tail retention, normal formats, headset rates, unreadable metadata, failed starts, interrupted publication, late blocks, mid-recording format changes, mixed pause boundaries, separate sides, late playback, stalled pauses and a full disk.")
    }
}
