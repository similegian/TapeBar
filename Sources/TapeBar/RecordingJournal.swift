import AVFoundation
import Foundation
import Darwin
import RecorderCore

/// One private journal per logical recording, not per checkpoint.
/// Only sealed, synchronized WAVs count as recoverable. An unsealed tail
/// may have an invalid container header and is never required for recovery.
struct JournalManifest: Codable {
    let schema: Int
    let base: String
    let format: String
    let bitrate: Int
    let created: Date
    let sampleRate: Double
    let channels: Int
    let bits: Int
    /// How two mixed inputs share the channels. Missing for a single input and in
    /// recordings made before 0.7.1, so it is never a reason to refuse recovery.
    var layout: String?

    var valid: Bool {
        schema == 1 && !base.isEmpty && base != "." && base != ".." &&
        !base.contains("/") && !base.contains("\\") && !base.contains("\0") &&
        base.utf8.count <= 240 && RecordingFormat(rawValue: format) != nil &&
        [64,96,128,192].contains(bitrate) &&
        sampleRate.isFinite && sampleRate > 0 && sampleRate <= 384_000 &&
        (1...64).contains(channels) && bits == 24
    }
}

/// Written just before an export gets its final name. If the helper stops before
/// the journal is removed, recovery then finds that file instead of saving a copy.
private struct Publication: Codable {
    let name: String
    let inode: UInt64
    let bytes: UInt64
}

private struct JournalBusy: LocalizedError {
    var errorDescription: String? { "Recording is still in use by another helper. Try again after it finishes." }
}

