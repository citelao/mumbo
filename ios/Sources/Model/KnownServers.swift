import Observation
import Foundation
import os

/// A server we've connected to before. Its password lives in the Keychain.
struct KnownServer: Codable, Hashable, Identifiable {
    var host: String
    var port: UInt16?
    var username: String

    private static let defaultPort: UInt16 = 64738
    var id: String { "\(username)@\(host):\(port ?? Self.defaultPort)" }

    /// As you'd type it, with the port only if it's unusual.
    var address: String {
        port == nil || port == Self.defaultPort ? bracketedHost : location
    }

    /// Always with the port.
    var location: String { "\(bracketedHost):\(port ?? Self.defaultPort)" }

    private var bracketedHost: String {
        host.contains(":") ? "[\(host)]" : host // IPv6
    }
}

@MainActor @Observable
final class RecentServers {
    private static let logger = Logger(subsystem: "com.citelao.mumbo.native", category: "SavedServers")

    private let defaults: UserDefaults
    private let keychain: Keychain
    private static let key = "recentServers"

    /// Most recent first.
    private(set) var servers: [KnownServer] = []

    init(defaults: UserDefaults = .standard, keychain: Keychain = Keychain(service: "servers")) {
        self.defaults = defaults
        self.keychain = keychain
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
        trySetPassword(login.password, for: server)
    }

    func forget(_ server: KnownServer) {
        servers.removeAll { $0.id == server.id }
        let _ = trySave()
        trySetPassword(nil, for: server)
    }

    /// Everything needed to connect to it again.
    func login(for server: KnownServer) -> ServerLogin {
        ServerLogin(server: server.host, port: server.port, password: tryGetPassword(for: server), username: server.username)
    }

    /// `nil` if there isn't one, or we can't read it (which is logged).
    private func tryGetPassword(for server: KnownServer) -> String? {
        do {
            return try keychain.password(for: server.id)
        } catch {
            Self.logger.error("Couldn't read a password: \(error, privacy: .public)")
            return nil
        }
    }

    /// Pass `nil` to delete it. Failures are only logged: you'd have to type it next time.
    private func trySetPassword(_ password: String?, for server: KnownServer) {
        do {
            try keychain.setPassword(password, for: server.id)
        } catch {
            Self.logger.error("Couldn't save a password: \(error, privacy: .public)")
        }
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
