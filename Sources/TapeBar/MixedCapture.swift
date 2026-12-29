import AVFoundation
import Foundation
import RecorderCore
import Darwin

/// Timestamp-aligned playback + microphone capture. Output is 48 kHz stereo PCM.
/// Each source retains its own clock; a short reorder window handles different
/// callback sizes and scheduling latency, with silence used for missing intervals.
final class MixedCapture: CaptureSource {
    private let system: CaptureSource
    private let microphone: CaptureSource
    private let queue = DispatchQueue(label: "tapebar.mixer", qos: .userInitiated)
    private let slots = DispatchSemaphore(value: 192)
    private let overflowLock = NSLock()
    private var overflowReported = false
    private var mixer: TimelineMixer
    private var speakerPlacer = BlockPlacer(outputRate: 48_000)
    private var micPlacer = BlockPlacer(outputRate: 48_000)
    private let outputFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    private let rate = 48_000.0
    private let holdFrames: Int64 = 24_000 // 500 ms of reorder latency, not added to the saved timeline
    private let maxBacklog: Int64 = 48_000 * 5
    private var output: TimedBufferHandler?
    private var origin: TimeInterval?
    private var running = false
    private var ready = false
    private var failed = false
    private var speakerLevel = -120.0
    private var micLevel = -120.0
    private var speakerSeen = false
    private var micSeen = false
    private var speakerLastAt = Date.distantPast
    private var micLastAt = Date.distantPast
    private var lastMeter = Date.distantPast
    private var lastIngest: UInt64?
    /// Late audio, in seconds per input, that is worth telling the user about.
    private static let lossSeconds = 0.2
    private var lossReported: Set<TimelineMixer.Input> = []
    private let event: ([String: Any]) -> Void

    convenience init(application: RunningApp?, microphoneUID: String?, speakerGain: Float, micGain: Float,
                     layout: ChannelLayout, event: @escaping ([String: Any]) -> Void) {
        self.init(system: SystemCapture(application: application, event: event),
                  microphone: makeMicrophoneCapture(uid: microphoneUID, event: event),
                  speakerGain: speakerGain, micGain: micGain, layout: layout, event: event)
    }

    /// Separate inputs let the native self-test run the mixer without devices.
    init(system: CaptureSource, microphone: CaptureSource, speakerGain: Float, micGain: Float,
         layout: ChannelLayout = .mixed, event: @escaping ([String: Any]) -> Void) {
        self.system = system
        self.microphone = microphone
        mixer = TimelineMixer(speakerGain: speakerGain, micGain: micGain, layout: layout)
        self.event = event
    }

    func startTimed(handler: @escaping TimedBufferHandler) throws {
        queue.sync { output = handler; running = true }
        do {
            // Start microphone first. Permission is already granted by Driver.
            try microphone.startTimed { [weak self] b,t in self?.enqueue(b,t,from:.microphone) }
            try system.startTimed { [weak self] b,t in self?.enqueue(b,t,from:.speaker) }
            queue.sync { ready = true; drain(flush:false) }
        } catch {
            // If either source cannot start, release both and do not report a
            // successful mix. Any data buffered during startup is discarded.
            microphone.stop(); system.stop()
            queue.sync { failed = true; running = false; output = nil }
            throw error
        }
    }

    private func enqueue(_ buffer: AVAudioPCMBuffer, _ time: TimeInterval, from input: TimelineMixer.Input) {
        guard slots.wait(timeout: .now()) == .success else {
            overflowLock.lock(); let first = !overflowReported; overflowReported = true; overflowLock.unlock()
            if first {
                queue.async { self.fail("Audio mixing could not keep up; stopped to avoid losing call audio.") }
            }
            return
        }
        queue.async {
            defer { self.slots.signal() }
            // Do not accumulate one-sided data while the second device/permission is starting.
            guard self.running, self.ready, !self.failed else { return }
            self.ingest(buffer,time,from:input)
        }
    }

