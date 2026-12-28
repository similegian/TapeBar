import AVFoundation
import Foundation
import RecorderCore

/// Capture callbacks only copy and enqueue; all disk use happens on a serial worker.
final class RecordingSession {
    private let configuration: RecordingConfiguration
    private let event: ([String: Any]) -> Void
    private let queue = DispatchQueue(label: "tapebar.writer", qos: .userInitiated)
    // About 10 seconds of 512-frame blocks, so that a slow disk flush does not
    // end a recording.
    private let slots = DispatchSemaphore(value: 1024)
    private let overflowLock = NSLock()
    private var overflowReported = false
    private let source: CaptureSource
    private var gate: SilenceGate
    private let normalizer: FormatNormalizer
    private var preRoll: [AVAudioPCMBuffer] = []
    private var preRollSeconds = 0.0
    private var journal: RecordingJournal?
    private let finalizer = DispatchQueue(label: "tapebar.finalizer", qos: .utility)
    private var fileCounter = 0
    // Diagnostics only. Do not change the recording gate threshold.
    private var diagnostics = SignalDiagnostics()
    private var totalSeconds = 0.0
    private var state: Phase
    // Set as soon as the user pauses, ahead of audio still waiting in the queue.
    private let pauseLock = NSLock()
    private var pauses = PauseTimeline()
    private var writingPaused = false
    private var lastMeter = Date.distantPast
    private var closed = false

    /// `testSource` lets the native self-test run a session without audio devices.
    init(_ configuration: RecordingConfiguration, testSource: CaptureSource? = nil, event: @escaping ([String: Any]) -> Void) throws {
        self.configuration = configuration
        self.event = event
        gate = SilenceGate(threshold: configuration.threshold, holdSeconds: configuration.quietSeconds,
                           action: configuration.silenceAction)
        normalizer = FormatNormalizer(compressed: configuration.format != .wav)
        state = configuration.trigger == .sound ? .waiting : .recording
        if let testSource {
            source = testSource
        } else if configuration.source.isMixed {
            source = MixedCapture(application: configuration.source.usesApp ? configuration.application : nil,
                                  microphoneUID: configuration.microphoneUID, speakerGain: configuration.speakerGain, micGain: configuration.micGain,
                                  layout: configuration.layout, event:event)
        } else if configuration.source == .microphone {
            source = makeMicrophoneCapture(uid: configuration.microphoneUID, event: event)
        } else {
            source = SystemCapture(application: configuration.source.usesApp ? configuration.application : nil, event: event)
        }
    }

    func start() throws {
        try FileManager.default.createDirectory(at: configuration.directory, withIntermediateDirectories: true)
        try source.startTimed { [weak self] buffer, time in self?.enqueue(buffer, time) }
        queue.async { self.publishState() }
    }

    private func enqueue(_ buffer: AVAudioPCMBuffer, _ time: TimeInterval) {
        guard slots.wait(timeout: .now()) == .success else {
            overflowLock.lock()
            let first = !overflowReported
            overflowReported = true
            overflowLock.unlock()
            if first {
                queue.async { self.fail(RecorderError.message("Audio writer could not keep up. Recording stopped to avoid silently dropping samples.")) }
            }
            return
        }
        queue.async {
            defer { self.slots.signal() }
            guard !self.closed else { return }
            do {
                self.pauseLock.lock(); let pauses = self.pauses; self.pauseLock.unlock()
                for run in pauses.runs(start: time, frames: Int(buffer.frameLength), sampleRate: buffer.format.sampleRate) {
                    if run.recorded == self.writingPaused {
                        // Crossing a pause boundary. All audio from before a pause
                        // has been written by now, so it can be sealed.
                        self.writingPaused = !run.recorded
                        self.normalizer.reset()
                        if self.writingPaused { try self.journal?.seal(event: self.event) }
                    }
                    let part = try self.slice(buffer, run)
                    if let normalized = try self.normalizer.normalize(part) {
                        try self.consume(normalized, recorded: run.recorded)
                    }
                }
            }
            catch { self.fail(error) }
        }
    }

