import Observation

/// Opens a session. Tests swap in a fake one.
typealias OpenSession = (ServerLogin, any SessionListener) async throws -> any SessionProtocol

/// One connection to a server, and what's on it.
@MainActor @Observable
final class ServerConnection {
    let serverName: String
    private(set) var users: [User] = []
    private(set) var channels: [Channel] = []

    /// Why the connection ended, once it has.
    private(set) var endReason: String?

    /// `nil` only while opening.
    private var session: (any SessionProtocol)?

    private init(serverName: String) {
        self.serverName = serverName
    }

    static func open(_ login: ServerLogin, with openSession: OpenSession) async throws -> ServerConnection {
        let connection = ServerConnection(serverName: login.server)
        connection.session = try await openSession(login, Listener(connection))
        // The server can drop us before we get here.
        if let reason = connection.endReason { throw SessionError.Failed(reason: reason) }
        connection.refresh()
        return connection
    }

    func disconnect() {
        session?.disconnect()
    }

    fileprivate func refresh() {
        guard let session else { return }
        // TODO: better sorting
        users = session.users().sorted { $0.session < $1.session }
        channels = session.channels().sorted { $0.channelId < $1.channelId }
    }

    fileprivate func ended(reason: String?) {
        endReason = reason ?? "The server closed the connection."
    }
}

func openRealSession(_ login: ServerLogin, listener: any SessionListener) async throws -> any SessionProtocol {
    try await Session.connect(
        server: login.server, port: login.port, password: login.password,
        username: login.username, listener: listener)
}

/// Rust calls this from its own threads, so hop to the main one.
private final class Listener: SessionListener {
    // Weak, or Rust would keep the connection alive after we let go of it.
    private weak let connection: ServerConnection?

    init(_ connection: ServerConnection) {
        self.connection = connection
    }

    func changed() {
        Task { @MainActor [connection] in connection?.refresh() }
    }

    func ended(reason: String?) {
        Task { @MainActor [connection] in connection?.ended(reason: reason) }
    }
}
