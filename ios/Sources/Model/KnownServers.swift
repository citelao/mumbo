import Observation
import Foundation
import os

struct KnownServer: Codable, Hashable, Identifiable {
    var host: String
    var port: UInt16?

    // TODO: keychain
    var password: String?

    var username: String

    private static let defaultPort: UInt16 = 64738
    /// Not the password, so that fixing it updates this server instead of adding another.
    var id: String { "\(username)@\(host):\(port ?? Self.defaultPort)" }

    /// As you'd type it, with the port only if it's unusual.
    var address: String {
        let host = host.contains(":") ? "[\(host)]" : host // IPv6
        return port == nil || port == Self.defaultPort ? host : "\(host):\(port!)"
    }
}

extension ServerLogin {
    init(_ server: KnownServer) {
        self.init(server: server.host, port: server.port, password: server.password, username: server.username)
    }
}

@MainActor @Observable
final class RecentServers {
    private static let logger = Logger(subsystem: "com.citelao.mumbo.native", category: "SavedServers")

    private let defaults: UserDefaults
    private static let key = "recentServers"

    /// Most recent first.
    private(set) var servers: [KnownServer] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: Self.key) else { return }
        do {
            servers = try JSONDecoder().decode([KnownServer].self, from: data)
        } catch {
            Self.logger.error("Couldn't read saved servers: \(error, privacy: .public)")
        }
    }

    func remember(_ login: ServerLogin) {
        let server = KnownServer(login)

        // If we already have the item, replace it & bring it to the front.
        servers.removeAll { $0.id == server.id }
        servers.insert(server, at: 0)
        let _ = trySave()
    }

    func forget(_ server: KnownServer) {
        servers.removeAll { $0.id == server.id }
        let _ = trySave()
    }

    private func trySave() -> Bool {
        do {
            let encoded = try JSONEncoder().encode(servers)
            defaults.set(encoded, forKey: Self.key)
            return true
        } catch {
            Self.logger.error("Couldn't save servers: \(error, privacy: .public)")
            return false
        }
    }
}
