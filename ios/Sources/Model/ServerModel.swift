import AVFoundation
import Observation

enum ConnectionState {
    case disconnected
    case connecting(ServerLogin)
    case failed(ServerLogin, message: String)
    /// Stays after we're dropped, so we can say why, until that's dismissed.
    case connected(ServerConnection)

    var connectingTo: ServerLogin? {
        if case .connecting(let login) = self { login } else { nil }
    }

    var failureMessage: String? {
        if case .failed(_, let message) = self { message } else { nil }
    }
}

@MainActor @Observable
final class ServerModel {
    private(set) var state = ConnectionState.disconnected

    let recentServers: RecentServers
    private let openSession: OpenSession
    private let makePlayer: MakePlayer
    private let systemCall: SystemCall
    private let askForMicrophone: () async -> Bool

    /// Finishes once we've left the last server and its call has ended.
    private var leaving: Task<Void, Never>?

    var connection: ServerConnection? {
        if case .connected(let connection) = state, !connection.hasHungUp { connection } else { nil }
    }

    init(
        recentServers: RecentServers,
        openSession: @escaping OpenSession = openRealSession,
        makePlayer: @escaping MakePlayer = makeRealPlayer,
        systemCall: SystemCall? = nil,
        askForMicrophone: @escaping () async -> Bool = { await AVAudioApplication.requestRecordPermission() }
    ) {
        self.recentServers = recentServers
        self.openSession = openSession
        self.makePlayer = makePlayer
        self.systemCall = systemCall ?? SystemCall()
        self.askForMicrophone = askForMicrophone
    }

    /// Sets `state` to say how it went.
    func connect(_ login: ServerLogin) async {
        leave()
        state = .connecting(login)
        await leaving?.value // iOS only allows us one call
        let canSpeak = await askForMicrophone() // only shows a prompt the first time
        do {
            state = .connected(try await ServerConnection.open(
                login, with: openSession, makePlayer: makePlayer, systemCall: systemCall, canSpeak: canSpeak))
            recentServers.remember(login)
        } catch {
            state = .failed(login, message: error.displayMessage)
        }
    }

    func dismissFailure() {
        if case .failed = state { state = .disconnected }
    }

    private func leave() {
        if case .connected(let connection) = state { leaving = connection.disconnect() }
    }

    func disconnect() {
        leave()
        state = .disconnected
    }

    /// Whether we lost the connection without choosing to. Set to `false` to dismiss.
    var wasDropped: Bool {
        get { connection?.endReason != nil }
        set { if !newValue, wasDropped { disconnect() } }
    }
}
