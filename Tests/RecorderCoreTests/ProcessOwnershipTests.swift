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

    @Test func aRestartedCopyIsNotRecorded() {
        // The new copy may not be in the list of running applications yet.
        #expect(!belongs(51, owner: 50, "com.google.Chrome.helper", running: false))
        #expect(!belongs(50, owner: 50, "com.google.Chrome", running: false))
    }
}
