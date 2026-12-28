import Foundation
import Testing
@testable import RecorderCore

struct PauseTimelineTests {
    typealias Run = PauseTimeline.Run

    @Test func everythingIsRecordedWithoutAPause() {
        #expect(PauseTimeline().runs(start: 5, frames: 100, sampleRate: 1000) == [Run(offset: 0, count: 100, recorded: true)])
        #expect(PauseTimeline().runs(start: 5, frames: 0, sampleRate: 1000).isEmpty)
    }

    @Test func lateBlocksAreJudgedByCaptureTime() {
        var pauses = PauseTimeline()
        pauses.set(paused: true, at: 10)
        pauses.set(paused: false, at: 20)
        #expect(pauses.runs(start: 9, frames: 500, sampleRate: 1000) == [Run(offset: 0, count: 500, recorded: true)])
        #expect(pauses.runs(start: 19, frames: 500, sampleRate: 1000) == [Run(offset: 0, count: 500, recorded: false)])
        #expect(pauses.runs(start: 20, frames: 500, sampleRate: 1000) == [Run(offset: 0, count: 500, recorded: true)])
    }

    @Test func blocksAreSplitAtBoundaries() {
        var pauses = PauseTimeline()
        pauses.set(paused: true, at: 10.25)
        pauses.set(paused: true, at: 10.5) // repeated, ignored
        pauses.set(paused: false, at: 10.75)
        #expect(pauses.runs(start: 10, frames: 1024, sampleRate: 1024) == [
            Run(offset: 0, count: 256, recorded: true),
            Run(offset: 256, count: 512, recorded: false),
            Run(offset: 768, count: 256, recorded: true)
        ])
    }
}
