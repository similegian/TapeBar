import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import RecorderCore

/// Enumerate live input-capable devices without opening the microphone or
/// modifying the macOS default input. Save a device UID, never its transient ID.
struct MicrophoneDevice {
    let id: AudioDeviceID
    let uid: String
    let name: String

    var json: [String: String] { ["uid": uid, "name": name] }

    private static func property(_ selector: AudioObjectPropertySelector,
                                 scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var prop = property(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &prop, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func alive(_ id: AudioDeviceID) -> Bool {
        var prop = property(kAudioDevicePropertyDeviceIsAlive)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &prop, 0, nil, &size, &value) == noErr && value != 0
    }

    static func bluetooth(_ id: AudioDeviceID) -> Bool {
        var prop = property(kAudioDevicePropertyTransportType)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &prop, 0, nil, &size, &value) == noErr else { return false }
        return value == kAudioDeviceTransportTypeBluetooth || value == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func inputCapable(_ id: AudioDeviceID) -> Bool {
        var prop = property(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &prop, 0, nil, &size) == noErr && size >= UInt32(MemoryLayout<AudioStreamID>.size)
    }

    static func defaultID() -> AudioDeviceID? {
        var prop = property(kAudioHardwarePropertyDefaultInputDevice)
        var id: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &prop, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    static func all() throws -> [MicrophoneDevice] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var prop = property(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(system, &prop, 0, nil, &size), "Listing input devices")
        guard size >= UInt32(MemoryLayout<AudioDeviceID>.size) else { return [] }
        var ids = [AudioDeviceID](repeating: kAudioObjectUnknown, count: Int(size) / MemoryLayout<AudioDeviceID>.stride)
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &prop, 0, nil, &size, $0.baseAddress!)
        }
        try check(status, "Reading input devices")
        return ids.prefix(Int(size) / MemoryLayout<AudioDeviceID>.stride).compactMap { id -> MicrophoneDevice? in
            guard id != kAudioObjectUnknown, alive(id), inputCapable(id),
                  let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty else { return nil }
            return MicrophoneDevice(id: id, uid: uid, name: string(id, kAudioObjectPropertyName) ?? "Input device")
        }.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.uid < $1.uid : order == .orderedAscending
        }
    }

    static func check(_ status: OSStatus, _ operation: String) throws {
        guard status == noErr else { throw RecorderError.coreAudio(operation, status) }
    }
}

func makeMicrophoneCapture(uid: String?, event: @escaping ([String: Any]) -> Void) -> CaptureSource {
    if let uid { return SelectedMicrophoneCapture(uid: uid, event: event) }
    return DefaultMicrophoneCapture(event: event)
}

/// Records the macOS default input and follows it when it changes, for example
/// when a headset connects. `InputRecovery` decides when to reopen it.
///
/// AVAudioEngine is deliberately not used: it joins the default input and output
/// in one aggregate device, which keeps reconfiguring and stopping itself while a
/// Bluetooth headset (16 kHz microphone, 44.1 kHz playback) connects.
/// Everything except the audio callback runs on the main queue.
final class DefaultMicrophoneCapture: CaptureSource {
    private var input: SelectedMicrophoneCapture?
    private var device: MicrophoneDevice?
    private var seenDefault: AudioDeviceID?
    private var announcedUID: String?
    private var handler: TimedBufferHandler?
    private var monitor: Timer?
    private var recovery = InputRecovery(openedAt: 0)
    private let clockLock = NSLock()
    private var lastAudio: Double?
    private let event: ([String: Any]) -> Void