    private func ingest(_ buffer: AVAudioPCMBuffer, _ time: TimeInterval, from input: TimelineMixer.Input) {
        guard time.isFinite, buffer.format.sampleRate > 0, buffer.frameLength > 0 else { return }
        if origin == nil { origin = time }
        guard let origin, abs(time-origin) < 60 * 60 * 24 * 7 else {
            fail("Unexpected audio timestamp; restart recording."); return
        }
        let start = Int64(((time-origin)*rate).rounded())
        let end = Int64(((time-origin + Double(buffer.frameLength)/buffer.format.sampleRate)*rate).rounded())
        guard end > start, end-start <= maxBacklog, let data = buffer.floatChannelData else { return }
        let arrived = DispatchTime.now().uptimeNanoseconds
        let idle = lastIngest.map { Double(arrived - min(arrived, $0)) / 1e9 } ?? 0
        lastIngest = arrived
        if let latest = mixer.latestEnd, idle > 2, start-latest > 48_000 {
            // Neither input delivered anything, for example while both devices
            // were reconnecting. Keep what is there and continue. The margin
            // leaves room for the other input's first block.
            drain(flush:true)
            mixer.skip(to: start-holdFrames)
        }
        if let cursor = mixer.cursor, end-cursor > maxBacklog {
            fail("Audio timestamps jumped or a capture source stalled; restart recording."); return
        }
        // A block arriving late beyond the reorder window cannot be written to
        // already-finalized samples. Surface a failure for substantial lateness.
        if let cursor = mixer.cursor, mixer.rendered, end < cursor - 4_800 {
            fail("An audio input arrived too late to align the call. Recording stopped."); return
        }
        let channels = Int(buffer.format.channelCount), frames = Int(buffer.frameLength)
        guard channels > 0 else { return }
        let interleaved = buffer.format.isInterleaved
        func sample(_ i: Int, _ channel: Int) -> Float {
            let c = min(channel, channels-1)
            let raw = interleaved ? data[0][i*channels+c] : data[c][i]
            return raw.isFinite ? raw : 0
        }
        // Linear interpolation is sufficient for voice at the usual 44.1/48 kHz
        // device rates. Each input keeps its own seamless position.
        let placed = input == .speaker
            ? speakerPlacer.place(time: time-origin, frames: frames, sampleRate: buffer.format.sampleRate, sample: sample)
            : micPlacer.place(time: time-origin, frames: frames, sampleRate: buffer.format.sampleRate, sample: sample)
        guard let block = placed else { return }
        var sumL = 0.0, sumR = 0.0
        for i in block.left.indices {
            sumL += Double(block.left[i]*block.left[i]); sumR += Double(block.right[i]*block.right[i])
        }
        let db = max(-120,min(0,10*log10(max(1e-12, max(sumL,sumR)/Double(block.left.count)))))
        let now = Date()
        switch input {
        case .speaker:
            speakerLevel = max(speakerLevel,db); speakerLastAt = now
            if db > SignalDiagnostics.floorDB { speakerSeen = true }
        case .microphone:
            micLevel = max(micLevel,db); micLastAt = now
            if db > SignalDiagnostics.floorDB { micSeen = true }
        }
        mixer.insert(block,from:input)
        reportLoss(input)
        if ready { drain(flush:false) }
        if now.timeIntervalSince(lastMeter) >= 0.25 {
            lastMeter = now
            event(["event":"mixMeter","speakerDB":speakerLevel,"micDB":micLevel,
                   "speakerSeen":speakerSeen,"micSeen":micSeen,
                   "speakerRecent":now.timeIntervalSince(speakerLastAt)<2,
                   "micRecent":now.timeIntervalSince(micLastAt)<2])
            speakerLevel = -120; micLevel = -120
        }
    }

    /// Single late blocks are too short to hear, but they can add up.
    private func reportLoss(_ input: TimelineMixer.Input) {
        let lost = Double(input == .speaker ? mixer.lostSpeaker : mixer.lostMic) / rate
        guard lost >= Self.lossSeconds, lossReported.insert(input).inserted else { return }
        let name = input == .speaker ? "playback" : "microphone"
        event(["event":"inputChanged","message":"Some \(name) audio arrives too late and is missing from the recording."])
    }

    private func drain(flush: Bool) {
        // After a failure, what was already captured is still written on stop.
        guard running, ready, flush || !failed, let origin, let end = mixer.latestEnd else { return }
        let limit = flush ? end : end-holdFrames
        while let cursor = mixer.cursor, cursor < limit {
            let available = limit-cursor
            if !flush && available < 1024 { break }
            let n = Int(min(1024,available))
            guard let block = mixer.take(n),
                  let buffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(n)),
                  let data = buffer.floatChannelData else {
                fail("Could not allocate mixed audio buffer."); return
            }
            buffer.frameLength = AVAudioFrameCount(n)
            for i in 0..<n { data[0][i] = block.left[i]; data[1][i] = block.right[i] }
            output?(buffer, origin + Double(block.start)/rate)
        }
    }

    func flushIfStalled(done: @escaping () -> Void) {
        queue.async {
            if let last = self.lastIngest {
                let now = DispatchTime.now().uptimeNanoseconds
                if Double(now - min(now, last)) / 1e9 > 2 { self.drain(flush: true) }
            }
            done()
        }
    }

    private func fail(_ message: String) {
        guard !failed else { return }
        failed = true
        event(["event":"error","message":message])
    }

    func stop() {
        microphone.stop(); system.stop()
        queue.sync {
            if running {
                drain(flush:true)
                if ready {
                    event(["event":"mixSummary","speakerSeen":speakerSeen,"micSeen":micSeen,
                           "speakerLost":Double(mixer.lostSpeaker)/rate,"micLost":Double(mixer.lostMic)/rate])
                }
            }
            running = false; output = nil
        }
    }
    // RecordingSession owns this object and always calls stop explicitly.
}
