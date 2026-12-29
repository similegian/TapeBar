/// Decides whether an audio process belongs to the application being recorded.
/// If that is unclear, the answer is no: missing playback is reported to the
/// user, but audio from the wrong application would go unnoticed.
public enum ProcessOwnership {
    public struct App {
        public let id: Int32
        public let bundleID: String?
        public init(id: Int32, bundleID: String?) { self.id = id; self.bundleID = bundleID }

        fileprivate func claims(_ bundle: String) -> Bool {
            guard let bundleID else { return false }
            return bundle == bundleID || bundle.hasPrefix(bundleID + ".")
        }
    }

    public enum Change: Equatable {
        case none
        /// Record exactly these processes.
        case update(Set<UInt32>)
        /// Something is recorded that may no longer be, and nothing else is left.
        case release
    }

    /// What to do with a running capture of `captured`. `present` are all audio
    /// processes and `eligible` those that belong to the application now. A
    /// captured process that has merely ended needs no change.
    public static func change(captured: Set<UInt32>, present: Set<UInt32>, eligible: Set<UInt32>) -> Change {
        if captured.intersection(present) == eligible { return .none }
        return eligible.isEmpty ? .release : .update(eligible)
    }

    /// `owner` is the process that macOS holds responsible for `process`, if known.
    /// `others` are the other running applications.
    public static func belongs(process: Int32?, owner: Int32?, bundleID: String?,
                               to app: App, isRunning: Bool, others: [App]) -> Bool {
        if let process {
            if process == app.id || owner == app.id { return true }
            if others.contains(where: { $0.id == process || $0.id == owner }) { return false }
        }
        // Only the bundle identifier is left. Another copy has the same one, and
        // Chrome's is also the start of Chrome Canary's.
        guard isRunning, let bundleID, app.claims(bundleID) else { return false }
        return !others.contains { $0.claims(bundleID) }
    }
}
