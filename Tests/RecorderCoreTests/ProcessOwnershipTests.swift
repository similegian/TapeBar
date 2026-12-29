import Testing
@testable import RecorderCore

struct ProcessOwnershipTests {
    private let chrome = ProcessOwnership.App(id: 10, bundleID: "com.google.Chrome")
    private let copy = ProcessOwnership.App(id: 20, bundleID: "com.google.Chrome")
    private let canary = ProcessOwnership.App(id: 30, bundleID: "com.google.Chrome.canary")
    private let safari = ProcessOwnership.App(id: 40, bundleID: "com.apple.Safari")

    private func belongs(_ process: Int32?, owner: Int32?, _ bundle: String?, running: Bool = true,
                         others: [ProcessOwnership.App] = []) -> Bool {
        ProcessOwnership.belongs(process: process, owner: owner, bundleID: bundle, to: chrome, isRunning: running, others: others)
    }

    @Test func aKnownOwnerDecides() {
        #expect(belongs(10, owner: nil, nil))
        #expect(belongs(11, owner: 10, "com.apple.WebKit.GPU", others: [copy]))
        #expect(!belongs(21, owner: 20, "com.google.Chrome.helper", others: [copy]))
        #expect(!belongs(20, owner: nil, "com.google.Chrome", others: [copy]))
    }

    @Test func theBundleIdentifierIsUsedOnlyWhenUnambiguous() {
        #expect(belongs(11, owner: nil, "com.google.Chrome.helper", others: [safari, canary]))
        #expect(belongs(11, owner: 11, "com.google.Chrome.helper"))
        #expect(!belongs(11, owner: nil, "com.google.Chrome.helper", others: [copy]))
        #expect(!belongs(31, owner: nil, "com.google.Chrome.canary.helper", others: [canary]))
        #expect(!belongs(11, owner: nil, "com.google.ChromeOther"))
        #expect(!belongs(11, owner: nil, nil))
    }

    @Test func aRunningCaptureFollowsOwnership() {
        func change(_ captured: Set<UInt32>, present: Set<UInt32>, eligible: Set<UInt32>) -> ProcessOwnership.Change {
            ProcessOwnership.change(captured: captured, present: present, eligible: eligible)
        }
        #expect(change([1], present: [1, 9], eligible: [1]) == .none)
        #expect(change([1], present: [1, 2], eligible: [1, 2]) == .update([1, 2]))
        // One process became ambiguous, then the only one.
        #expect(change([1, 2], present: [1, 2], eligible: [1]) == .update([1]))
        #expect(change([1], present: [1], eligible: []) == .release)
        #expect(change([1], present: [1, 2], eligible: [2]) == .update([2]))
        // Ended, for example after a call.
        #expect(change([1], present: [9], eligible: []) == .none)
        #expect(change([1, 2], present: [1], eligible: [1]) == .none)
    }

    @Test func aRestartedCopyIsNotRecorded() {
        // The new copy may not be in the list of running applications yet.
        #expect(!belongs(51, owner: 50, "com.google.Chrome.helper", running: false))
        #expect(!belongs(50, owner: 50, "com.google.Chrome", running: false))
    }
}
