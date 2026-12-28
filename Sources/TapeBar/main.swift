import AppKit
import AVFoundation
import Foundation
import RecorderCore
import Darwin

private let outputLock = NSLock()
private func emit(_ message: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.sortedKeys]),
          let line = String(data: data, encoding: .utf8) else { return }
    outputLock.lock()
    defer { outputLock.unlock() }
    print(line)
    fflush(stdout)
}

private func configuration(_ args: [String]) throws -> RecordingConfiguration {
    guard args.count.isMultiple(of: 2) else { throw RecorderError.message("Expected key/value options.") }
    let allowed: Set<String> = ["--source", "--pid", "--format", "--mode", "--directory", "--threshold", "--quiet", "--silence", "--duration", "--prefix", "--template", "--bitrate", "--speaker-gain", "--mic-gain", "--layout", "--microphone-uid"]
    var values: [String: String] = [:]
    for i in stride(from: 0, to: args.count, by: 2) {
        guard allowed.contains(args[i]), values[args[i]] == nil else { throw RecorderError.message("Unknown or duplicate option: \(args[i])") }
        values[args[i]] = args[i + 1]
    }
    let source: SourceKind
    switch values["--source"] ?? "system" {
    case "system": source = .system
    case "mic": source = .microphone
    case "app": source = .application
    case "system-mic": source = .systemMic
    case "app-mic": source = .applicationMic
    default: throw RecorderError.message("Unknown source. Use system, mic, app, system-mic or app-mic.")
    }
    var application: RunningApp?
    if source.usesApp {
        guard let string = values["--pid"], let pid = pid_t(string),
              let app = RunningApp.all().first(where: { $0.id == pid }) else {
            throw RecorderError.message("The chosen application is no longer running.")
        }
        application = app
    }
    guard let format = RecordingFormat(rawValue: (values["--format"] ?? "M4A").uppercased()),
          let trigger = Trigger(rawValue: (values["--mode"] ?? "manual").capitalized),
          let threshold = Double(values["--threshold"] ?? "-35"), threshold.isFinite, (-80 ... -5).contains(threshold),
          let quiet = Double(values["--quiet"] ?? "3"), quiet.isFinite, (0.5 ... 120).contains(quiet),
          let duration = Int(values["--duration"] ?? "0"), (0 ... 1440).contains(duration),
          let bitrate = Int(values["--bitrate"] ?? "96"), [64,96,128,192].contains(bitrate),
          let speakerGain = Float(values["--speaker-gain"] ?? "0.5"), speakerGain.isFinite, (0...1).contains(speakerGain),
          let micGain = Float(values["--mic-gain"] ?? "0.5"), micGain.isFinite, (0...1).contains(micGain) else {
        throw RecorderError.message("Invalid format, trigger, threshold, silence duration or time limit.")
    }
    let action: SilenceAction
    switch values["--silence"] ?? "split" {
    case "split": action = .split
    case "pause": action = .pause
    default: throw RecorderError.message("Silence action must be split or pause.")
    }
    guard let layout = ChannelLayout(rawValue: values["--layout"] ?? "mixed"), layout == .mixed || source.isMixed else {
        throw RecorderError.message("Layout must be mixed or separate. Separate needs playback and a microphone.")
    }
    guard let directory = values["--directory"], !directory.isEmpty else { throw RecorderError.message("Select an output directory.") }
    let resolved = (directory as NSString).expandingTildeInPath
    guard resolved.hasPrefix("/") else { throw RecorderError.message("Output directory must be an absolute path.") }
    let template: String
    if let supplied = values["--template"] {
        guard values["--prefix"] == nil, let valid = RecordingTemplate.validated(supplied) else {
            throw RecorderError.message("Invalid filename template. Check the supported variables and avoid path separators.")
        }
        template = valid
    } else {
        guard let prefix = RecordingFilename.validatedPrefix(values["--prefix"] ?? RecordingFilename.defaultPrefix) else {
            throw RecorderError.message("Invalid filename prefix.")
        }
        template = RecordingTemplate.fromPrefix(prefix)
    }
    let microphoneUID = values["--microphone-uid"]
    if let microphoneUID, (!source.usesMicrophone || microphoneUID.isEmpty || microphoneUID.utf8.count > 4096) {
        throw RecorderError.message("Invalid microphone selection.")
    }
    return RecordingConfiguration(source: source, application: application, microphoneUID: microphoneUID, trigger: trigger, format: format,
        directory: URL(fileURLWithPath: resolved, isDirectory: true), filenameTemplate: template, bitrate: bitrate, speakerGain: speakerGain, micGain: micGain, layout: layout, threshold: threshold, quietSeconds: quiet,
        silenceAction: action, durationMinutes: duration, scheduledDate: Date())
}

private final class Driver {
    let config: RecordingConfiguration
    var session: RecordingSession?
    var startedAt: Date?
    var timer: Timer?
    var sigterm: DispatchSourceSignal?
    var sigint: DispatchSourceSignal?
    var ending = false

    init(_ config: RecordingConfiguration) { self.config = config }