    init(event: @escaping ([String: Any]) -> Void) { self.event = event }

    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    func startTimed(handler: @escaping TimedBufferHandler) throws {
        self.handler = handler
        do { try open() }
        catch { stop(); throw error }
        announcedUID = device?.uid
        recovery = InputRecovery(openedAt: Self.now())
        monitor = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.check() }
    }

    private func open() throws {
        guard let handler else { return }
        guard let id = MicrophoneDevice.defaultID(),
              let device = try MicrophoneDevice.all().first(where: { $0.id == id }) else {
            throw RecorderError.message("No usable default microphone. Check System Settings → Sound → Input.")
        }
        let input = SelectedMicrophoneCapture(uid: device.uid, isDefault: true, event: event)
        input.onFailure = { [weak self, weak input] message in
            guard let self, let input, self.input === input else { return }
            self.event(["event": "diagnostic", "message": message])
            self.close()
            self.recovery.changed(at: Self.now())
        }
        try input.startTimed { [weak self] buffer, time in
            self?.noteAudio()
            handler(buffer, time)
        }
        self.input = input
        self.device = device
        seenDefault = id
    }

    private func close() {
        input?.stop()
        input = nil
    }

    private func check() {
        guard handler != nil else { return }
        let now = Self.now()
        let current = MicrophoneDevice.defaultID()
        let sameDevice = current != nil && current == device?.id
        // Report each change once, so that waiting for it to settle can finish.
        if current != seenDefault {
            seenDefault = current
            recovery.changed(at: now)
        }
        let usable = sameDevice && input != nil
        clockLock.lock(); let heard = lastAudio; clockLock.unlock()
        switch recovery.check(at: now, usable: usable, lastAudio: heard) {
        case .none:
            // Announce a different microphone once, and only when it works.
            if usable, let heard, now - heard < 0.5, let device, device.uid != announcedUID {
                announcedUID = device.uid
                event(["event": "inputChanged", "message": "Now recording from " + device.name + "."])
            }
        case .restart:
            event(["event": "diagnostic", "message": "Reopening microphone (same device: \(sameDevice), open: \(input != nil), last audio: \(heard.map { String(format: "%.1f s ago", now - $0) } ?? "never"))"])
            close()
            clockLock.lock(); lastAudio = nil; clockLock.unlock()
            do {
                try open()
                recovery.opened(at: Self.now())
            } catch {
                event(["event": "diagnostic", "message": "Could not reopen microphone: " + error.localizedDescription])
                recovery.opened(at: Self.now())
                recovery.changed(at: Self.now())
            }
        case .giveUp:
            stop()
            event(["event": "error", "message": "The microphone kept changing or stopped delivering audio. Recording stopped and saved. Check System Settings → Sound → Input, or choose a microphone in TapeBar."])
        }
    }

    private func noteAudio() {
        let now = Self.now()
        clockLock.lock(); lastAudio = now; clockLock.unlock()
    }

    func stop() {
        handler = nil
        monitor?.invalidate()
        monitor = nil
        close()
    }

    deinit { stop() }
}

/// A dedicated input-only HAL audio unit for one device. The HAL unit's
/// CurrentDevice is local to this capture, not the system input preference.
final class SelectedMicrophoneCapture: CaptureSource {
    private var unit: AudioUnit?
    private var format: AVAudioFormat?
    private var handler: TimedBufferHandler?
    private var running = false
    private var initialized = false
    private var monitor: Timer?
    private var reported = false
    private let frameClockLock = NSLock()
    private var lastFrameAt: UInt64 = 0
    private var firstErrorAt: UInt64?
    private var deliveryEnabled = false
    /// Set before the unit starts, then used only by the audio callback.
    private var switchOnMute: SwitchOnMute?
    private let uid: String
    private let isDefault: Bool
    private let event: ([String: Any]) -> Void
    /// Handles a lost device in place of ending the recording with an error.
    var onFailure: ((String) -> Void)?

    init(uid: String, isDefault: Bool = false, event: @escaping ([String: Any]) -> Void) {
        self.uid = uid
        self.isDefault = isDefault
        self.event = event
    }

