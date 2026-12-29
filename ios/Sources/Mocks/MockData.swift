import UIKit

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

#if DEBUG
extension Message {
    static var mocks: [Message] {
        func ago(_ minutes: Double) -> Date { .now.addingTimeInterval(-minutes * 60) }
        let me = Person(name: "Ben", isMe: true)
        let frend = Person(name: "Frend", isMe: false)
        let quietFrend = Person(name: "Quiet Frend", isMe: false)
        let chattyFrend = Person(name: "Chatty Frend", isMe: false)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 260)).pngData { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 260))
            UIColor.systemYellow.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 250, y: 40, width: 90, height: 90))
        }

        return [
            Message(time: ago(42), sender: nil, recipients: [], pieces: [
                .text(text: "Welcome to WarmItUp! Be nice.", link: nil)
            ]),
            Message(time: ago(30), sender: frend, recipients: [], pieces: [
                .text(text: "anyone on tonight?", link: nil)
            ]),
            Message(time: ago(29), sender: frend, recipients: [], pieces: [
                .text(text: "I have an hour, maybe two if I skip dinner, which I am strongly considering", link: nil)
            ]),
            Message(time: ago(27), sender: me, recipients: [], pieces: [
                .text(text: "yes! give me ten minutes", link: nil)
            ]),
            Message(time: ago(12), sender: quietFrend, recipients: [], pieces: [
                .text(text: "my mic is broken so I'm just typing", link: nil),
                .image(data: picture, width: 400, height: 260),
                .hiddenImage
            ]),
            Message(time: ago(5), sender: chattyFrend, recipients: [me], pieces: [
                .text(text: "psst, come to Team A", link: nil)
            ]),
            Message(time: ago(4), sender: me, recipients: [chattyFrend, Person(name: nil, isMe: false)], pieces: [
                .text(text: "in a minute", link: nil)
            ]),
            Message(time: ago(1), sender: frend, recipients: [], pieces: [
                .text(text: "new version is out: ", link: nil),
                .text(text: "mumble.info", link: "https://www.mumble.info")
            ])
        ]
    }
}
#endif
