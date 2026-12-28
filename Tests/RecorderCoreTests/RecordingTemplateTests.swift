import Foundation
import Testing
@testable import RecorderCore

struct RecordingTemplateTests {
    private var date: Date {
        // 2026-12-28 10:20:30 UTC
        ISO8601DateFormatter().date(from:"2026-12-28T10:20:30Z")!
    }
    private func render(_ template: String, app:String = "Brave Browser") -> String? {
        RecordingTemplate.render(template,date:date,source:"app-mic",app:app,mode:"manual",counter:3,
                                 id:"A1B2C3D4",format:"m4a",timeZone:TimeZone(secondsFromGMT:0)!)
    }

    @Test func tapeBarDefaultTemplate() {
        #expect(RecordingFilename.defaultPrefix == "TapeBar")
        #expect(RecordingTemplate.defaultTemplate == "TapeBar_{date}_{time}_{id}")
        #expect(render(RecordingTemplate.defaultTemplate) == "TapeBar_2026-12-28_10-20-30_A1B2C3D4")
    }

    @Test func namedTokensAndDateCodes() {
        #expect(render("Call_{app}_%Y-%m-%d_%H:%M:%S_{counter}") == "Call_Brave Browser_2026-12-28_10-20-30_003")
        #expect(render("{date}_{time}_{source}_{mode}_{id}_{format}") == "2026-12-28_10-20-30_app-mic_manual_A1B2C3D4_m4a")
        #expect(render("%Y_%%_{year}_%y") == "2026_%_2026_26")
    }

    @Test func prefixMigrationAndLiteralNames() {
        #expect(render(RecordingTemplate.fromPrefix("Meeting Notes")) == "Meeting Notes_2026-12-28_10-20-30_A1B2C3D4")
        #expect(render("Messenger call") == "Messenger call")
    }

    @Test func invalidVariablesAndPathSeparators() {
        for bad in ["../a", "/tmp/file", "a\\b", "{unknown}", "%Q", "{date", "%", "a\nb"] {
            #expect(RecordingTemplate.validated(bad) == nil, "\(bad)")
        }
        #expect(render("...") == nil)
        #expect(render("Call_{app}",app:"Browser/Helper: test") == "Call_Browser-Helper- test")
    }

    @Test func expandedNameIsBounded() throws {
        let value = try #require(render("{app}",app:String(repeating:"🎙",count:100)))
        #expect(value.utf8.count <= 180)
        #expect(!value.isEmpty)
    }
}
