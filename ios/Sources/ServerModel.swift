import Observation

@MainActor @Observable
final class ServerModel {
    private(set) var session: Session?
    
    private(set) var users: [User] = []
    private(set) var channels: [Channel] = []
    
    func connect(server: String, port: UInt16?, password: String?, username: String) async throws {
        session = try await Session.connect(server: server, port: port, password: password, username: username, listener: Listener(model: self))
        refresh()
    }
    
    func disconnect() {
        session?.disconnect()
    }
    
    fileprivate func refresh() {
        // TODO: better sorting
        users = session!.users().sorted { $0.session < $1.session }
        channels = session!.channels().sorted { $0.channelId < $1.channelId }
    }
    
    fileprivate func ended() {
        session = nil
        users = []
        channels = []
    }
}

private final class Listener: SessionListener {
    private weak let model: ServerModel?
    
    init(model: ServerModel) {
        self.model = model
    }
    
    func changed() {
        Task { @MainActor [model] in model?.refresh() }
    }
    
    func ended(reason: String?) {
        Task { @MainActor [model] in model?.ended() }
    }
}
