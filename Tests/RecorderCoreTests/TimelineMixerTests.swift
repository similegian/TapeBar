import Foundation
import Testing
@testable import RecorderCore

struct TimelineMixerTests {
    @Test func differentStartingTimesKeepBothTracksAligned() throws {
        var mixer = TimelineMixer()
        mixer.insert(StereoBlock(start:100,left:[1,1,1,1],right:[-1,-1,-1,-1]), from:.speaker)
        mixer.insert(StereoBlock(start:102,left:[0.4,0.4,0.4,0.4],right:[0.4,0.4,0.4,0.4]), from:.microphone)
        #expect(mixer.cursor == 100)
        #expect(mixer.latestEnd == 106)
        let bBlock = mixer.take(6)
        let b = try #require(bBlock)
        let expectedL: [Float] = [0.5,0.5,0.7,0.7,0.2,0.2]
        let expectedR: [Float] = [-0.5,-0.5,-0.3,-0.3,0.2,0.2]
        for i in 0..<6 {
            #expect(abs(b.left[i] - expectedL[i]) <= 0.0001)
            #expect(abs(b.right[i] - expectedR[i]) <= 0.0001)
        }
        #expect(mixer.cursor == 106)
    }

    @Test func outOfOrderBlocksAndMissingInput() throws {
        var mixer = TimelineMixer(speakerGain:1,micGain:1)
        mixer.insert(StereoBlock(start:3,left:[0.5,0.5],right:[0.5,0.5]),from:.speaker)
        mixer.insert(StereoBlock(start:0,left:[0.25],right:[0.25]),from:.speaker)
        let bBlock = mixer.take(5)
        let b = try #require(bBlock)
        #expect(b.start == 0)
        #expect(b.left == [0.25,0,0,0.5,0.5])
    }

    @Test func overlappingSameInputIsNotDoubleCountedAndClippingIsBounded() throws {
        var mixer = TimelineMixer(speakerGain:1,micGain:1)
        mixer.insert(StereoBlock(start:0,left:[0.8,0.8],right:[0.8,0.8]),from:.speaker)
        mixer.insert(StereoBlock(start:1,left:[0.6],right:[0.6]),from:.speaker)
        mixer.insert(StereoBlock(start:0,left:[0.5,0],right:[-0.5,0]),from:.microphone)
        let bBlock = mixer.take(2)
        let b = try #require(bBlock)
        #expect(b.left[0] == 1)
        #expect(abs(b.left[1] - 0.6) <= 0.0001)
        #expect(abs(b.right[0] - 0.3) <= 0.0001)
    }

    @Test func skippingACommonPauseKeepsBothInputsAligned() throws {
        var mixer = TimelineMixer(speakerGain:1,micGain:1)
        mixer.insert(StereoBlock(start:0,left:[0.1,0.1],right:[0.1,0.1]),from:.speaker)
        mixer.skip(to:1) // never discards audio that is still waiting
        #expect(mixer.cursor == 0)
        _ = mixer.take(2)
        mixer.skip(to:1000)
        #expect(mixer.cursor == 1000)
        mixer.insert(StereoBlock(start:1002,left:[0.5],right:[0.5]),from:.speaker)
        mixer.insert(StereoBlock(start:1001,left:[0.25,0.25],right:[0.25,0.25]),from:.microphone)
        let taken = mixer.take(3)
        let b = try #require(taken)
        #expect(b.left == [0,0.25,0.75])
    }

    @Test func separateLayoutKeepsEachInputInItsOwnChannel() throws {
        // Gains apply only when the inputs are summed.
        var mixer = TimelineMixer(speakerGain:0.25,micGain:0.25,layout:.separate)
        mixer.insert(StereoBlock(start:0,left:[0.8,0.8,0.8],right:[0.4,0.4,0.4]),from:.speaker)
        mixer.insert(StereoBlock(start:2,left:[0.5,0.5,0.5],right:[0.5,0.5,0.5]),from:.microphone)
        let first = mixer.take(3)
        let a = try #require(first)
        #expect(a.left == [0,0,0.5]) // the microphone alone, silent until it starts
        #expect(a.right.allSatisfy { abs($0 - 0.6) <= 0.0001 })
        // Playback is missing here. The microphone must not fill its channel.
        let second = mixer.take(2)
        let b = try #require(second)
        #expect(b.left == [0.5,0.5])
        #expect(b.right == [0,0])
        mixer.skip(to:1000)
        mixer.insert(StereoBlock(start:1000,left:[2],right:[2]),from:.speaker)
        let third = mixer.take(1)
        let c = try #require(third)
        #expect(c.start == 1000)
        #expect(c.left == [0])
        #expect(c.right == [1])
    }

    @Test func lateFramesAreCountedPerInputButRepeatsAreNot() {
        var mixer = TimelineMixer()
        let zeros = [Float](repeating:0,count:4)
        mixer.insert(StereoBlock(start:0,left:zeros + zeros,right:zeros + zeros),from:.speaker)
        #expect(mixer.take(6) != nil)
        mixer.insert(StereoBlock(start:0,left:zeros,right:zeros),from:.microphone) // all late
        #expect(mixer.lostMic == 4)
        mixer.insert(StereoBlock(start:4,left:zeros,right:zeros),from:.microphone) // half late
        #expect(mixer.lostMic == 6)
        mixer.insert(StereoBlock(start:4,left:zeros,right:zeros),from:.microphone) // a repeat
        mixer.insert(StereoBlock(start:8,left:zeros,right:zeros),from:.microphone) // in time
        #expect(mixer.lostMic == 6)
        mixer.insert(StereoBlock(start:2,left:zeros,right:zeros),from:.speaker) // a repeat
        #expect(mixer.lostSpeaker == 0)
    }

    @Test func oldFramesCannotModifyAlreadyWrittenOutput() throws {
        var mixer = TimelineMixer(speakerGain:1,micGain:1)
        mixer.insert(StereoBlock(start:0,left:[1,1,0.5,0.25],right:[1,1,0.5,0.25]),from:.speaker)
        #expect(mixer.take(2) != nil)
        mixer.insert(StereoBlock(start:0,left:[-1,-1],right:[-1,-1]),from:.microphone)
        let bBlock = mixer.take(2)
        let b = try #require(bBlock)
        #expect(b.start == 2)
        #expect(b.left == [0.5,0.25])
    }
}
