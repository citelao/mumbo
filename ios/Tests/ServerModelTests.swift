import Foundation
import Testing
@testable import Mumbo

@MainActor
struct ServerModelTests {
    let server = FakeServer()
    let phone = FakePhone()
    let model: ServerModel

    init() {
        model = ServerModel(
            recentServers: .empty(), openSession: server.open, makePlayer: server.makePlayer,
            systemCall: phone.systemCall, askForMicrophone: server.askForMicrophone)
    }

    @Test func connectingShowsTheServersContents() async {
        server.session.fakeUsers = [user(2), user(1)]
        await model.join(login)

        #expect(model.connection?.serverName == "example.com")
        #expect(model.connection?.users.map(\.session) == [1, 2])
        #expect(model.connection?.channels.map(\.channelId) == [0])
    }

    @Test func failingToConnectSaysWhyUntilDismissed() async {
        server.duringConnect = { _ in throw SessionError.Rejected(reason: "Wrong password") }
        await model.join(login)

        #expect(model.state.failureMessage == "Wrong password")
        #expect(model.state.connectingTo == nil)
        #expect(!model.wasDropped) // the form shows it, not the alert

        model.dismissFailure()
        #expect(model.state.failureMessage == nil)
    }

    @Test func changesUpdateUsers() async {
        await model.join(login)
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
        await model.join(login)

        #expect(model.connection?.users.map(\.session) == [1])
    }

    @Test(arguments: [("Kicked", "Kicked"), (nil, "The server closed the connection.")] as [(String?, String)])
    func beingDroppedSaysWhyUntilDismissed(reason: String?, shown: String) async {
        await model.join(login)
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

        await model.join(login)
        #expect(model.state.failureMessage == "Kicked")
    }

    @Test func disconnectingIsNotADrop() async {
        await model.join(login)
        model.disconnect()
        #expect(server.session.isDisconnected)

        server.listeners[0].ended(reason: nil)
        await deliverEvents()

        #expect(model.connection == nil)
        #expect(!model.wasDropped)
    }

