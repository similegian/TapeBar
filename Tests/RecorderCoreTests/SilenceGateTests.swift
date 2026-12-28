import Foundation
import Testing
@testable import RecorderCore

struct SilenceGateTests {
    @Test func startsAtThresholdAndSplitsAfterHold() {
        var gate = SilenceGate(threshold: -35, holdSeconds: 2, action: .split)
        #expect(gate.advance(db: -60, seconds: 1) == .buffer)
        #expect(gate.advance(db: -35, seconds: 0.1) == .start)
        #expect(gate.advance(db: -50, seconds: 1) == .write)
        #expect(gate.advance(db: -50, seconds: 1) == .split)
        #expect(gate.state == .waiting)
        #expect(gate.advance(db: -15, seconds: 0.1) == .start)
    }

    @Test func shortGapsDoNotSplit() {
        var gate = SilenceGate(threshold: -35, holdSeconds: 2, action: .split)
        #expect(gate.advance(db: -20, seconds: 1) == .start)
        #expect(gate.advance(db: -65, seconds: 1.5) == .write)
        #expect(gate.advance(db: -20, seconds: 0.1) == .write)
        #expect(gate.advance(db: -65, seconds: 1.5) == .write)
        #expect(gate.state == .recording)
    }

    @Test func pauseAndResume() {
        var gate = SilenceGate(threshold: -35, holdSeconds: 1, action: .pause)
        #expect(gate.advance(db: -15, seconds: 0.1) == .start)
        #expect(gate.advance(db: -.infinity, seconds: 1) == .pause)
        #expect(gate.advance(db: -55, seconds: 1) == .buffer)
        #expect(gate.advance(db: -20, seconds: 0.1) == .resume)
        #expect(gate.state == .recording)
    }

    @Test func fractionalHoldAndInvalidDuration() {
        var gate = SilenceGate(threshold: -35, holdSeconds: 0.3, action: .split)
        #expect(gate.advance(db: -20, seconds: 0) == .buffer)
        #expect(gate.advance(db: -20, seconds: 0.1) == .start)
        #expect(gate.advance(db: -50, seconds: 0.1) == .write)
        #expect(gate.advance(db: -50, seconds: 0.1) == .write)
        #expect(gate.advance(db: -50, seconds: 0.1) == .split)
    }
}