    func run() {
        // Stop on pipe EOF (including Hammerspoon reload/quit), explicit commands, or TERM.
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sigterm?.setEventHandler { [weak self] in self?.finish() }
        sigint?.setEventHandler { [weak self] in self?.finish() }
        sigterm?.resume()
        sigint?.resume()
        DispatchQueue.global(qos: .utility).async {
            while let line = readLine() {
                let command = line.trimmingCharacters(in: .whitespacesAndNewlines)
                DispatchQueue.main.async {
                    switch command {
                    case "stop": self.finish()
                    case "pause": self.session?.setPaused(true)
                    case "resume": self.session?.setPaused(false)
                    default: break
                    }
                }
            }
            DispatchQueue.main.async { self.finish() }
        }
        emit(["event": "state", "state": Phase.starting.rawValue])
        if config.source.usesMicrophone {
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                DispatchQueue.main.async {
                    if granted { self.startCapture() }
                    else { self.finish(error: "Microphone access denied. Allow it in System Settings → Privacy & Security → Microphone.") }
                }
            }
        } else {
            DispatchQueue.main.async { self.startCapture() }
        }
        RunLoop.main.run()
    }

    func startCapture() {
        guard !ending else { return }
        do {
            let session = try RecordingSession(config) { [weak self] message in
                emit(message)
                if message["event"] as? String == "error" {
                    DispatchQueue.main.async { self?.finish(failed: true) }
                }
            }
            self.session = session
            try session.start()
            startedAt = Date()
            if config.durationMinutes > 0 {
                timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                    guard let self, let start = self.startedAt else { return }
                    if Date().timeIntervalSince(start) >= Double(self.config.durationMinutes * 60) { self.finish() }
                }
            }
        } catch { finish(error: error.localizedDescription) }
    }

    func finish(error: String? = nil, failed: Bool = false) {
        guard !ending else { return }
        ending = true
        timer?.invalidate()
        emit(["event":"state","state":Phase.stopping.rawValue])
        session?.stop()
        session = nil
        if let error { emit(["event": "error", "message": error]) }
        emit(["event": "state", "state": Phase.idle.rawValue])
        exit(error != nil || failed ? 1 : 0)
    }
}

// If Hammerspoon quits or crashes, writing an event to its closed pipe must not
// kill the helper before the recording is sealed and exported.
signal(SIGPIPE, SIG_IGN)

// Recovery is entirely local and does not start audio capture or ask for permissions.
let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.count == 2 && (arguments[0] == "--test-recovery-interrupt" || arguments[0] == "--test-recovery-verify") {
    do {
        let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
        if arguments[0] == "--test-recovery-interrupt" { try RecoverySelfTest.interrupt(directory: directory) }
        else { try RecoverySelfTest.verify(directory: directory) }
        exit(0)
    } catch {
        fputs(error.localizedDescription + "\n", stderr)
        exit(1)
    }
}
if ["--list-recoveries", "--recover", "--discard"].contains(arguments.first) {
    do {
        let listing = arguments.first == "--list-recoveries"
        let discarding = arguments.first == "--discard"
        guard (listing ? arguments.count == 2 : discarding ? arguments.count == 3 : (arguments.count == 3 || (arguments.count == 4 && arguments[3] == "--wav"))) else {
            throw RecorderError.message("Invalid recovery command.")
        }
        let path = (arguments[1] as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { throw RecorderError.message("Invalid recovery directory.") }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        if listing {
            emit(["recoveries": try RecordingJournal.list(directory: directory)])
        } else if discarding {
            try RecordingJournal.discard(directory: directory, id: arguments[2])
            emit(["discarded": arguments[2]])
        } else {
            let result = try RecordingJournal.recover(directory: directory, id: arguments[2], asWAV: arguments.count == 4)
            var message: [String: Any] = ["path": result.path]
            if let warning = result.warning { message["warning"] = warning }
            if let layout = result.layout { message["layout"] = layout.rawValue }
            emit(message)
        }
    } catch { emit(["error": error.localizedDescription]) }
    // The controller parses the structured result, including an error field.
    exit(0)
}

if CommandLine.arguments == [CommandLine.arguments[0], "--list-microphones"] {
    do {
        let devices = try MicrophoneDevice.all()
        let defaultID = MicrophoneDevice.defaultID()
        let defaultUID: Any = devices.first(where: { $0.id == defaultID }).map { $0.uid as Any } ?? NSNull()
        emit(["devices": devices.map { $0.json }, "defaultUID": defaultUID])
        exit(0)
    } catch {
        emit(["error": error.localizedDescription])
        exit(1)
    }
}
if arguments == ["--version"] {
    // Read the copy embedded in the executable, not the bundle's file, so that
    // the scripts can tell when the two differ.
    let info = Bundle.main.executableURL.flatMap { CFBundleCopyInfoDictionaryForURL($0 as CFURL) } as? [String: Any]
    print("TapeBar helper \(info?["CFBundleShortVersionString"] as? String ?? "unknown")")
    exit(0)
}
do {
    let config = try configuration(Array(CommandLine.arguments.dropFirst()))
    let driver = Driver(config)
    driver.run()
} catch {
    emit(["event": "error", "message": error.localizedDescription])
    exit(1)
}