final class RecordingJournal {
    static let prefix = ".tapebar-recovery-"
    private static let completedPrefix = ".tapebar-completed-"
    private static let pendingName = "unsealed.wav"
    private static let manifestName = "manifest.json"
    private static let publicationName = "published.json"
    private let fm = FileManager.default
    let folder: URL
    let manifest: JournalManifest
    private let lockFD: Int32
    private var writer: AVAudioFile?
    private var segmentFrames: Int64 = 0
    private var sealedFrames: Int64 = 0
    private var nextIndex: Int = 1
    private let inputFormat: AVAudioFormat?
    private var lastDiskCheck = Date.distantPast
    private var lowSpaceReported = false
    /// Replaced by the native self-test to simulate a full disk.
    var freeSpace: ((URL) throws -> Int64) = { folder in
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: folder.path)
        guard let free = (attributes[.systemFreeSize] as? NSNumber)?.int64Value else {
            throw RecorderError.message("Could not determine free disk space.")
        }
        return free
    }

    /// Lets the native self-test stop between saving a file and removing its journal.
    var afterPublish: () throws -> Void = {}

    var checkpointSeconds: Double { Double(sealedFrames) / manifest.sampleRate }
    var stagedBytes: Int64 {
        (sealedFrames + segmentFrames) * Int64(manifest.channels * (manifest.bits / 8))
    }

    /// M4A is encoded directly from checkpoints and has no such limit.
    func isFull(adding buffer: AVAudioPCMBuffer) -> Bool {
        manifest.format != RecordingFormat.m4a.rawValue &&
            ExportPolicy.needsNewFile(stagedBytes: stagedBytes,
                                      adding: Int64(buffer.frameLength) * Int64(manifest.channels * (manifest.bits / 8)))
    }

    private static func takeLock(_ folder: URL) throws -> Int32 {
        let path = folder.appendingPathComponent("lock").path
        let fd = Darwin.open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw RecorderError.message("Could not open recording recovery lock.") }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let reason = errno
            Darwin.close(fd)
            if reason == EWOULDBLOCK { throw JournalBusy() }
            throw RecorderError.message("This folder does not support safe recording (file locking failed). Choose an output folder on this Mac.")
        }
        return fd
    }

    private static func syncFile(_ url: URL) throws {
        let fd = Darwin.open(url.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RecorderError.message("Could not synchronize \(url.lastPathComponent).") }
        defer { Darwin.close(fd) }
        guard fsync(fd) == 0 else { throw RecorderError.message("Disk synchronization failed for \(url.lastPathComponent).") }
        // Best effort hardware flush on volumes supporting Apple's F_FULLFSYNC.
        _ = fcntl(fd, F_FULLFSYNC, 0)
    }

    private static func syncDirectory(_ url: URL) {
        let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return }
        _ = fsync(fd)
        Darwin.close(fd)
    }

    static func create(directory: URL, base: String, format: RecordingFormat,
                       bitrate: Int, input: AVAudioFormat, layout: ChannelLayout? = nil) throws -> RecordingJournal {
        let folder = directory.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        let manifest = JournalManifest(schema: 1, base: base, format: format.rawValue, bitrate: bitrate, created: Date(),
                                       sampleRate: input.sampleRate, channels: Int(input.channelCount),
                                       bits: 24, layout: layout?.rawValue)
        guard manifest.valid else { throw RecorderError.message("Unsupported recording format or filename.") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let fd: Int32
        do { fd = try takeLock(folder) }
        catch {
            // Nothing has been recorded yet.
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        do {
            let url = folder.appendingPathComponent(manifestName)
            try JSONEncoder().encode(manifest).write(to: url, options: .atomic)
            try syncFile(url)
            syncDirectory(folder)
            syncDirectory(directory)
            return RecordingJournal(folder: folder, manifest: manifest, fd: fd, input: input)
        } catch {
            // Nothing has been recorded yet, so do not leave an unreadable recovery behind.
            try? FileManager.default.removeItem(at: folder)
            Darwin.close(fd)
            throw error
        }
    }

    private init(folder: URL, manifest: JournalManifest, fd: Int32, input: AVAudioFormat?) {
        self.folder = folder; self.manifest = manifest; self.lockFD = fd; self.inputFormat = input
    }

    deinit { writer = nil; Darwin.close(lockFD) }

    private func pcmSettings() -> [String: Any] {
        [AVSampleRateKey: manifest.sampleRate, AVNumberOfChannelsKey: manifest.channels,
         AVFormatIDKey: Int(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey: manifest.bits,
         AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
    }

    func checkSpace(force: Bool = false, event: ([String: Any]) -> Void) throws {
        let now = Date()
        guard force || now.timeIntervalSince(lastDiskCheck) >= CheckpointPolicy.checkInterval else { return }
        lastDiskCheck = now
        let free = try freeSpace(folder)
        switch CheckpointPolicy.diskStatus(free: free, staged: stagedBytes,
                                            compressed: manifest.format == RecordingFormat.m4a.rawValue) {
        case .stop:
            throw RecorderError.message("Low disk space. Stopping recording to protect saved audio.")
        case .warning:
            if !lowSpaceReported {
                lowSpaceReported = true
                event(["event": "diskWarning", "message": "Disk space is running low. TapeBar will stop safely if needed."])
            }
        case .ok: lowSpaceReported = false
        }
    }

    /// Keep AVAudioFile lifetime local to this function. Seal only after the
    /// write returns, so no extra reference can delay container finalization.
    private func append(_ buffer: AVAudioPCMBuffer) throws {
        guard let inputFormat, inputFormat == buffer.format else {
            throw RecorderError.message("Audio format changed during recording. Stop and start a new recording.")
        }
        if writer == nil {
            let url = folder.appendingPathComponent(Self.pendingName)
            writer = try AVAudioFile(forWriting: url, settings: pcmSettings(),
                                     commonFormat: .pcmFormatFloat32, interleaved: buffer.format.isInterleaved)
        }
        guard let writer, writer.processingFormat == buffer.format else {
            throw RecorderError.message("Audio checkpoint format does not match the capture.")
        }
        try writer.write(from: buffer)
        segmentFrames += Int64(buffer.frameLength)
    }

    func write(_ buffer: AVAudioPCMBuffer, event: ([String: Any]) -> Void) throws {
        try checkSpace(event: event)
        try append(buffer)
        if Double(segmentFrames) / manifest.sampleRate >= CheckpointPolicy.interval {
            try seal(event: event)
        }
    }

    func seal(event: ([String: Any]) -> Void) throws {
        guard writer != nil || segmentFrames > 0 else { return }
        writer = nil
        guard segmentFrames > 0 else { return }
        let pending = folder.appendingPathComponent(Self.pendingName)
        // A segment is recoverable only after AVAudioFile closes its header,
        // data reaches the filesystem and the committed filename is published.
        try Self.syncFile(pending)
        let destination = folder.appendingPathComponent(CheckpointPolicy.segmentName(nextIndex))
        try fm.moveItem(at: pending, to: destination)
        Self.syncDirectory(folder)
        sealedFrames += segmentFrames
        segmentFrames = 0
        nextIndex += 1
        event(["event": "checkpoint", "seconds": checkpointSeconds])
    }

    private static func folderURL(directory: URL, id: String) throws -> URL {
        guard let uuid = UUID(uuidString: id), uuid.uuidString == id else {
            throw RecorderError.message("Invalid recording recovery ID.")
        }
        let folder = directory.appendingPathComponent(prefix + id, isDirectory: true)
        let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw RecorderError.message("Invalid recovery folder.")
        }
        return folder
    }

    private static func open(directory: URL, id: String) throws -> RecordingJournal {
        let folder = try folderURL(directory: directory, id: id)
        let fd = try takeLock(folder)
        do {
            let manifest = try JSONDecoder().decode(JournalManifest.self, from: Data(contentsOf: folder.appendingPathComponent(manifestName)))
            guard manifest.valid else { throw RecorderError.message("Invalid recovery manifest.") }
            return RecordingJournal(folder: folder, manifest: manifest, fd: fd, input: nil)
        } catch {
            Darwin.close(fd)
            throw error
        }
    }

    private func segments() throws -> [URL] {
        let entries = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        let indexed = try entries.compactMap { url -> (Int, URL)? in
            guard let n = CheckpointPolicy.segmentIndex(url.lastPathComponent) else { return nil }
            let v = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard v.isRegularFile == true, v.isSymbolicLink != true else {
                throw RecorderError.message("Invalid checkpoint file. Original recording data retained.")
            }
            return (n, url)
        }.sorted { $0.0 < $1.0 }
        guard indexed.enumerated().allSatisfy({ $0.offset + 1 == $0.element.0 }) else {
            throw RecorderError.message("Missing audio checkpoint. Original files retained for manual recovery.")
        }
        return indexed.map { $0.1 }
    }

    static func list(directory: URL) throws -> [[String: Any]] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }
        let names = try fm.contentsOfDirectory(atPath: directory.path)
        removeCompleted(names, in: directory)
        var result: [[String: Any]] = []
        for name in names.sorted() where name.hasPrefix(prefix) {
            let id = String(name.dropFirst(prefix.count))
            do {
                let journal = try open(directory: directory, id: id)
                let segments = try journal.segments()
                // Do not decode audio on startup; report the number of sealed files.
                result.append(["id": id, "name": journal.manifest.base + "." + journal.manifest.format.lowercased(),
                               "checkpoints": segments.count, "path": journal.folder.path,
                               "unsealed": fm.fileExists(atPath: journal.folder.appendingPathComponent(pendingName).path)])
            } catch is JournalBusy {
                // Another helper is still capturing or finalizing this file.
                continue
            } catch {
                // Keep unrecognized/corrupt folders untouched, make them accessible.
                if let folder = try? folderURL(directory: directory, id: id) {
                    result.append(["id": id, "name": "Unreadable recovery " + String(id.prefix(8)),
                                   "checkpoints": 0, "path": folder.path, "unsealed": true, "unreadable": true])
                }
            }
        }
        return result
    }

    /// Checkpoints of a recording that was already saved, left behind because
    /// their removal was interrupted.
    private static func removeCompleted(_ names: [String], in directory: URL) {
        for name in names where name.hasPrefix(completedPrefix) {
            let id = String(name.dropFirst(completedPrefix.count))
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            guard UUID(uuidString: id)?.uuidString == id,
                  let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let fd = try? takeLock(folder) else { continue }
            try? FileManager.default.removeItem(at: folder)
            Darwin.close(fd)
        }
    }

    static func recover(directory: URL, id: String, asWAV: Bool) throws -> Exported {
        let journal = try open(directory: directory, id: id)
        return try journal.export(asWAV: asWAV)
    }

    /// Move an interrupted recording to the Trash, never delete it outright.
    /// Unreadable journals can be discarded too, but not one that is in use.
    static func discard(directory: URL, id: String) throws {
        let fm = FileManager.default
        let folder = try folderURL(directory: directory, id: id)
        let fd = try takeLock(folder)
        defer { Darwin.close(fd) }
        // A leading dot would make the folder invisible in the Trash.
        let visible = directory.appendingPathComponent("TapeBar discarded recording " + id, isDirectory: true)
        try fm.moveItem(at: folder, to: visible)
        do { try fm.trashItem(at: visible, resultingItemURL: nil) }
        catch {
            try? fm.moveItem(at: visible, to: folder)
            throw error
        }
    }

    struct Exported {
        let path: String
        let warning: String?
        let layout: ChannelLayout?
    }

    private func joined(_ segments: [URL], to url: URL, format: RecordingFormat) throws -> Int64 {
        if format == .wav {
            let bytes = try segments.reduce(Int64(0)) {
                $0 + Int64(try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
            }
            guard CheckpointPolicy.wavFits(free: try freeSpace(folder), checkpointBytes: bytes) else {
                let size = ByteCountFormatter.string(fromByteCount: bytes + 64 * CheckpointPolicy.MiB, countStyle: .file)
                throw RecorderError.message("Not enough disk space to save a WAV. Free at least \(size), then recover the recording.")
            }
        }
        let input = try AVAudioFile(forReading: segments[0], commonFormat: .pcmFormatFloat32, interleaved: false)
        let settings = format == .wav ? pcmSettings() : format.settings(for: input.processingFormat, bitrate: manifest.bitrate)
        let output = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8192) else {
            throw RecorderError.message("Could not allocate audio export buffer.")
        }
        var total: Int64 = 0
        for segment in segments {
            let part = try AVAudioFile(forReading: segment, commonFormat: .pcmFormatFloat32, interleaved: false)
            guard part.processingFormat == input.processingFormat, part.length > 0 else {
                throw RecorderError.message("Invalid audio checkpoint. All original segments were retained.")
            }
            // Standard WAV containers have a 4 GiB size limit. Keep checkpoints
            // rather than risk wrapping the header on an excessively long export.
            if format == .wav && (total + part.length) * Int64(manifest.channels * (manifest.bits / 8)) >= 4_000_000_000 {
                throw RecorderError.message("Recording is too large for one WAV file. Individual checkpoints were retained.")
            }
            var remaining = part.length
            while remaining > 0 {
                try part.read(into: buffer, frameCount: AVAudioFrameCount(min(remaining, Int64(buffer.frameCapacity))))
                guard buffer.frameLength > 0, Int64(buffer.frameLength) <= remaining else { throw RecorderError.message("Incomplete audio checkpoint.") }
                try output.write(from: buffer)
                remaining -= Int64(buffer.frameLength)
                total += Int64(buffer.frameLength)
            }
        }
        return total
    }

    private func identity(_ url: URL) -> (inode: UInt64, bytes: UInt64)? {
        guard let attributes = try? fm.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let bytes = (attributes[.size] as? NSNumber)?.uint64Value else { return nil }
        return (inode, bytes)
    }

    /// Best effort: without this record, an interruption can only lead to a second
    /// copy, which is no reason to refuse to save the recording.
    private func recordPublication(of file: URL, as name: String) {
        guard let id = identity(file),
              let data = try? JSONEncoder().encode(Publication(name: name, inode: id.inode, bytes: id.bytes)) else { return }
        let url = folder.appendingPathComponent(Self.publicationName)
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        try? Self.syncFile(url)
        Self.syncDirectory(folder)
    }

    /// The file this journal was already saved to. It must be the same file, not
    /// just the same name; otherwise the checkpoints are exported again.
    private func publishedFile() -> URL? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.publicationName)),
              let record = try? JSONDecoder().decode(Publication.self, from: data),
              !record.name.isEmpty, !record.name.contains("/") else { return nil }
        let url = folder.deletingLastPathComponent().appendingPathComponent(record.name)
        guard let id = identity(url), id.inode == record.inode, id.bytes == record.bytes else { return nil }
        return url
    }

    /// Only called on the serial export worker, or from an explicitly requested
    /// recovery process. No capture callbacks or permission prompts here.
    func export(asWAV: Bool = false) throws -> Exported {
        let parts = try segments()
        guard !parts.isEmpty else { throw RecorderError.message("No sealed audio checkpoints. The unsealed tail was left untouched.") }
        let hasTail = fm.fileExists(atPath: folder.appendingPathComponent(Self.pendingName).path)
        let requested: RecordingFormat = asWAV ? .wav : RecordingFormat(rawValue: manifest.format)!
        var actual = requested
        var warning: String? = hasTail ? "Recovered sealed checkpoints; the last unsealed segment was retained separately." : nil
        if let saved = publishedFile(), !asWAV || saved.pathExtension == RecordingFormat.wav.ext {
            return finish(saved, hasTail: hasTail, warning: warning)
        }
        // A previous crash in export may have left large duplicate scratch
        // files. With the journal lock held and all original checkpoints intact,
        // remove only temporary outputs with our exact generated naming pattern.
        for url in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            let stem = url.deletingPathExtension().lastPathComponent
            if stem.hasPrefix("export-"), UUID(uuidString: String(stem.dropFirst(7))) != nil,
               ["wav", "m4a"].contains(url.pathExtension) {
                try? fm.removeItem(at: url)
            }
        }
        // Unique export names make retries safe even after an interrupted conversion.
        let nonce = UUID().uuidString
        let wav = folder.appendingPathComponent("export-" + nonce + ".wav")
        var temporary = folder.appendingPathComponent("export-" + nonce + "." + requested.ext)
        defer {
            try? fm.removeItem(at: wav)
            if temporary != wav { try? fm.removeItem(at: temporary) }
        }
        let expectedFrames: Int64
        if requested == .m4a {
            var frames: Int64
            do { frames = try joined(parts, to: temporary, format: .m4a) }
            catch {
                actual = .wav
                try? fm.removeItem(at: temporary)
                temporary = wav
                frames = try joined(parts, to: wav, format: .wav)
                warning = [warning, "M4A encoding failed; a WAV recording was saved instead."].compactMap { $0 }.joined(separator: " ")
            }
            expectedFrames = frames
        } else {
            expectedFrames = try joined(parts, to: temporary, format: requested)
        }
        try Self.syncFile(temporary)
        // AVAudioFile can read WAV and AAC; verify an actual readable
        // non-empty container before deleting any original checkpoints.
        do {
            let verification = try AVAudioFile(forReading: temporary)
            let expectedSeconds = Double(expectedFrames) / manifest.sampleRate
            let actualSeconds = Double(verification.length) / verification.fileFormat.sampleRate
            // PCM must match exactly. Allow codec priming and
            // padding, but never accept an obviously truncated export.
            let validLength = actual == .wav ? verification.length == expectedFrames :
                abs(actualSeconds - expectedSeconds) <= 0.25 + 0.001 * expectedSeconds
            guard verification.length > 0, actualSeconds.isFinite, validLength else {
                throw RecorderError.message("Export duration does not match the saved checkpoints.")
            }
        }
        let directory = folder.deletingLastPathComponent()
        var suffix = 0
        var destination: URL
        repeat {
            let name = suffix == 0 ? manifest.base : manifest.base + "-" + String(format: "%03d", suffix)
            destination = directory.appendingPathComponent(name).appendingPathExtension(actual.ext)
            suffix += 1
        } while fm.fileExists(atPath: destination.path)
        recordPublication(of: temporary, as: destination.lastPathComponent)
        // Rename on the same volume; never replace an existing recording.
        try fm.moveItem(at: temporary, to: destination)
        Self.syncDirectory(directory)
        try afterPublish()
        return finish(destination, hasTail: hasTail, warning: warning)
    }

    /// Remove the journal of a recording that is safely saved.
    private func finish(_ destination: URL, hasTail: Bool, warning: String?) -> Exported {
        let directory = folder.deletingLastPathComponent()
        let nonce = UUID().uuidString
        var warning = warning
        // Retain any unsealed tail separately; it may contain salvageable PCM.
        // Move it only after the complete recovered output is safely published.
        do {
            if hasTail {
                let tail = directory.appendingPathComponent(".tapebar-unsealed-" + nonce + ".wav")
                try fm.moveItem(at: folder.appendingPathComponent(Self.pendingName), to: tail)
                Self.syncDirectory(directory)
            }
            // Avoid exposing a partially removed journal on crash: rename the
            // entire folder first, after publication. Any failed cleanup remains
            // as a hidden .tapebar-completed-* folder, not a second recovery offer.
            let completed = directory.appendingPathComponent(Self.completedPrefix + nonce, isDirectory: true)
            try fm.moveItem(at: folder, to: completed)
            Self.syncDirectory(directory)
            try fm.removeItem(at: completed)
            Self.syncDirectory(directory)
        } catch {
            warning = [warning, "Recording saved, but the recovery folder could not be removed."].compactMap { $0 }.joined(separator: " ")
        }
        return Exported(path: destination.path, warning: warning, layout: manifest.layout.flatMap(ChannelLayout.init))
    }

    /// Called only for a live journal that never wrote audio.
    func removeEmpty() {
        guard sealedFrames == 0, segmentFrames == 0, writer == nil,
              !fm.fileExists(atPath: folder.appendingPathComponent(Self.pendingName).path) else { return }
        try? fm.removeItem(at: folder)
    }
}
