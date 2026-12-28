import Foundation

public enum ExportPolicy {
    /// A standard WAV cannot exceed 4 GiB. Start a new file safely below that.
    public static let maxWavBytes: Int64 = 3_900_000_000

    public static func needsNewFile(stagedBytes: Int64, adding bytes: Int64) -> Bool {
        stagedBytes > 0 && stagedBytes + bytes > maxWavBytes
    }

    /// Sample rate for a whole recording. Compressed formats use 44.1 or 48 kHz;
    /// WAV keeps higher rates. Headset rates are raised so that a recording that
    /// starts on a headset keeps full quality after switching to another device.
    public static func recordingRate(native: Double, compressed: Bool) -> Double {
        if native == 44_100 || native == 48_000 { return native }
        return !compressed && native > 48_000 ? native : 48_000
    }

    /// Encoders accept only certain bitrates at each sample rate (a 16 kHz
    /// headset microphone tops out at 48 kbps AAC). Use the closest supported
    /// rate not above the request, or the lowest one available.
    public static func bitrate(requested: Int, supported: [Int]) -> Int? {
        supported.filter { $0 > 0 && $0 <= requested }.max() ?? supported.filter { $0 > 0 }.min()
    }
}
