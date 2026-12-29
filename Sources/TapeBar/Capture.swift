import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import Darwin
import RecorderCore

/// A buffer and the host time, in seconds, at which its first frame was captured.
typealias TimedBufferHandler = (AVAudioPCMBuffer, TimeInterval) -> Void

func hostNow() -> TimeInterval { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }

func packetStart(_ hostTime: UInt64?, buffer: AVAudioPCMBuffer) -> TimeInterval {
    if let hostTime, hostTime > 0 { return AVAudioTime.seconds(forHostTime: hostTime) }
    // Fallback only if the audio driver does not provide a host timestamp.
    return hostNow() - Double(buffer.frameLength) / buffer.format.sampleRate
}

protocol CaptureSource: AnyObject {
    func startTimed(handler: @escaping TimedBufferHandler) throws
    func stop()
    /// Deliver audio still held back if no more is arriving, then call `done`.
    func flushIfStalled(done: @escaping () -> Void)
}
extension CaptureSource {
    func flushIfStalled(done: @escaping () -> Void) { done() }
}

private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                               mElement: kAudioObjectPropertyElementMain)
}

private func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw RecorderError.coreAudio(operation, status) }
}

private func processObjects() throws -> [AudioObjectID] {
    let system = AudioObjectID(kAudioObjectSystemObject)
    var property = address(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size), "Reading audio process list")
    guard size > 0 else { return [] }
    var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
    let status = objects.withUnsafeMutableBytes {
        AudioObjectGetPropertyData(system, &property, 0, nil, &size, $0.baseAddress!)
    }
    try check(status, "Reading audio processes")
    return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
}

private func pid(of object: AudioObjectID) -> pid_t? {
    var result: pid_t = 0
    var size = UInt32(MemoryLayout<pid_t>.size)
    var property = address(kAudioProcessPropertyPID)
    return AudioObjectGetPropertyData(object, &property, 0, nil, &size, &result) == noErr ? result : nil
}

private func bundleID(of object: AudioObjectID) -> String? {
    var result: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    var property = address(kAudioProcessPropertyBundleID)
    guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &result) == noErr,
          let result else { return nil }
    return result.takeRetainedValue() as String
}

/// The app that macOS holds responsible for a process. Safari plays audio from a
/// shared WebKit process whose bundle identifier does not mention Safari. The
/// lookup is not public API, so it is optional: without it, only bundle
/// identifiers are matched.
private let responsiblePID: ((pid_t) -> pid_t)? = {
    typealias Lookup = @convention(c) (pid_t) -> pid_t
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
    return unsafeBitCast(symbol, to: Lookup.self)
}()

private func audioObjects(of app: RunningApp, in objects: [AudioObjectID]) -> [AudioObjectID] {
    // Another regular app can have a bundle identifier that starts with this
    // one's (Chrome and Chrome Canary), so ownership is decided first.
    let others = RunningApp.all().filter { $0.id != app.id }.map { ProcessOwnership.App(id: $0.id, bundleID: $0.bundleID) }
    let selected = ProcessOwnership.App(id: app.id, bundleID: app.bundleID)
    let running = isRunning(app)
    return objects.filter { object in
        let process = pid(of: object)
        return ProcessOwnership.belongs(process: process, owner: process.flatMap { responsiblePID?($0) },
                                        bundleID: bundleID(of: object), to: selected, isRunning: running, others: others)
    }
}

private func isRunning(_ app: RunningApp) -> Bool { kill(app.id, 0) == 0 || errno != ESRCH }

private func readTapFormat(_ tap: AudioObjectID) throws -> AVAudioFormat {
    var property = address(kAudioTapPropertyFormat)
    var asbd = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    try check(AudioObjectGetPropertyData(tap, &property, 0, nil, &size, &asbd), "Reading tap format")
    guard let format = AVAudioFormat(streamDescription: &asbd),
          format.commonFormat == .pcmFormatFloat32, format.channelCount > 0,
          format.sampleRate > 0, asbd.mBytesPerFrame > 0 else {
        throw RecorderError.message("Unsupported system audio stream format.")
    }
    return format
}