    @Test func anOldConnectionEndingDoesNotAffectTheNewOne() async {
        await model.join(login)
        model.disconnect()
        await model.join(login)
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
            let openSession: OpenSession = { _, l in
                let fake = FakeSession()
                session = fake
                listener = l
                return fake
            }
            let model = ServerModel(
                recentServers: .empty(), openSession: openSession, makePlayer: server.makePlayer,
                systemCall: phone.systemCall, askForMicrophone: server.askForMicrophone)
            await model.join(login)
            #expect(session != nil)
        }
        #expect(listener != nil)
        #expect(session == nil)
    }

    /// Or the prompt would leave us half joined.
    @Test func asksForTheMicrophoneBeforeConnecting() async {
        await model.join(login)
        #expect(server.loginsWhenAsked == 0)
        #expect(server.logins.count == 1)
    }

    /// `fakeUsers` stays as it was, like a server that hasn't replied yet.
    @Test func mutingShowsBeforeTheServerConfirms() async {
        server.session.fakeUsers = [user(1, isMe: true), user(2)]
        await model.join(login)
        #expect(model.connection?.isSelfMuted == false)

        model.connection?.toggleMute()
        await deliverEvents()
        #expect(model.connection?.isSelfMuted == true)
        #expect(model.connection?.users.map(\.isMuted) == [true, false])

        model.connection?.toggleMute()
        await deliverEvents()
        #expect(model.connection?.isSelfMuted == false)
        #expect(model.connection?.users.map(\.isMuted) == [false, false])
    }

    @Test func deafeningShowsBeforeTheServerConfirms() async {
        server.session.fakeUsers = [user(1, isMe: true), user(2)]
        await model.join(login)

        model.connection?.toggleDeafen()
        #expect(model.connection?.isSelfDeafened == true)
        #expect(model.connection?.users.map(\.isDeafened) == [true, false])

        model.connection?.toggleDeafen()
        #expect(model.connection?.isSelfDeafened == false)
        #expect(model.connection?.users.map(\.isDeafened) == [false, false])
    }

    @Test func undoingOurMuteLeavesTheServersMute() async {
        var me = user(1, isMe: true)
        me.mute = true
        server.session.fakeUsers = [me]
        server.canSpeak = false // so we join muted
        await model.join(login)

        model.connection?.toggleMute()
        await deliverEvents()
        #expect(model.connection?.isSelfMuted == false)
        #expect(model.connection?.users.map(\.isMuted) == [true])
    }

    @Test func failingToMuteOrDeafenChangesNothing() async {
        server.session.fakeUsers = [user(1, isMe: true)]
        await model.join(login)
        server.session.muteError = SessionError.Failed(reason: "Disconnected")
        model.connection?.toggleMute()
        await deliverEvents()
        model.connection?.toggleDeafen()

        #expect(model.connection?.isSelfMuted == false)
        #expect(model.connection?.isSelfDeafened == false)
        #expect(model.connection?.users.map(\.isMuted) == [false])
    }

    @Test func playsVoicesUntilDisconnecting() async {
        await model.join(login)
        #expect(server.players.map(\.isPlaying) == [true])

        model.disconnect()
        await deliverEvents()
        #expect(server.players.map(\.isPlaying) == [false])
    }

    @Test func playsSoundsWhenAnyoneJoinsOrLeaves() async {
        await model.join(login)
        #expect(server.players.map(\.sounds) == [[.join]]) // us

        server.listeners[0].userJoined()
        await deliverEvents()
        server.listeners[0].userLeft()
        await deliverEvents()
        #expect(server.players.map(\.sounds) == [[.join, .join, .leave]])
    }

    @Test func onlyPlaysOurJoinOnce() async {
        await model.join(login)
        await phone.activateAudio() // as after a phone call
        server.players.last?.onOutputChange()
        await deliverEvents()
        #expect(server.players.map(\.sounds) == [[.join], [], []])
    }

    @Test func playsNoSoundsAfterBeingDropped() async {
        await model.join(login)
        server.listeners[0].ended(reason: "Kicked")
        await deliverEvents()
        server.listeners[0].userLeft()
        await deliverEvents()
        #expect(server.players.map(\.sounds) == [[.join, .leave]]) // only ours
    }

    enum Leaving: CaseIterable { case disconnecting, beingDropped, justConnectingElsewhere }

    /// With the real player, so this would also catch one that carries on after `stop`.
    @Test(.timeLimit(.minutes(1)), arguments: Leaving.allCases, ["example.com", "other.example.com"])
    func connectingAgainOnlyPlaysTheNewSession(after leaving: Leaving, to nextServer: String) async {
        let model = ServerModel(
            recentServers: .empty(), openSession: server.open,
            makePlayer: { session, onError, onOutputChange in
                // No microphone, as that needs a real call.
                VoicePlayer(nextAudio: { try session.nextAudio() }, onError: onError, onOutputChange: onOutputChange)
            },
            systemCall: phone.systemCall, askForMicrophone: server.askForMicrophone)
        let old = server.session
        await model.join(login)
        await old.voices.waitForAsks(10)

        switch leaving {
        case .disconnecting: model.disconnect()
        case .beingDropped:
            server.listeners[0].ended(reason: "Kicked")
            await deliverEvents()
        case .justConnectingElsewhere: break
        }
        server.session = FakeSession()
        var next = login
        next.server = nextServer
        await model.join(next)

        #expect(old.isDisconnected)
        let oldAsks = old.voices.asked
        await server.session.voices.waitForAsks(10)
        #expect(old.voices.asked == oldAsks)
        #expect(!server.session.isDisconnected)
        #expect(model.connection?.serverName == nextServer)
        model.disconnect()
    }

    @Test func beingDroppedStopsPlaying() async {
        await model.join(login)
        server.listeners[0].ended(reason: "Kicked")
        await deliverEvents()

        #expect(server.players.map(\.isPlaying) == [false])
    }

    @Test func failingToStartPlayingLeavesTheServerAndSaysWhy() async {
        server.startPlaying = { throw SessionError.Failed(reason: "No speaker") }
        await model.join(login)

        #expect(model.shownReason == "Couldn't play voices: No speaker")
        #expect(server.session.isDisconnected)
        #expect(phone.call == nil)
    }

    @Test func failingWhilePlayingLeavesTheServerAndSaysWhy() async {
        await model.join(login)
        server.players[0].onError(SessionError.Failed(reason: "Bad audio"))
        await deliverEvents()
        server.listeners[0].ended(reason: nil) // as Rust does once we disconnect
        await deliverEvents()

        #expect(server.session.isDisconnected)
        #expect(!server.players[0].isPlaying)
        #expect(model.connection?.endReason == "Couldn't play voices: Bad audio")
    }

    @Test func onlyRemembersServersThatWorked() async {
        server.duringConnect = { _ in throw SessionError.Rejected(reason: "Wrong password") }
        await model.join(login)
        #expect(model.recentServers.servers.isEmpty)

        server.duringConnect = { _ in }
        await model.join(login)
        #expect(model.recentServers.servers == [KnownServer(login)])
    }

    @Test func saysWhichServerItsConnectingTo() async {
        var during: ServerLogin?
        server.duringConnect = { _ in during = model.state.connectingTo }
        await model.join(login)

        #expect(during == login)
        #expect(model.state.connectingTo == nil)
    }

    @Test func fixingAFailureClearsItAndUpdatesTheServer() async {
        await model.join(login)
        model.disconnect()
        server.duringConnect = { _ in throw SessionError.Rejected(reason: "Wrong password") }
        await model.join(login)
        #expect(model.recentServers.servers == [KnownServer(login)]) // failing doesn't forget it

        var failureDuringRetry: String?
        server.duringConnect = { _ in failureDuringRetry = model.state.failureMessage }
        var fixed = login
        fixed.password = "new"
        await model.join(fixed)

        #expect(failureDuringRetry == nil)
        #expect(model.connection != nil)
        #expect(model.recentServers.servers.map(model.recentServers.login) == [fixed])
    }

    @Test func dismissingAFailureLeavesAConnectionAlone() async {
        await model.join(login)
        model.dismissFailure()
        #expect(model.connection != nil)
    }

    @Test func canReconnectAfterBeingDropped() async {
        await model.join(login)
        server.listeners[0].ended(reason: "Kicked")
        await deliverEvents()
        await model.join(login)

        #expect(model.connection != nil)
        #expect(!model.wasDropped)
    }
}