    private func publishState() { event(["event": "state", "state": state.rawValue]) }

    /// Audio captured before `time` is still written, however late it arrives.
    func setPaused(_ paused: Bool, at time: TimeInterval = hostNow()) {
        guard configuration.trigger != .sound else { return }
        // The mixer places blocks to within this margin, so pause just before and
        // resume just after it rather than let any audio from the pause through.
        let margin = configuration.source.isMixed ? BlockPlacer.resyncSeconds : 0
        pauseLock.lock(); pauses.set(paused: paused, at: paused ? time - margin : time + margin); pauseLock.unlock()
        queue.async {
            let next: Phase = paused ? .paused : .recording
            guard !self.closed, self.state != next else { return }
            self.state = next; self.publishState()
            if paused { self.queue.asyncAfter(deadline: .now() + 3) { [weak self] in self?.sealStalledPause() } }
        }
    }

    /// A pause is normally sealed by the first audio captured after it. If the
    /// device stopped delivering, none arrives, so seal what there is.
    private func sealStalledPause() {
        guard !closed, state == .paused, !writingPaused else { return }
        source.flushIfStalled { [weak self] in
            guard let self else { return }
            self.queue.async {
                guard !self.closed, self.state == .paused else { return }
                do { try self.journal?.seal(event: self.event) }
                catch { self.fail(error) }
            }
        }
    }

