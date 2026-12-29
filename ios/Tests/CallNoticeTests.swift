import Testing
@testable import Mumbo

struct CallNoticeTests {
    private func notice(_ change: (inout User) -> Void = { _ in }) -> CallNotice? {
        var me = user(1, isMe: true)
        change(&me)
        return CallNotice(me: me)
    }

    @Test func showsWhatTheServerDidToUs() {
        #expect(notice { $0.mute = true } == .mutedByServer)
        #expect(notice { $0.mute = true; $0.deaf = true } == .deafenedByServer) // which mutes too
    }

    @Test func saysNothingAboutWhatWeDidOurselves() {
        #expect(notice() == nil)
        #expect(notice { $0.selfMute = true; $0.selfDeaf = true } == nil)
    }
}
