import Foundation
import Testing
@testable import RecorderCore

struct SignalDiagnosticsTests {
    @Test func windowIncludesBriefSignalAndResets() {
        var signal = SignalDiagnostics()
        signal.observeCapture(-120)
        signal.observeCapture(-13)
        signal.observeCapture(-120)
        #expect(signal.consumeWindowLevel() == -13)
        #expect(signal.signalSeen)
        #expect(signal.consumeWindowLevel() == -120)
        #expect(signal.signalSeen)
    }

    @Test func writtenSignalIsPerFileAndIndependentOfCapture() {
        var signal = SignalDiagnostics()
        signal.observeCapture(-15)
        signal.beginFile()
        signal.observeWritten(-120)
        #expect(signal.signalSeen)
        #expect(!signal.fileHasSignal)
        signal.observeWritten(-30)
        #expect(signal.fileHasSignal)
        signal.beginFile()
        signal.observeWritten(-100)
        #expect(!signal.fileHasSignal)
        signal.observeWritten(-99)
        #expect(signal.fileHasSignal)
    }

    @Test func nonFiniteInputDoesNotBecomeSignal() {
        var signal = SignalDiagnostics()
        signal.observeCapture(.nan)
        signal.observeCapture(.infinity)
        signal.observeWritten(-.infinity)
        #expect(!signal.signalSeen)
        #expect(!signal.fileHasSignal)
        #expect(signal.consumeWindowLevel() == -120)
    }

    @Test func filenamePrefixValidatesSafeComponents() {
        #expect(RecordingFilename.validatedPrefix(" Meeting Notes ") == "Meeting Notes")
        #expect(RecordingFilename.validatedPrefix("Session_01-v2.0") == "Session_01-v2.0")
        #expect(RecordingFilename.validatedPrefix(String(repeating: "x", count: 48)) != nil)
        for invalid in ["", "../bad", "/abs", ".hidden", "a/b", "a:b", "a\nb", String(repeating: "x", count: 49)] {
            #expect(RecordingFilename.validatedPrefix(invalid) == nil, "\(invalid)")
        }
    }
}