/// Copies a callback-owned buffer before returning to the audio subsystem.
private func copyPCM(_ source: UnsafePointer<AudioBufferList>, format: AVAudioFormat,
                     frames: AVAudioFrameCount) -> AVAudioPCMBuffer? {
    guard frames > 0, let result = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
    result.frameLength = frames
    let incoming = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source))
    let outgoing = UnsafeMutableAudioBufferListPointer(result.mutableAudioBufferList)
    guard incoming.count == outgoing.count else { return nil }
    for index in incoming.indices {
        guard incoming[index].mNumberChannels == outgoing[index].mNumberChannels,
              incoming[index].mDataByteSize >= outgoing[index].mDataByteSize,
              let src = incoming[index].mData, let dst = outgoing[index].mData else { return nil }
        memcpy(dst, src, Int(outgoing[index].mDataByteSize))
    }
    return result
}

/// Captures system or application playback with a Core Audio tap.
///
/// As a precaution, the tap is rebuilt when the default output device changes, so
/// that capture never depends on a device that has gone or changed format. This
/// costs about 0.1 s of playback. Note that macOS itself pauses media players
/// when a headset disconnects, which looks the same as lost playback.
///
/// An application that has not played anything may have no audio process yet.
/// Capture then waits for one, so a recording can start before a call does.
final class SystemCapture: CaptureSource {
    private static let settleSeconds = 0.5
    private static let retrySeconds = 2.0
    private static let stallSeconds = 5.0
    private static let maxRetrySeconds = 30.0

    private var tap: AudioObjectID = kAudioObjectUnknown
    private var aggregate: AudioObjectID = kAudioObjectUnknown
    private var proc: AudioDeviceIOProcID?
    private var started = false
    private let application: RunningApp?
    private let event: ([String: Any]) -> Void
    // Used only on callbackQueue once capture is running.
    private var format: AVAudioFormat?
    private var listeners: [(AudioObjectID, AudioObjectPropertySelector, DispatchQueue, AudioObjectPropertyListenerBlock)] = []
    private let callbackQueue = DispatchQueue(label: "tapebar.hal-callback", qos: .userInitiated)
    // Used only on the main queue.
    private var tapped: Set<AudioObjectID> = []
    private var tapDescription: CATapDescription?
    private var handler: TimedBufferHandler?
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var pendingReopen: DispatchWorkItem?
    private var reportedLoss = false
    private var waiting = false
    private var announcedWaiting = false
    private var monitor: Timer?
    private var openedAt = 0.0
    private var stallDelay = SystemCapture.stallSeconds
    private let clockLock = NSLock()
    private var lastAudio = 0.0

    init(application: RunningApp?, event: @escaping ([String: Any]) -> Void) {
        self.application = application
        self.event = event
    }

