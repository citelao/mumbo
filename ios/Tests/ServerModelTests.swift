import Testing
@testable import Mumbo

@MainActor
struct ServerModelTests {
    let server = FakeServer()
    let model: ServerModel

    init() {
        model = ServerModel(openSession: server.open)
    }

    @Test func connectingShowsTheServersContents() async throws {
        server.session.fakeUsers = [user(2), user(1)]
        try await model.connect(login)

        #expect(model.connection?.serverName == "example.com")
        #expect(model.connection?.users.map(\.session) == [1, 2])
        #expect(model.connection?.channels.map(\.channelId) == [0])
    }

    @Test func failingToConnectThrowsAndStaysDisconnected() async {
        server.duringConnect = { _ in throw SessionError.Rejected(reason: "Wrong password") }

        await #expect(throws: SessionError.Rejected(reason: "Wrong password")) {
            try await model.connect(login)
        }
        #expect(model.connection == nil) // the form shows it, not the alert
    }

    @Test func changesUpdateUsers() async throws {
        try await model.connect(login)
        server.session.fakeUsers = [user(1), user(2)]
        server.listeners[0].changed()
        await deliverEvents()

        #expect(model.connection?.users.map(\.session) == [1, 2])
    }

    @Test func changesWhileConnectingAreHarmless() async throws {
        server.duringConnect = { listener in
            listener.changed()
            await deliverEvents()
        }
        try await model.connect(login)

        #expect(model.connection?.users.map(\.session) == [1])
    }

    @Test(arguments: [("Kicked", "Kicked"), (nil, "The server closed the connection.")] as [(String?, String)])
    func beingDroppedSaysWhyUntilDismissed(reason: String?, shown: String) async throws {
        try await model.connect(login)
        server.listeners[0].ended(reason: reason)
        await deliverEvents()

        #expect(model.wasDropped)
        #expect(model.connection?.endReason == shown)

        model.wasDropped = false
        #expect(model.connection == nil)
    }

    @Test func beingDroppedWhileConnectingFailsTheConnection() async {
        server.duringConnect = { listener in
            listener.ended(reason: "Kicked")
            await deliverEvents()
        }

        await #expect(throws: SessionError.Failed(reason: "Kicked")) {
            try await model.connect(login)
        }
        #expect(model.connection == nil)
    }

    @Test func disconnectingIsNotADrop() async throws {
        try await model.connect(login)
        model.disconnect()
        #expect(server.session.isDisconnected)

        server.listeners[0].ended(reason: nil)
        await deliverEvents()

        #expect(model.connection == nil)
        #expect(!model.wasDropped)
    }

    @Test func anOldConnectionEndingDoesNotAffectTheNewOne() async throws {
        try await model.connect(login)
        model.disconnect()
        try await model.connect(login)
        server.listeners[0].ended(reason: nil)
        await deliverEvents()

        #expect(model.connection != nil)
        #expect(!model.wasDropped)
    }

    /// Or we'd stay on the server: Rust disconnects once Swift lets go.
    @Test func lettingGoOfTheModelLetsGoOfTheSession() async throws {
        weak var session: FakeSession?
        var listener: (any SessionListener)? // Rust holds on to this
        do {
            let model = ServerModel { _, l in
                let fake = FakeSession()
                session = fake
                listener = l
                return fake
            }
            try await model.connect(login)
            #expect(session != nil)
        }
        #expect(listener != nil)
        #expect(session == nil)
    }

    @Test func canReconnectAfterBeingDropped() async throws {
        try await model.connect(login)
        server.listeners[0].ended(reason: "Kicked")
        await deliverEvents()
        try await model.connect(login)

        #expect(model.connection != nil)
        #expect(!model.wasDropped)
    }
}

private let login = ServerLogin(server: "example.com", port: nil, password: nil, username: "Ben")

private func user(_ session: UInt32) -> User {
    User(session: session, name: "Frend", channelId: 0)
}

/// Events hop to the main thread in order, so one queued now runs after them.
@MainActor private func deliverEvents() async {
    await Task { @MainActor in }.value
}

@MainActor
final class FakeServer {
    let session = FakeSession()
    /// One per connection, oldest first.
    private(set) var listeners: [any SessionListener] = []
    var duringConnect: (any SessionListener) async throws -> Void = { _ in }

    func open(_ login: ServerLogin, listener: any SessionListener) async throws -> any SessionProtocol {
        listeners.append(listener)
        try await duringConnect(listener)
        return session
    }
}

/// Only used from the main thread.
final class FakeSession: SessionProtocol, @unchecked Sendable {
    var fakeUsers = [user(1)]
    private(set) var isDisconnected = false

    func users() -> [User] { fakeUsers }
    func channels() -> [Channel] { [Channel(channelId: 0, parent: nil, name: "Root", description: "")] }
    func disconnect() { isDisconnected = true }
}