    func startTimed(handler: @escaping TimedBufferHandler) throws {
        guard let selected = try MicrophoneDevice.all().first(where: { $0.uid == uid }) else {
            throw RecorderError.message("Selected microphone is unavailable. Reconnect it or choose another microphone in TapeBar.")
        }
        self.handler = handler
        switchOnMute = MicrophoneDevice.bluetooth(selected.id) ? SwitchOnMute() : nil
        do {
            var description = AudioComponentDescription(componentType: kAudioUnitType_Output,
                componentSubType: kAudioUnitSubType_HALOutput, componentManufacturer: kAudioUnitManufacturer_Apple,
                componentFlags: 0, componentFlagsMask: 0)
            guard let component = AudioComponentFindNext(nil, &description) else {
                throw RecorderError.message("Could not find the Core Audio input unit.")
            }
            try MicrophoneDevice.check(AudioComponentInstanceNew(component, &unit), "Creating microphone input")
            guard let unit else { throw RecorderError.message("Could not create the microphone input.") }

            // AUHAL: input on bus 1, output disabled on bus 0.
            var enabled: UInt32 = 1
            var disabled: UInt32 = 0
            let flagSize = UInt32(MemoryLayout<UInt32>.size)
            try MicrophoneDevice.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO,
                kAudioUnitScope_Input, 1, &enabled, flagSize), "Enabling microphone input")
            try MicrophoneDevice.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO,
                kAudioUnitScope_Output, 0, &disabled, flagSize), "Disabling microphone output")
            var id = selected.id
            try MicrophoneDevice.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size)), "Selecting " + selected.name)

            var hardware = AudioStreamBasicDescription()
            var formatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try MicrophoneDevice.check(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat,
                kAudioUnitScope_Input, 1, &hardware, &formatSize), "Reading microphone format")
            guard hardware.mSampleRate.isFinite, hardware.mSampleRate > 0, hardware.mChannelsPerFrame > 0,
                  // With fewer client channels AUHAL delivers the device's first
                  // ones, so interfaces with many inputs record inputs 1 and 2.
                  let pcm = AVAudioFormat(standardFormatWithSampleRate: hardware.mSampleRate, channels: min(2, hardware.mChannelsPerFrame)) else {
                throw RecorderError.message("Selected microphone does not have a usable input format.")
            }
            format = pcm
            var client = pcm.streamDescription.pointee
            try MicrophoneDevice.check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat,
                kAudioUnitScope_Output, 1, &client, formatSize), "Configuring microphone PCM")
            var callback = AURenderCallbackStruct(inputProc: { context, flags, timestamp, _, frames, _ in
                Unmanaged<SelectedMicrophoneCapture>.fromOpaque(context).takeUnretainedValue()
                    .render(flags: flags, timestamp: timestamp, frames: frames)
            }, inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
            try MicrophoneDevice.check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback,
                kAudioUnitScope_Global, 0, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)), "Installing microphone callback")

            try MicrophoneDevice.check(AudioUnitInitialize(unit), "Initializing microphone input")
            initialized = true
            guard currentDevice() == selected.id else {
                throw RecorderError.message("Could not select the requested microphone.")
            }
            try MicrophoneDevice.check(AudioOutputUnitStart(unit), "Starting " + selected.name)
            running = true
            guard currentDevice() == selected.id else {
                throw RecorderError.message("Could not verify the selected microphone. Recording was not started.")
            }
            // Do not deliver even the first buffer until the selected route
            // has been checked both before and after starting the input unit.
            frameClockLock.lock()
            deliveryEnabled = true
            lastFrameAt = DispatchTime.now().uptimeNanoseconds
            frameClockLock.unlock()
            event(["event": "microphoneDevice", "name": selected.name, "uid": selected.uid, "isDefault": isDefault])
            // Never knowingly continue a call recording without the selected mic.
            monitor = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                guard let self, self.running else { return }
                if !MicrophoneDevice.alive(selected.id) || self.currentDevice() != selected.id {
                    self.report("Selected microphone disconnected or changed. Recording stopped; reconnect it and try again.")
                } else if self.framesStalled() {
                    self.report("No recent buffers from the selected microphone. Recording stopped; check its connection.")
                }
            }
        } catch {
            stop()
            throw error
        }
    }

    private func currentDevice() -> AudioDeviceID? {
        guard let unit else { return nil }
        var id: AudioDeviceID = kAudioObjectUnknown
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, &size)
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }

    private func render(flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                        timestamp: UnsafePointer<AudioTimeStamp>, frames: UInt32) -> OSStatus {
        guard let unit, let format, let handler, frames > 0 else { return noErr }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return OSStatus(kAudioUnitErr_TooManyFramesToProcess) }
        buffer.frameLength = frames
        let status = AudioUnitRender(unit, flags, timestamp, 1, frames, buffer.mutableAudioBufferList)
        if status == noErr {
            // Before the check below, so that the filter hears all of the silence.
            if switchOnMute != nil, let data = buffer.floatChannelData {
                switchOnMute?.process((0..<Int(format.channelCount)).map {
                    UnsafeMutableBufferPointer(start: data[$0], count: Int(buffer.frameLength))
                }, sampleRate: format.sampleRate)
            }
            guard noteFrameIfEnabled() else { return noErr }
            let stamp = timestamp.pointee
            handler(buffer, packetStart(stamp.mFlags.contains(.hostTimeValid) ? stamp.mHostTime : nil, buffer: buffer))
        } else if errorsPersist() {
            // A few failed callbacks are normal while a headset changes mode.
            DispatchQueue.main.async { [weak self] in
                self?.report("Selected microphone stopped delivering audio (Core Audio error \(status)). Reconnect it or try System default.")
            }
        }
        return status
    }

    // Detect a stalled input even if playback continues to deliver valid audio.
    private func noteFrameIfEnabled() -> Bool {
        frameClockLock.lock()
        defer { frameClockLock.unlock() }
        guard deliveryEnabled else { return false }
        lastFrameAt = DispatchTime.now().uptimeNanoseconds
        firstErrorAt = nil
        return true
    }

    private func errorsPersist() -> Bool {
        frameClockLock.lock()
        defer { frameClockLock.unlock() }
        let now = DispatchTime.now().uptimeNanoseconds
        let first = firstErrorAt ?? now
        firstErrorAt = first
        return now - first > 2_000_000_000
    }

    private func framesStalled() -> Bool {
        frameClockLock.lock()
        let last = lastFrameAt
        frameClockLock.unlock()
        let now = DispatchTime.now().uptimeNanoseconds
        return now > last && now - last > 5_000_000_000
    }

    // Called on the main queue, where Driver performs the normal save/stop path.
    private func report(_ message: String) {
        guard running, !reported else { return }
        reported = true
        monitor?.invalidate()
        if let onFailure { onFailure(message) }
        else { event(["event": "error", "message": message]) }
    }

    func stop() {
        monitor?.invalidate()
        monitor = nil
        frameClockLock.lock()
        deliveryEnabled = false
        frameClockLock.unlock()
        if let unit {
            if running { AudioOutputUnitStop(unit) }
            if initialized { AudioUnitUninitialize(unit) }
            AudioComponentInstanceDispose(unit)
        }
        running = false
        initialized = false
        self.unit = nil
        format = nil
        handler = nil
    }

    deinit { stop() }
}
