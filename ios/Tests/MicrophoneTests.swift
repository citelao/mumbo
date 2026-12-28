import Foundation
import Testing
@testable import Mumbo

struct MicrophoneTests {
    /// Without this, iOS closes the app instead of asking.
    @Test func explainsWhyItNeedsTheMicrophone() {
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil)
    }

    /// The system gives us whatever size it likes.
    @Test func splitsSoundIntoFramesWithoutLosingAny() {
        var frames: [[Float]] = []
        let microphone = Microphone { frames.append($0) }
        let sound = (0..<1500).map(Float.init)

        microphone.add(Array(sound[..<300]))
        #expect(frames.isEmpty)
        microphone.add(Array(sound[300..<600]))
        #expect(frames.count == 1)
        microphone.add(Array(sound[600...]))

        #expect(frames.map(\.count) == [480, 480, 480])
        #expect(Array(frames.joined()) == Array(sound[..<1440]))
    }
}
