import Foundation

/// Decides when a microphone that follows the system default must be reopened.
///
/// Opening a microphone can itself cause change notifications: a Bluetooth
/// headset switches profile and sample rate whenever its microphone opens or
/// closes. Reacting to each notification would therefore loop. Changes are left
/// to settle, ignored if audio is still arriving from the right device, and
/// limited in number until the input has been stable for a while.
public struct InputRecovery {
    public enum Action: Equatable { case none, restart, giveUp }

    public static let settleSeconds = 0.5
    /// Act even if notifications never pause for long enough to settle.
    public static let maxSettleSeconds = 2.0
    public static let stallSeconds = 5.0
    public static let stableSeconds = 10.0
    public static let maxAttempts = 6

    private var openedAt: Double
    private var firstChange: Double?
    private var lastChange: Double?
    private var attempts = 0

    public init(openedAt: Double) { self.openedAt = openedAt }

    public mutating func opened(at now: Double) { openedAt = now }

    /// A device notification, a new default device, or a failed attempt to open.
    public mutating func changed(at now: Double) {
        if firstChange == nil { firstChange = now }
        lastChange = now
    }

    /// `usable` means the input is running on the current default device in the
    /// format it was opened with. `lastAudio` is when a buffer last arrived.
    public mutating func check(at now: Double, usable: Bool, lastAudio: Double?) -> Action {
        let delivering = usable && lastAudio.map { $0 >= openedAt && now - $0 < Self.settleSeconds } == true
        if let first = firstChange, let last = lastChange {
            guard now - last >= Self.settleSeconds || now - first >= Self.maxSettleSeconds else { return .none }
            firstChange = nil; lastChange = nil
            return delivering ? .none : attempt()
        }
        if now - max(openedAt, lastAudio ?? openedAt) > Self.stallSeconds { return attempt() }
        if delivering && now - openedAt >= Self.stableSeconds { attempts = 0 }
        return .none
    }

    private mutating func attempt() -> Action {
        attempts += 1
        return attempts > Self.maxAttempts ? .giveUp : .restart
    }
}
