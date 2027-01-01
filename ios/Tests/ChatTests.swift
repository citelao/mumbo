import Foundation
import Testing
@testable import Mumbo

@MainActor
struct ChatTests {
    let server = FakeServer()
    let phone = FakePhone()
    let model: ServerModel

    init() {
        model = ServerModel(
            recentServers: .empty(), openSession: server.open, makePlayer: server.makePlayer,
            systemCall: phone.systemCall, askForMicrophone: server.askForMicrophone)
    }

    /// Adds a message to the server and tells the app, as Rust does.
    private func receive(_ message: Message) async {
        server.session.fakeMessages.append(message)
        server.listeners[0].messagesReceived()
        await deliverEvents()
    }

    @Test func showsMessagesAsTheyArrive() async {
        server.session.fakeMessages = [message("Welcome!", from: .server)]
        await model.join(login)
        #expect(model.connection?.messages == server.session.fakeMessages)

        await receive(message("one"))
        await receive(message("two"))
        #expect(model.connection?.messages.count == 3)
        #expect(model.connection?.messages == server.session.fakeMessages)
    }

    /// People start and stop talking all the time, so this would copy every message's images each time.
    @Test func otherChangesDoNotReadMessages() async {
        await model.join(login)
        let reads = server.session.messageReads
        server.listeners[0].changed()
        await deliverEvents()
        #expect(server.session.messageReads == reads)
    }

    @Test func messagesWhileConnectingAreShownOnce() async {
        server.session.fakeMessages = [message("Welcome!", from: .server)]
        server.duringConnect = { listener in
            listener.messagesReceived()
            await deliverEvents()
        }
        await model.join(login)
        #expect(model.connection?.messages.count == 1)
    }
}

struct SenderTests {
    @Test func namesTheSender() {
        #expect(frend.displayName == "Frend")
        #expect(Sender.unknown.displayName == "Unknown")
        #expect(Sender.server.displayName == "Server")
    }

    /// Or their messages would stop sharing a header whenever they talk, mute or move.
    @Test func peopleAreTheSameAfterTheyChange() {
        let moved = Sender.user(user: User(session: 2, name: "Frend", channelId: 1, isSpeaking: true))
        #expect(frend != moved)
        #expect(frend.isSame(as: moved))
        #expect(!frend.isSame(as: .user(user: user(3))))
        #expect(!frend.isSame(as: .server))
        #expect(Sender.server.isSame(as: .server))
    }
}

@MainActor
struct AudienceTests {
    let me = user(1, isMe: true)
    let other = user(2)

    @Test func saysWhoCanSeePrivateMessages() {
        #expect(PrivacyLabel(recipients: [me]).text == "Only you")
        #expect(PrivacyLabel(recipients: [other]).text == "To Frend")
        #expect(PrivacyLabel(recipients: [me, other]).text == "To you and Frend")
    }

    @Test func peopleAreTheSameAfterTheyChange() {
        let moved = User(session: 2, name: "Frend", channelId: 1)
        #expect(Audience.direct(recipients: [other]).isSame(as: .direct(recipients: [moved])))
        #expect(!Audience.direct(recipients: [other]).isSame(as: .direct(recipients: [me])))
        #expect(!Audience.direct(recipients: [me]).isSame(as: .channel))
    }
}

struct MessageTests {
    @Test func joinsTextAndLinksBetweenImages() throws {
        var message = message("see ")
        message.pieces += [
            .text(text: "this", link: "https://example.com/?a=1"), .image, .text(text: "after", link: nil)
        ]
        let parts = message.parts
        try #require(parts.count == 3)
        guard case .text(let text) = parts[0], case .image = parts[1], case .text(let after) = parts[2] else {
            Issue.record("wrong parts: \(parts)")
            return
        }
        #expect(String(text.characters) == "see this")
        #expect(text.runs.map(\.link) == [nil, URL(string: "https://example.com/?a=1")])
        #expect(String(after.characters) == "after")
    }
}

let frend = Sender.user(user: user(2))

func message(_ text: String, from sender: Sender = frend, to audience: Audience = .channel) -> Message {
    Message(time: .now, sender: sender, audience: audience, pieces: [.text(text: text, link: nil)])
}
