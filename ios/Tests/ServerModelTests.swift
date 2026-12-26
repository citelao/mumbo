import Testing
@testable import Mumbo

@MainActor
struct ServerModelTests {
    let server = FakeServer()
    let model: ServerModel

    init() {
        model = ServerModel(recentServers: RecentServers(defaults: emptyDefaults()), openSession: server.open)
    }

    @Test func connectingShowsTheServersContents() async {
        server.session.fakeUsers = [user(2), user(1)]
        await model.connect(login)

        #expect(model.connection?.serverName == "example.com")
        #expect(model.connection?.users.map(\.session) == [1, 2])
        #expect(model.connection?.channels.map(\.channelId) == [0])
    }

    @Test func failingToConnectSaysWhyUntilDismissed() async {
        server.duringConnect = { _ in throw SessionError.Rejected(reason: "Wrong password") }
        await model.connect(login)

        #expect(model.state.failureMessage == "Wrong password")
        #expect(model.state.connectingTo == nil)
        #expect(!model.wasDropped) // the form shows it, not the alert

        model.dismissFailure()
        #expect(model.state.failureMessage == nil)
    }

    @Test func changesUpdateUsers() async {
        await model.connect(login)
        server.session.fakeUsers = [user(1), user(2)]
        server.listeners[0].changed()
        await deliverEvents()

        #expect(model.connection?.users.map(\.session) == [1, 2])
    }

    @Test func changesWhileConnectingAreHarmless() async {
        server.duringConnect = { listener in
            listener.changed()
            await deliverEvents()
        }
        await model.connect(login)

        #expect(model.connection?.users.map(\.session) == [1])
    }

    @Test(arguments: [("Kicked", "Kicked"), (nil, "The server closed the connection.")] as [(String?, String)])
    func beingDroppedSaysWhyUntilDismissed(reason: String?, shown: String) async {
        await model.connect(login)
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

        await model.connect(login)
        #expect(model.state.failureMessage == "Kicked")
    }

    @Test func disconnectingIsNotADrop() async {
        await model.connect(login)
        model.disconnect()
        #expect(server.session.isDisconnected)

        server.listeners[0].ended(reason: nil)
        await deliverEvents()

        #expect(model.connection == nil)
        #expect(!model.wasDropped)
    }

    @Test func anOldConnectionEndingDoesNotAffectTheNewOne() async {
        await model.connect(login)
        model.disconnect()
        await model.connect(login)
        server.listeners[0].ended(reason: nil)
        await deliverEvents()

        #expect(model.connection != nil)
        #expect(!model.wasDropped)
    }

    /// Or we'd stay on the server: Rust disconnects once Swift lets go.
    @Test func lettingGoOfTheModelLetsGoOfTheSession() async {
        weak var session: FakeSession?
        var listener: (any SessionListener)? // Rust holds on to this
        do {
            let model = ServerModel(recentServers: RecentServers(defaults: emptyDefaults())) { _, l in
                let fake = FakeSession()
                session = fake
                listener = l
                return fake
            }
            await model.connect(login)
            #expect(session != nil)
        }
        #expect(listener != nil)
        #expect(session == nil)
    }

    @Test func onlyRemembersServersThatWorked() async {
        server.duringConnect = { _ in throw SessionError.Rejected(reason: "Wrong password") }
        await model.connect(login)
        #expect(model.recentServers.servers.isEmpty)

        server.duringConnect = { _ in }
        await model.connect(login)
        #expect(model.recentServers.servers == [KnownServer(login)])
    }

    @Test func saysWhichServerItsConnectingTo() async {
        var during: ServerLogin?
        server.duringConnect = { _ in during = model.state.connectingTo }
        await model.connect(login)

        #expect(during == login)
        #expect(model.state.connectingTo == nil)
    }

    @Test func recentServersConnectWithTheSavedLogin() async {
        let saved = KnownServer(host: "a.com", port: 1234, password: "secret", username: "Ben")
        await model.connect(ServerLogin(saved))
        #expect(server.logins == [ServerLogin(server: "a.com", port: 1234, password: "secret", username: "Ben")])
    }

    @Test func fixingAFailureClearsItAndUpdatesTheServer() async {
        await model.connect(login)
        model.disconnect()
        server.duringConnect = { _ in throw SessionError.Rejected(reason: "Wrong password") }
        await model.connect(login)
        #expect(model.recentServers.servers == [KnownServer(login)]) // failing doesn't forget it

        var failureDuringRetry: String?
        server.duringConnect = { _ in failureDuringRetry = model.state.failureMessage }
        var fixed = login
        fixed.password = "new"
        await model.connect(fixed)

        #expect(failureDuringRetry == nil)
        #expect(model.connection != nil)
        #expect(model.recentServers.servers == [KnownServer(fixed)])
    }

    @Test func dismissingAFailureLeavesAConnectionAlone() async {
        await model.connect(login)
        model.dismissFailure()
        #expect(model.connection != nil)
    }

    @Test func canReconnectAfterBeingDropped() async {
        await model.connect(login)
        server.listeners[0].ended(reason: "Kicked")
        await deliverEvents()
        await model.connect(login)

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
    private(set) var logins: [ServerLogin] = []
    var duringConnect: (any SessionListener) async throws -> Void = { _ in }

    func open(_ login: ServerLogin, listener: any SessionListener) async throws -> any SessionProtocol {
        listeners.append(listener)
        logins.append(login)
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
