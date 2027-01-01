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
        server.session.fakeMessages = [message("Welcome!", from: nil)]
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
        server.session.fakeMessages = [message("Welcome!", from: nil)]
        server.duringConnect = { listener in
            listener.messagesReceived()
            await deliverEvents()
        }
        await model.join(login)
        #expect(model.connection?.messages.count == 1)
    }
}

struct MessageTests {
    @Test func namesTheSender() {
        #expect(message("hi", from: frend).senderName == "Frend")
        #expect(message("hi", from: Person(name: nil, isMe: false)).senderName == "Unknown")
        #expect(message("hi", from: nil).senderName == "Server")
    }
}

let me = Person(name: "Ben", isMe: true)
let frend = Person(name: "Frend", isMe: false)

func message(_ text: String, from sender: Person? = frend) -> Message {
    Message(time: .now, sender: sender, text: text)
}