let login = ServerLogin(server: "example.com", port: nil, password: nil, username: "Ben")

func user(_ session: UInt32, isMe: Bool = false) -> User {
    User(session: session, name: "Frend", channelId: 0, isMe: isMe)
}

/// Events hop to the main thread in order, so one queued now runs after them.
/// Several times, since handling one can queue another.
@MainActor func deliverEvents() async {
    for _ in 0..<20 { await Task { @MainActor in }.value }
}

extension ServerModel {
    /// Connects, then lets iOS start the call.
    func join(_ login: ServerLogin) async {
        await connect(login)
        await deliverEvents()
    }

    /// Why we aren't connected: in the alert, or in the form if we never got that far.
    var shownReason: String? { connection?.endReason ?? state.failureMessage }
}

@MainActor
final class FakeServer {
    /// What connecting returns. Replace it to tell two connections apart.
    var session = FakeSession()
    /// One per connection, oldest first.
    private(set) var listeners: [any SessionListener] = []
    private(set) var logins: [ServerLogin] = []
    private(set) var players: [FakePlayer] = []
    var isPlaying: Bool { players.contains(where: \.isPlaying) }
    var startPlaying: () throws -> Void = {}
    /// How long the last sound takes.
    var finishPlaying: () async -> Void = { await Task.yield() }
    /// Whether we're allowed to use the microphone.
    var canSpeak = true
    private(set) var loginsWhenAsked: Int?
    var duringConnect: (any SessionListener) async throws -> Void = { _ in }

    func open(_ login: ServerLogin, listener: any SessionListener) async throws -> any SessionProtocol {
        listeners.append(listener)
        logins.append(login)
        await deliverEvents() // a real server takes a moment
        try await duringConnect(listener)
        return session
    }

    func askForMicrophone() async -> Bool {
        loginsWhenAsked = logins.count
        return canSpeak
    }

    func makePlayer(
        _ session: any SessionProtocol, onError: @escaping (any Error) -> Void, onOutputChange: @escaping () -> Void
    ) -> any Player {
        let player = FakePlayer(
            onStart: startPlaying, onFinish: finishPlaying, onError: onError, onOutputChange: onOutputChange)
        players.append(player)
        return player
    }
}

final class FakePlayer: Player {
    let onStart: () throws -> Void
    let onFinish: () async -> Void
    let onError: (any Error) -> Void
    let onOutputChange: () -> Void
    private(set) var isPlaying = false

    init(
        onStart: @escaping () throws -> Void, onFinish: @escaping () async -> Void, onError: @escaping (any Error) -> Void,
        onOutputChange: @escaping () -> Void
    ) {
        self.onStart = onStart
        self.onFinish = onFinish
        self.onError = onError
        self.onOutputChange = onOutputChange
    }

    func start() throws {
        try onStart()
        isPlaying = true
    }

    func stop() { isPlaying = false }

    private(set) var sounds: [Sound] = []
    func play(_ sound: Sound) { sounds.append(sound) }

    func finish(playing sound: Sound) async {
        play(sound)
        await onFinish()
        stop()
    }
}

/// Only used from the main thread, except `nextAudio`.
final class FakeSession: SessionProtocol, @unchecked Sendable {
    let voices = FakeVoices()
    var fakeUsers = [user(1)]
    var fakeMessages: [Message] = []
    private(set) var isDisconnected = false
    /// Only by muting; being deafened mutes too.
    var isMuted = true // until we know we can speak
    var isDeafened = false
    var muteError: SessionError?
    /// Every mute and unmute, oldest first.
    private(set) var mutes: [Bool] = []

    func isSelfMuted() -> Bool { isMuted || isDeafened }
    func isSelfDeafened() -> Bool { isDeafened }
    func setSelfMute(mute: Bool) throws {
        if let muteError { throw muteError }
        mutes.append(mute)
        isMuted = mute
        if !mute { isDeafened = false }
    }
    func setSelfDeaf(deafened: Bool) throws {
        if let muteError { throw muteError }
        isDeafened = deafened
    }

    func users() -> [User] { fakeUsers }
    func channels() -> [Channel] { [Channel(channelId: 0, parent: nil, name: "Root", description: "")] }
    private(set) var messageReads = 0
    func messagesAfter(count: UInt32) -> [Message] {
        messageReads += 1
        return Array(fakeMessages.dropFirst(Int(count)))
    }
    private(set) var sent: [String] = []
    var sendError: SessionError?
    func sendMessage(text: String) throws {
        if let sendError { throw sendError }
        sent.append(text)
    }
    private(set) var sentImages: [Data] = []
    func sendImage(data: Data) async throws {
        if let sendError { throw sendError }
        sentImages.append(data)
    }
    func disconnect() { isDisconnected = true }
    func nextAudio() throws -> [Int16]? { try voices.nextAudio() }
    func sendAudio(samples: [Float]) throws {}
}
