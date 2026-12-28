import Foundation

/// Lightweight diagnostics, deliberately separate from sound-activated recording's
/// configurable trigger threshold. A near-silent signal is not proof that
/// permission is denied: the selected source may simply be quiet.
public struct SignalDiagnostics {
    public static let floorDB = -100.0
    public private(set) var signalSeen = false
    public private(set) var fileHasSignal = false
    private var windowMaxDB = -120.0

    public init() {}

    public mutating func observeCapture(_ db: Double) {
        guard db.isFinite else { return }
        windowMaxDB = max(windowMaxDB, min(0, db))
        if db > Self.floorDB { signalSeen = true }
    }

    public mutating func consumeWindowLevel() -> Double {
        let level = windowMaxDB
        windowMaxDB = -120
        return level
    }

    public mutating func beginFile() { fileHasSignal = false }

    public mutating func observeWritten(_ db: Double) {
        if db.isFinite && db > Self.floorDB { fileHasSignal = true }
    }
}

public enum RecordingFilename {
    public static let defaultPrefix = "TapeBar"

    /// Restrict path components to a predictable and portable subset.
    /// Timestamp and random suffix are supplied separately by the writer.
    public static func validatedPrefix(_ raw: String) -> String? {
        let prefix = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return prefix.range(of: #"^[A-Za-z0-9][A-Za-z0-9 _.-]{0,47}$"#,
                            options: .regularExpression) == nil ? nil : prefix
    }
}
