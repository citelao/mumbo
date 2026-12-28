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

    var connection: ServerConnection? {
        if case .connected(let connection) = state, !connection.hasLeft { connection } else { nil }
    }

    init(
        recentServers: RecentServers,
        openSession: @escaping OpenSession = openRealSession,
        makePlayer: @escaping MakePlayer = makeRealPlayer,
        systemCall: SystemCall? = nil
    ) {
        self.recentServers = recentServers
        self.openSession = openSession
        self.makePlayer = makePlayer
        self.systemCall = systemCall ?? SystemCall()
    }

    /// Sets `state` to say how it went.
    func connect(_ login: ServerLogin) async {
        connection?.disconnect()
        state = .connecting(login)
        do {
            state = .connected(try await ServerConnection.open(login, with: openSession, makePlayer: makePlayer, systemCall: systemCall))
            recentServers.remember(login)
        } catch {
            state = .failed(login, message: error.displayMessage)
        }
    }

    func dismissFailure() {
        if case .failed = state { state = .disconnected }
    }

    func disconnect() {
        connection?.disconnect()
        state = .disconnected
    }

    /// Whether we lost the connection without choosing to. Set to `false` to dismiss.
    var wasDropped: Bool {
        get { connection?.endReason != nil }
        set { if !newValue, wasDropped { state = .disconnected } }
    }
}
