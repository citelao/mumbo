// Stand-in server contents, for previews.

extension User {
    static let mocks = [
        User(session: 1, name: "Ben", channelId: 1, isMe: true),
        User(session: 2, name: "Frend", channelId: 1, isSpeaking: true),
        User(session: 3, name: "Quiet Frend", channelId: 1, mute: true),
        User(session: 4, name: "Another Frend With A Really Long Name So Long Indeed That It Wraps", channelId: 2, selfMute: true),
        User(session: 5, name: "Chatty Frend", channelId: 2, isSpeaking: true),
        User(session: 6, name: "Sleepy Frend", channelId: 3, mute: true, deaf: true)
    ]
}

extension Channel {
    static let mocks = [
        Channel(channelId: 0, parent: nil, name: "Root", description: ""),
        Channel(channelId: 1, parent: 0, name: "Games", description: ""),
        Channel(channelId: 2, parent: 1, name: "Team A", description: ""),
        Channel(channelId: 3, parent: 0, name: "AFK", description: "")
    ]
}
