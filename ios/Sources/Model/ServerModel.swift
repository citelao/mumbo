import Observation

@MainActor @Observable
final class ServerModel {
    /// Stays after we're dropped, so we can say why, until that's dismissed.
    private(set) var connection: ServerConnection?

    private let openSession: OpenSession

    init(openSession: @escaping OpenSession = openRealSession) {
        self.openSession = openSession
    }

    func connect(_ login: ServerLogin) async throws {
        connection = try await ServerConnection.open(login, with: openSession)
    }

    func disconnect() {
        connection?.disconnect()
        connection = nil
    }

    /// Whether we lost the connection without choosing to. Set to `false` to dismiss.
    var wasDropped: Bool {
        get { connection?.endReason != nil }
        set { if !newValue { connection = nil } }
    }
}
