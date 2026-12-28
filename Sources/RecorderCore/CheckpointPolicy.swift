import Foundation

/// Storage policy is independent of the capture API so it can be tested without a microphone.
public enum CheckpointPolicy {
    /// Audio at risk in a crash, in seconds. Each checkpoint costs one file and
    /// one disk flush.
    public static let interval: Double = 10
    public static let checkInterval: TimeInterval = 2
    public static let MiB: Int64 = 1_048_576

    public static func segmentName(_ index: Int) -> String {
        String(format: "segment-%08d.wav", index)
    }

    public static func segmentIndex(_ name: String) -> Int? {
        guard name.hasPrefix("segment-"), name.hasSuffix(".wav"),
              let index = Int(name.dropFirst(8).dropLast(4)), index >= 1,
              segmentName(index) == name else { return nil }
        return index
    }

    /// Joining checkpoints into a WAV needs their full size again. Checking first
    /// avoids filling the disk with an export that cannot finish.
    public static func wavFits(free: Int64, checkpointBytes: Int64) -> Bool {
        free >= max(0, checkpointBytes) + 64 * MiB
    }

    public enum DiskStatus: Equatable { case ok, warning, stop }

    /// Reserve enough space for the final file: a joined WAV, or an M4A, which is
    /// encoded directly from the checkpoints and takes less than a fifth of their
    /// size at every bitrate offered. If M4A encoding fails and a WAV does not
    /// fit, the checkpoints are kept for recovery.
    public static func diskStatus(free: Int64, staged: Int64, compressed: Bool) -> DiskStatus {
        let staged = max(0, staged)
        let exportReserve = compressed ? staged / 5 : staged + staged / 4
        if free <= exportReserve + 128 * MiB { return .stop }
        if free <= exportReserve + 512 * MiB { return .warning }
        return .ok
    }
}
