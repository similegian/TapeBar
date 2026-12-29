/// Silences the burst of noise that a Bluetooth headset can deliver when its
/// microphone switches on.
///
/// While the headset switches from playback to microphone mode, macOS delivers
/// exact digital silence. The first sound after it is a full-level burst of up to
/// 60 ms. A microphone that another app already uses starts without that silence
/// and is left alone. Nothing is delayed or removed, so timing is unaffected.
public struct SwitchOnMute {
    /// Silence that shows the microphone was still switching on.
    public static let minSilence = 0.1
    /// A microphone that stays silent for longer has probably been muted by hand.
    public static let maxSilence = 5.0
    public static let muteSeconds = 0.08
    public static let fadeSeconds = 0.02

    private var silence = 0.0
    private var sinceSound: Double?
    private var finished = false

    public init() {}

    /// Call for every block from the moment the microphone opens.
    public mutating func process(_ channels: [UnsafeMutableBufferPointer<Float>], sampleRate: Double) {
        guard !finished, let frames = channels.map(\.count).min(), frames > 0, sampleRate > 0 else { return }
        var frame = 0
        if sinceSound == nil {
            while frame < frames, channels.allSatisfy({ $0[frame] == 0 }) { frame += 1 }
            silence += Double(frame) / sampleRate
            if silence > Self.maxSilence { finished = true; return }
            guard frame < frames else { return }
            guard silence >= Self.minSilence else { finished = true; return }
            sinceSound = 0
        }
        var elapsed = sinceSound ?? 0
        while frame < frames {
            let gain = Float(max(0, min(1, (elapsed - Self.muteSeconds) / Self.fadeSeconds)))
            if gain >= 1 { finished = true; return }
            for channel in channels { channel[frame] *= gain }
            elapsed += 1 / sampleRate
            frame += 1
        }
        sinceSound = elapsed
    }
}
