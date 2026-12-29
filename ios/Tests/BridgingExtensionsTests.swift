import Testing
@testable import Mumbo

struct UserTests {
    @Test func isIdentifiedBySession() {
        #expect(User(session: 7, name: "Frend", channelId: 1).id == 7)
    }

    @Test func startsNeitherMutedNorDeafened() {
        let user = User(session: 1, name: "Frend", channelId: 1)
        #expect(!user.isMuted)
        #expect(!user.isDeafened)
    }

    /// Either the server or the user can mute; both count.
    @Test(arguments: [(true, false), (false, true), (true, true)])
    func isMutedByServerOrSelf(mute: Bool, selfMute: Bool) {
        let user = User(session: 1, name: "Frend", channelId: 1, mute: mute, selfMute: selfMute)
        #expect(user.isMuted)
        #expect(!user.isDeafened)
    }

    @Test(arguments: [(true, false), (false, true), (true, true)])
    func isDeafenedByServerOrSelf(deaf: Bool, selfDeaf: Bool) {
        let user = User(session: 1, name: "Frend", channelId: 1, deaf: deaf, selfDeaf: selfDeaf)
        #expect(user.isDeafened)
    }

    /// The server mutes you and you deafen yourself, or the reverse.
    @Test(arguments: [(true, false), (false, true)])
    func canBeMutedAndDeafenedByDifferentSides(byServer: Bool, bySelf: Bool) {
        let user = User(
            session: 1, name: "Frend", channelId: 1,
            mute: byServer, deaf: bySelf, selfMute: bySelf, selfDeaf: byServer
        )
        #expect(user.isMuted)
        #expect(user.isDeafened)
    }
}

struct ChannelTests {
    @Test func isIdentifiedByChannelId() {
        #expect(Channel(channelId: 3, parent: 0, name: "AFK", description: "").id == 3)
    }
}
