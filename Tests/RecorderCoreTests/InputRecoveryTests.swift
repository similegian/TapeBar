import Testing
@testable import RecorderCore

struct InputRecoveryTests {
    /// Runs the 0.25 s check loop. `audio` says whether buffers arrive at a time.
    private func simulate(seconds: Double, notifyAfterOpen: [Double], externalChanges: [Double] = [],
                          audio: (_ now: Double, _ openedAt: Double) -> Bool) -> (restarts: Int, gaveUp: Bool) {
        var recovery = InputRecovery(openedAt: 0)
        var openedAt = 0.0, lastAudio: Double?, restarts = 0
        var pending = externalChanges
        var now = 0.0
        while now < seconds {
            now += 0.25
            for delay in notifyAfterOpen where restarts > 0 && now - openedAt == delay { recovery.changed(at: now) }
            while let next = pending.first, next <= now { recovery.changed(at: now); pending.removeFirst() }
            let delivering = audio(now, openedAt)
            if delivering { lastAudio = now }
            switch recovery.check(at: now, usable: delivering, lastAudio: lastAudio) {
            case .none: break
            case .restart: restarts += 1; openedAt = now; recovery.opened(at: now)
            case .giveUp: return (restarts, true)
            }
        }
        return (restarts, false)
    }

    @Test func notificationsWhileAudioKeepsArrivingAreIgnored() {
        let result = simulate(seconds: 60, notifyAfterOpen: [], externalChanges: [5, 5.25, 5.5, 20, 40]) { _, _ in true }
        #expect(result.restarts == 0 && !result.gaveUp)
    }

    @Test func notificationsCausedByReopeningDoNotLoop() {
        // Audio stops at 10 s until the input is reopened; reopening notifies twice.
        let result = simulate(seconds: 60, notifyAfterOpen: [0.25, 1], externalChanges: [10]) { now, openedAt in
            now < 10 || openedAt > 0
        }
        #expect(result.restarts == 1 && !result.gaveUp)
    }

    @Test func headsetThatNeverSettlesStopsInsteadOfFlooding() {
        // Brief audio after every reopening must not reset the limit.
        let result = simulate(seconds: 600, notifyAfterOpen: [0.5], externalChanges: [10]) { now, openedAt in
            now < 10 || now - openedAt < 0.5
        }
        #expect(result.restarts == InputRecovery.maxAttempts && result.gaveUp)
    }

    @Test func stalledInputIsReopenedWithoutANotification() {
        let result = simulate(seconds: 30, notifyAfterOpen: []) { now, openedAt in now < 10 || openedAt > 0 }
        #expect(result.restarts == 1 && !result.gaveUp)
    }

    @Test func occasionalRealChangesNeverReachTheLimit() {
        let changes = (1...20).map { Double($0) * 30 }
        let result = simulate(seconds: 660, notifyAfterOpen: [], externalChanges: changes) { now, openedAt in
            // Each change silences the input until it is reopened.
            openedAt >= (changes.last { $0 <= now } ?? 0)
        }
        #expect(result.restarts == 20 && !result.gaveUp)
    }

    @Test func singleChangeIsActedOnAfterSettling() {
        var recovery = InputRecovery(openedAt: 0)
        recovery.changed(at: 20)
        #expect(recovery.check(at: 20.25, usable: false, lastAudio: 19.9) == .none)
        #expect(recovery.check(at: 20.5, usable: false, lastAudio: 19.9) == .restart)
    }

    @Test func continuousNotificationsAreStillActedOn() {
        var recovery = InputRecovery(openedAt: 0)
        var actions: [InputRecovery.Action] = []
        for step in 1...9 {
            recovery.changed(at: Double(step) * 0.25)
            actions.append(recovery.check(at: Double(step) * 0.25, usable: false, lastAudio: nil))
        }
        #expect(actions.filter { $0 == .restart }.count == 1)
    }
}
