import Foundation
import AppKit
import AVFoundation
import RecorderCore

enum SourceKind: String, CaseIterable, Identifiable {
    case system = "System audio"
    case application = "Application"
    case microphone = "Microphone"
    case systemMic = "System audio + microphone"
    case applicationMic = "Application + microphone"
    var isMixed: Bool { self == .systemMic || self == .applicationMic }
    var usesMicrophone: Bool { self == .microphone || isMixed }
    var usesApp: Bool { self == .application || self == .applicationMic }
    var filenameSource: String {
        switch self {
        case .system: return "system"
        case .application: return "app"
        case .microphone: return "mic"
        case .systemMic: return "system-mic"
        case .applicationMic: return "app-mic"
        }
    }
    /// The {app} filename variable when no application was selected.
    func filenameApp(_ application: RunningApp?) -> String {
        if usesApp, let application { return application.name }
        return self == .microphone ? "Microphone" : "System audio"
    }
    var id: Self { self }
    var icon: String {
        switch self {
        case .system: return "speaker.wave.2"
        case .application: return "macwindow"
        case .microphone: return "mic"
        case .systemMic, .applicationMic: return "waveform"
        }
    }
}

enum Trigger: String, CaseIterable, Identifiable {
    case manual = "Manual"
    case sound = "Sound"
    case schedule = "Schedule"
    var id: Self { self }
}

enum RecordingFormat: String, CaseIterable, Identifiable {
    case wav = "WAV"
    case m4a = "M4A"
    var id: Self { self }
    var ext: String { rawValue.lowercased() }
    var description: String {
        switch self {
        case .wav: return "Lossless • 24-bit PCM"
        case .m4a: return "Compressed • AAC"
        }
    }
    func settings(for format: AVAudioFormat, bitrate: Int) -> [String: Any] {
        var settings: [String: Any] = [
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: Int(format.channelCount)
        ]
        switch self {
        case .wav:
            settings[AVFormatIDKey] = Int(kAudioFormatLinearPCM)
            settings[AVLinearPCMBitDepthKey] = 24
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = false
            settings[AVLinearPCMIsNonInterleaved] = false
        case .m4a:
            settings[AVFormatIDKey] = Int(kAudioFormatMPEG4AAC)
            let requested = bitrate * 1000
            // Omit the key if nothing is reported; Core Audio then picks a default.
            if let encoded = AVAudioFormat(settings: settings),
               let supported = AVAudioConverter(from: format, to: encoded)?.applicableEncodeBitRates,
               let rate = ExportPolicy.bitrate(requested: requested, supported: supported.map(\.intValue)) {
                settings[AVEncoderBitRateKey] = rate
            }
        }
        return settings
    }
}

struct RunningApp: Identifiable, Hashable {
    let id: pid_t
    let name: String
    let bundleID: String?
    static func all() -> [Self] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            .map { Self(id: $0.processIdentifier, name: $0.localizedName ?? "PID \($0.processIdentifier)", bundleID: $0.bundleIdentifier) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

struct RecordingConfiguration {
    let source: SourceKind
    let application: RunningApp?
    let microphoneUID: String?
    let trigger: Trigger
    let format: RecordingFormat
    let directory: URL
    let filenameTemplate: String
    let bitrate: Int
    let speakerGain: Float
    let micGain: Float
    var layout = ChannelLayout.mixed
    let threshold: Double
    let quietSeconds: Double
    let silenceAction: SilenceAction
    let durationMinutes: Int
    let scheduledDate: Date
}

enum Phase: String {
    case idle = "Ready"
    case scheduled = "Scheduled"
    case starting = "Starting…"
    case waiting = "Listening for sound"
    case recording = "Recording"
    case paused = "Paused"
    case autoPaused = "Waiting for sound"
    case stopping = "Finishing…"
}

enum RecorderError: LocalizedError {
    case message(String)
    case coreAudio(String, OSStatus)
    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        case .coreAudio(let operation, let status): return "\(operation) failed (Core Audio error \(status))."
        }
    }
}