    func startTimed(handler: @escaping TimedBufferHandler) throws {
        try open(handler)
        self.handler = handler
        var property = address(kAudioHardwarePropertyDefaultOutputDevice)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.reopen(after: Self.settleSeconds) }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, .main, listener) == noErr {
            outputListener = listener
        }
        monitor = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.checkForStall() }
    }

    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private func noteAudio() {
        let now = Self.now()
        clockLock.lock(); lastAudio = now; clockLock.unlock()
    }

    /// A running tap delivers buffers even during silence, so none at all means
    /// that it has stalled. Retry ever less often, and report it only once.
    private func checkForStall() {
        guard handler != nil else { return }
        if endIfApplicationQuit() { return }
        guard pendingReopen == nil else { return }
        if waiting { attachIfReady(); return }
        // Another copy can open without any change to the audio processes.
        reconcile()
        guard pendingReopen == nil else { return }
        clockLock.lock(); let heard = lastAudio; clockLock.unlock()
        if heard > openedAt {
            if Self.now() - heard < 1 { recovered() }
            if Self.now() - heard <= Self.stallSeconds { return }
        } else if Self.now() - openedAt <= stallDelay { return }
        if heard <= openedAt {
            reportLoss()
            stallDelay = min(Self.maxRetrySeconds, stallDelay * 2)
        }
        event(["event": "diagnostic", "message": "Playback capture stopped delivering audio; reconnecting."])
        reopen(after: 0)
    }

    /// A copy opened later is a different application to macOS and is not recorded,
    /// so playback ends here for this recording. A microphone continues.
    private func endIfApplicationQuit() -> Bool {
        guard let app = application, !isRunning(app) else { return false }
        stop()
        if announcedWaiting {
            announcedWaiting = false
            event(["event": "playbackWaiting", "waiting": false])
        }
        event(["event": "inputChanged", "message": "\(app.name) has quit, so its audio is no longer recorded. If you open it again, start a new recording."])
        return true
    }

    /// Called when the list of audio processes changes, and every second in case
    /// a change was missed.
    private func attachIfReady() {
        guard waiting, handler != nil, pendingReopen == nil, let app = application,
              let objects = try? processObjects(), !audioObjects(of: app, in: objects).isEmpty else { return }
        reopen(after: 0)
    }

    private func recovered() {
        stallDelay = Self.stallSeconds
        guard reportedLoss else { return }
        reportedLoss = false
        event(["event": "inputChanged", "message": "Playback is being recorded again."])
    }

    private func reportLoss() {
        guard !reportedLoss else { return }
        reportedLoss = true
        event(["event": "inputChanged", "message": "Playback is not being recorded. TapeBar keeps trying; check the source and output device."])
    }

    /// Changes usually arrive in bursts; only the last one starts a reopen.
    private func reopen(after delay: Double) {
        guard handler != nil else { return }
        pendingReopen?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let handler = self.handler else { return }
            self.pendingReopen = nil
            if self.endIfApplicationQuit() { return }
            self.close()
            do {
                try self.open(handler)
                if !self.waiting { self.event(["event": "diagnostic", "message": "Playback capture connected."]) }
                else if !self.announcedWaiting { self.reportLoss() }
            } catch {
                self.event(["event": "diagnostic", "message": "Could not reconnect playback capture: " + error.localizedDescription])
                self.reportLoss()
                self.reopen(after: Self.retrySeconds)
            }
        }
        pendingReopen = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func stop() {
        handler = nil
        monitor?.invalidate()
        monitor = nil
        pendingReopen?.cancel()
        pendingReopen = nil
        if let outputListener {
            var property = address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, .main, outputListener)
        }
        outputListener = nil
        close()
    }

    private func open(_ handler: @escaping TimedBufferHandler) throws {
        waiting = false
        do {
            let objects = try processObjects()
            let description: CATapDescription
            if let app = application {
                let selected = audioObjects(of: app, in: objects)
                if selected.isEmpty {
                    wait()
                    return
                }
                description = CATapDescription(stereoMixdownOfProcesses: selected)
                tapped = Set(selected)
            } else {
                let ownPID = ProcessInfo.processInfo.processIdentifier
                description = CATapDescription(stereoGlobalTapButExcludeProcesses: objects.filter { pid(of: $0) == ownPID })
            }
            description.name = "TapeBar"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try check(AudioHardwareCreateProcessTap(description, &tap), "Creating system audio tap")

            format = try readTapFormat(tap)

            // The private aggregate contains only the audio tap; it is not an output device.
            let config: [String: Any] = [
                kAudioAggregateDeviceNameKey: "TapeBar Capture",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapListKey: [[
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]],
                kAudioAggregateDeviceTapAutoStartKey: false
            ]
            try check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &aggregate), "Creating private audio device")
            try check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, callbackQueue) {
                [weak self] _, input, inputTime, _, _ in
                guard let format = self?.format else { return }
                let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                guard let first = buffers.first else { return }
                let frames = first.mDataByteSize / format.streamDescription.pointee.mBytesPerFrame
                if let copy = copyPCM(input, format: format, frames: frames) {
                    let time = inputTime.pointee
                    let host = time.mFlags.contains(.hostTimeValid) ? time.mHostTime : nil
                    self?.noteAudio()
                    handler(copy, packetStart(host, buffer:copy))
                }
            }, "Installing audio callback")
            guard let proc else { throw RecorderError.message("Core Audio did not create an audio callback.") }
            try check(AudioDeviceStart(aggregate, proc), "Starting system audio capture")
            started = true
            openedAt = Self.now()
            tapDescription = description
            observeChanges()
            if announcedWaiting {
                announcedWaiting = false
                event(["event": "playbackWaiting", "waiting": false])
            }
        } catch {
            close()
            throw error
        }
    }

    private func wait() {
        waiting = true
        listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) { [weak self] in
            DispatchQueue.main.async { self?.attachIfReady() }
        }
        // If it was playing before, this is a loss rather than a late start.
        clockLock.lock(); let heard = lastAudio; clockLock.unlock()
        guard heard == 0, !announcedWaiting else { return }
        announcedWaiting = true
        event(["event": "playbackWaiting", "waiting": true])
    }

    private func observeChanges() {
        let tap = self.tap
        // The output device can change the tap's sample rate during capture.
        listen(tap, kAudioTapPropertyFormat) { [weak self] in
            if let updated = try? readTapFormat(tap) { self?.format = updated }
        }
        guard application != nil else { return }
        // Browsers can start or replace their audio process during capture.
        listen(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList) { [weak self] in
            DispatchQueue.main.async { self?.reconcile() }
        }
    }

    /// Record the processes that belong to the application now, and no others.
    private func reconcile() {
        guard handler != nil, !waiting, pendingReopen == nil, let app = application, let description = tapDescription,
              let objects = try? processObjects() else { return }
        switch ProcessOwnership.change(captured: tapped, present: Set(objects), eligible: Set(audioObjects(of: app, in: objects))) {
        case .none: return
        case .update(let eligible):
            description.processes = Array(eligible)
            var property = address(kAudioTapPropertyDescription)
            var value = Unmanaged.passUnretained(description)
            let status = AudioObjectSetPropertyData(tap, &property, 0, nil,
                UInt32(MemoryLayout<Unmanaged<CATapDescription>>.size), &value)
            if status == noErr { tapped = eligible; return }
            event(["event": "diagnostic", "message": "Could not update playback capture (Core Audio error \(status)); reconnecting."])
        case .release:
            event(["event": "diagnostic", "message": "It is no longer clear which application is playing; playback capture released."])
        }
        // Closes the tap at once. Without an eligible process, it then waits for one.
        close()
        reopen(after: 0)
    }

    private func listen(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ action: @escaping () -> Void) {
        var property = address(selector)
        let block: AudioObjectPropertyListenerBlock = { _, _ in action() }
        if AudioObjectAddPropertyListenerBlock(object, &property, callbackQueue, block) == noErr {
            listeners.append((object, selector, callbackQueue, block))
        }
    }

    private func close() {
        for (object, selector, queue, block) in listeners {
            var property = address(selector)
            AudioObjectRemovePropertyListenerBlock(object, &property, queue, block)
        }
        listeners = []
        if let proc {
            if started { AudioDeviceStop(aggregate, proc) }
            AudioDeviceDestroyIOProcID(aggregate, proc)
            self.proc = nil
        }
        started = false
        if aggregate != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregate)
            aggregate = kAudioObjectUnknown
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = kAudioObjectUnknown
        }
        // Let a callback that is already running finish before any reopen.
        callbackQueue.sync { format = nil }
        tapped = []
        tapDescription = nil
    }

    deinit { stop() }
}
