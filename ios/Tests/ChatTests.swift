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

    @Test func newMessagesAreUnreadUnlessTheyAreOurs() async {
        server.session.fakeMessages = [message("Welcome!", from: .server)]
        await model.join(login)
        await receive(message("hi", from: me))
        #expect(model.connection?.hasUnreadMessages == false)

        await receive(message("hello"))
        await receive(message("hi again", from: me))
        #expect(model.connection?.hasUnreadMessages == true)

        model.connection?.markMessagesRead()
        #expect(model.connection?.hasUnreadMessages == false)

        await receive(message("Restarting soon", from: .server))
        #expect(model.connection?.hasUnreadMessages == true)
    }

    @Test func sendsMessagesOrSaysWhyNot() async throws {
        await model.join(login)
        try model.connection?.sendMessage("1 < 2")
        #expect(server.session.sent == ["1 &lt; 2"])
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

struct XHTMLTests {
    @Test(arguments: [
        ("hello 👋🏽 é", "hello 👋🏽 é"),
        ("1 < 2 && 3 > 2", "1 &lt; 2 &amp;&amp; 3 &gt; 2"),
        ("<img src=\"x\"> it's", "&lt;img src=&quot;x&quot;&gt; it's"),
        ("&lt;", "&amp;lt;"),
        ("<\u{301}b>", "&lt;\u{301}b&gt;"),
        ("one\ntwo\r\n\nfour", "one<br />two<br /><br />four")
    ])
    func escapesWhatHTMLWouldMisread(typed: String, sent: String) {
        #expect(xhtml(fromPlainText: typed) == sent)
    }

    @Test(arguments: [
        ("see http://a.example/?b=1&c=2, ok?",
         "see <a href=\"http://a.example/?b=1&amp;c=2\">http://a.example/?b=1&amp;c=2</a>, ok?"),
        ("https://a.example.\n(https://b.example/b)",
         "<a href=\"https://a.example\">https://a.example</a>.<br />"
            + "(<a href=\"https://b.example/b\">https://b.example/b</a>)"),
        ("https://a.example\"onclick=\"x", "<a href=\"https://a.example\">https://a.example</a>&quot;onclick=&quot;x"),
        ("me@a.example", "<a href=\"mailto:me@a.example\">me@a.example</a>"),
        // Whoever gets it decides whether to open it.
        ("steam://run/1", "<a href=\"steam://run/1\">steam://run/1</a>")
    ])
    func linksAddresses(typed: String, sent: String) {
        #expect(xhtml(fromPlainText: typed) == sent)
    }

    @Test func linksWebsitesWithoutAScheme() {
        let sent = xhtml(fromPlainText: "try example.com/a.")
        // iOS chooses between http and https.
        #expect(sent.replacing("https:", with: "http:") == "try <a href=\"http://example.com/a\">example.com/a</a>.")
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

struct TextSpanTests {
    @Test func linksOnlyTheirOwnText() {
        let text = AttributedString([
            TextSpan(text: "see "), TextSpan(text: "this", link: "https://example.com/?a=1")
        ])
        #expect(String(text.characters) == "see this")
        #expect(text.runs.map(\.link) == [nil, URL(string: "https://example.com/?a=1")])
    }
}

struct ImageFileTests {
    @Test func hasASize() {
        #expect(ImageFile(data: Data([1]), width: 4, height: 3).size == CGSize(width: 4, height: 3))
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

struct OriginalImageTests {
    private let picture = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 3))

    @Test func copiesTheOriginalFile() throws {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }

        let png = picture.pngData { _ in }
        try #require(OriginalImage(png)).copy(to: pasteboard)
        #expect(pasteboard.data(forPasteboardType: "public.png") == png)

        let jpeg = picture.jpegData(withCompressionQuality: 0.5) { _ in }
        try #require(OriginalImage(jpeg)).copy(to: pasteboard)
        #expect(pasteboard.data(forPasteboardType: "public.jpeg") == jpeg)
    }

    @Test func otherFilesAreNotImages() {
        #expect(OriginalImage(Data("nonsense".utf8)) == nil)
    }
}

let me = Sender.user(user: user(1, isMe: true))
let frend = Sender.user(user: user(2))

func message(_ text: String, from sender: Sender = frend, to audience: Audience = .channel) -> Message {
    Message(time: .now, sender: sender, audience: audience, blocks: [.text(spans: [TextSpan(text: text)])])
}
