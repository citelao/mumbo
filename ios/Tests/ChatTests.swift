import Foundation
import Testing
import UIKit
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

    @Test func onlyOtherPeoplesNewMessagesAreUnread() async {
        server.session.fakeMessages = [message("Welcome!", from: nil)]
        await model.join(login)
        await receive(message("hi", from: me))
        #expect(model.connection?.hasUnreadMessages == false)

        await receive(message("hello"))
        await receive(message("hi again", from: me))
        #expect(model.connection?.hasUnreadMessages == true)

        model.connection?.markMessagesRead()
        #expect(model.connection?.hasUnreadMessages == false)
    }

    @Test func sendsMessagesOrSaysWhyNot() async throws {
        await model.join(login)
        try model.connection?.sendMessage("1 < 2")
        #expect(server.session.sent == ["1 < 2"]) // Rust escapes it
        #expect(model.connection?.messages == []) // until it's on its way

        server.session.sendError = .Failed(reason: "This message is too long to send")
        #expect(throws: SessionError.Failed(reason: "This message is too long to send")) {
            try model.connection?.sendMessage("too long")
        }
    }

    @Test func sendsImagesOrSaysWhyNot() async throws {
        await model.join(login)
        try await model.connection?.sendImage(Data([1]))
        #expect(server.session.sentImages == [Data([1])])

        server.session.sendError = .Failed(reason: "This image is too large to send")
        await #expect(throws: SessionError.Failed(reason: "This image is too large to send")) {
            try await model.connection?.sendImage(Data([2]))
        }
    }
}

struct MessageTests {
    @Test func namesTheSender() {
        #expect(message("hi", from: frend).senderName == "Frend")
        #expect(message("hi", from: Person(name: nil, isMe: false)).senderName == "Unknown")
        #expect(message("hi", from: nil).senderName == "Server")
    }

    @Test func saysWhoCanSeePrivateMessages() {
        #expect(message("hi").privacy == nil)
        #expect(message("hi", to: [me]).privacy == "Only you")
        #expect(message("hi", from: me, to: [frend]).privacy == "To Frend")
        #expect(message("hi", to: [me, Person(name: nil, isMe: false)]).privacy == "To you & Unknown")
    }

    @Test func joinsTextAndLinksBetweenImages() throws {
        var message = message("see ")
        message.pieces += [
            .text(text: "this", link: "https://example.com/?a=1"), .image(data: Data([1]), width: 4, height: 3),
            .text(text: "after", link: nil), .hiddenImage
        ]
        let parts = message.parts
        try #require(parts.count == 4)
        guard case .text(let text) = parts[0], case .image(let data, let size) = parts[1],
            case .text(let after) = parts[2], case .hiddenImage = parts[3]
        else {
            Issue.record("wrong parts: \(parts)")
            return
        }
        #expect(String(text.characters) == "see this")
        #expect(text.runs.map(\.link) == [nil, URL(string: "https://example.com/?a=1")])
        #expect(data == Data([1]))
        #expect(size == CGSize(width: 4, height: 3))
        #expect(String(after.characters) == "after")
    }
}

struct ImageDecoderTests {
    private func png(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
            .pngData { $0.fill(CGRect(x: 0, y: 0, width: width, height: height)) }
    }

    @Test func shrinksHugeImages() async {
        #expect(await ImageDecoder.shared.decode(png(width: 40, height: 30))?.size == CGSize(width: 40, height: 30))
        #expect(await ImageDecoder.shared.decode(png(width: 3200, height: 200))?.size == CGSize(width: 1600, height: 100))
    }

    @Test func brokenImagesAreNil() async {
        #expect(await ImageDecoder.shared.decode(Data()) == nil)
        #expect(await ImageDecoder.shared.decode(Data("nonsense".utf8)) == nil)
        #expect(await ImageDecoder.shared.decode(png(width: 40, height: 30).prefix(40)) == nil)
    }
}

let me = Person(name: "Ben", isMe: true)
let frend = Person(name: "Frend", isMe: false)

func message(_ text: String, from sender: Person? = frend, to recipients: [Person] = []) -> Message {
    Message(time: .now, sender: sender, recipients: recipients, pieces: [.text(text: text, link: nil)])
}
