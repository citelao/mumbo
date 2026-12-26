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
    var id: String { "\(username)+\(password ?? "")@\(host):\(port ?? Self.defaultPort)"}
    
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
    
    private(set) var servers: [KnownServer] = []
    
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: Self.key) else { return }
        do {
            servers = try JSONDecoder().decode([KnownServer].self, from: data)
        } catch {
            Self.logger.error("Couldn't read saved servers: \(error)")
        }
    }
    
    func remember(_ login: ServerLogin) {
        let server = KnownServer(login)
        
        // If we already have the item, don't add it, just bring it to the front.
        if let index = servers.firstIndex(of: server) {
            servers.remove(at: index)
        }

        servers.append(server)
        let _ = trySave()
    }

    func forget(_ server: KnownServer) {
        servers.removeAll(where: { $0 == server })
        let _ = trySave()
    }

    private func trySave() -> Bool {
        do {
            let encoded = try JSONEncoder().encode(servers)
            defaults.set(encoded, forKey: Self.key)
            return true
        } catch {
            Self.logger.error("Couldn't save servers: \(error)")
            return false
        }
    }
}