    private func slice(_ buffer: AVAudioPCMBuffer, _ run: PauseTimeline.Run) throws -> AVAudioPCMBuffer {
        if run.count == Int(buffer.frameLength) { return buffer }
        guard let part = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(run.count)),
              let from = buffer.floatChannelData, let to = part.floatChannelData else {
            throw RecorderError.message("Could not split audio at a pause.")
        }
        part.frameLength = AVAudioFrameCount(run.count)
        let channels = Int(buffer.format.channelCount)
        if buffer.format.isInterleaved {
            to[0].update(from: from[0] + run.offset * channels, count: run.count * channels)
        } else {
            for c in 0..<channels { to[c].update(from: from[c] + run.offset, count: run.count) }
        }
        return part
    }

    private func level(_ buffer: AVAudioPCMBuffer) -> Double {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return -120 }
        let count = Int(buffer.format.channelCount)
        let frames = Int(buffer.frameLength)
        var maxSquare = 0.0
        for ch in 0..<count {
            var sum = 0.0
            for f in 0..<frames {
                let sample = Double(buffer.format.isInterleaved ? data[0][f * count + ch] : data[ch][f])
                if sample.isFinite { sum += sample * sample }
            }
            maxSquare = max(maxSquare, sum / Double(frames))
        }
        return max(-120, min(0, 10 * log10(max(maxSquare, 1e-12))))
    }

    private func seconds(_ buffer: AVAudioPCMBuffer) -> Double {
        Double(buffer.frameLength) / buffer.format.sampleRate
    }

    private func storePreRoll(_ buffer: AVAudioPCMBuffer) {
        preRoll.append(buffer)
        preRollSeconds += seconds(buffer)
        while preRollSeconds > 0.75, !preRoll.isEmpty {
            preRollSeconds -= seconds(preRoll.removeFirst())
        }
    }

    private func flushPreRoll() throws {
        for buffer in preRoll { try write(buffer) }
        preRoll.removeAll(keepingCapacity: true)
        preRollSeconds = 0
    }

    private func consume(_ buffer: AVAudioPCMBuffer, recorded: Bool) throws {
        let db = level(buffer)
        diagnostics.observeCapture(db)
        if configuration.trigger == .sound {
            switch gate.advance(db: db, seconds: seconds(buffer)) {
            case .buffer:
                storePreRoll(buffer)
            case .start, .resume:
                state = .recording
                publishState()
                try flushPreRoll()
                try write(buffer, levelDB: db)
            case .write:
                try write(buffer, levelDB: db)
            case .split:
                try write(buffer, levelDB: db)
                try closeFile()
                state = .waiting
                publishState()
            case .pause:
                try write(buffer, levelDB: db)
                try journal?.seal(event: event)
                state = .autoPaused
                publishState()
            }
        } else if recorded {
            try write(buffer, levelDB: db)
        }

        let now = Date()
        if now.timeIntervalSince(lastMeter) >= 0.2 {
            lastMeter = now
            let recentDB = diagnostics.consumeWindowLevel()
            event(["event": "meter", "db": recentDB, "seconds": totalSeconds, "signalSeen": diagnostics.signalSeen])
        }
    }

    private func openFile(_ format: AVAudioFormat) throws {
        guard format.commonFormat == .pcmFormatFloat32, format.sampleRate > 0 else {
            throw RecorderError.message("Unsupported capture format.")
        }
        if configuration.format != .wav,
           format.sampleRate > 48_000 || format.channelCount > 2 {
            throw RecorderError.message("Compressed recording requires mono or stereo at 48 kHz or below. Choose WAV instead.")
        }
        fileCounter += 1
        guard let base = RecordingTemplate.render(configuration.filenameTemplate, date:Date(),
            source:configuration.source.filenameSource, app:configuration.source.filenameApp(configuration.application),
            mode:configuration.trigger.rawValue.lowercased(), counter:fileCounter,
            id:String(UUID().uuidString.prefix(8)), format:configuration.format.ext) else {
            throw RecorderError.message("Filename template produced an empty or invalid filename.")
        }
        journal = try RecordingJournal.create(directory: configuration.directory, base: base,
                                              format: configuration.format, bitrate: configuration.bitrate, input: format,
                                              layout: configuration.source.isMixed ? configuration.layout : nil)
        diagnostics.beginFile()
        event(["event": "fileOpened"])
    }

    private func write(_ buffer: AVAudioPCMBuffer, levelDB: Double? = nil) throws {
        if let current = journal {
            if current.isFull(adding: buffer) {
                try closeFile()
                event(["event":"inputChanged", "message":"WAV size limit reached; recording continues in a new file."])
            }
        }
        if journal == nil { try openFile(buffer.format) }
        guard let journal else { throw RecorderError.message("Could not open audio recovery journal.") }
        try journal.write(buffer, event: event)
        diagnostics.observeWritten(levelDB ?? level(buffer))
        totalSeconds += seconds(buffer)
    }

    private func closeFile() throws {
        guard let journal else { return }
        // If sealing fails, detach the journal but leave every checkpoint and
        // the unsealed tail on disk. Never export over a failed checkpoint.
        self.journal = nil
        let hasSignal = diagnostics.fileHasSignal
        defer { diagnostics.beginFile() }
        do { try journal.seal(event: event) }
        catch {
            event(["event":"warning", "message":"Could not seal latest audio. Earlier checkpoints were kept for recovery."])
            throw error
        }
        if journal.checkpointSeconds > 0 {
            finalizer.async {
                self.event(["event":"encoding"])
                do {
                    let result = try journal.export()
                    if let warning = result.warning { self.event(["event":"warning","message":warning]) }
                    self.event(["event":"saved","path":result.path,"hasSignal":hasSignal])
                } catch {
                    self.event(["event":"warning","message":"Could not finalize recording: " + error.localizedDescription + " Checkpoints retained. Use Recover interrupted recording in TapeBar."])
                }
            }
        } else {
            journal.removeEmpty()
        }
    }

    private func fail(_ error: Error) {
        guard !closed else { return }
        closed = true
        do { try closeFile() }
        catch { event(["event":"warning","message":"Audio checkpoints retained: " + error.localizedDescription]) }
        event(["event": "error", "message": error.localizedDescription])
    }

    func stop() {
        source.stop()
        queue.sync {
            closed = true
            do { try closeFile() }
            catch { event(["event":"error","message":error.localizedDescription]) }
            preRoll.removeAll()
        }
        // Wait for all final exports, including earlier sound-triggered splits.
        finalizer.sync {}
    }
}
