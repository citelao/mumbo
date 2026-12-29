// Stand-in servers and their contents, for previews.

import Foundation

extension User {
    static let mocks = [
        User(session: 1, name: "Ben", channelId: 1, isMe: true),
        User(session: 2, name: "Frend", channelId: 1, isSpeaking: true),
        User(session: 3, name: "Quiet Frend", channelId: 1, mute: true),
        User(session: 4, name: "Another Frend With A Really Long Name So Long Indeed That It Wraps", channelId: 2, selfMute: true),
        User(session: 5, name: "Chatty Frend", channelId: 2, isSpeaking: true),
        User(session: 6, name: "Sleepy Frend", channelId: 3, mute: true, deaf: true)
    ]
}

extension Channel {
    static let mocks = [
        Channel(channelId: 0, parent: nil, name: "Root", description: ""),
        Channel(channelId: 1, parent: 0, name: "Games", description: ""),
        Channel(channelId: 2, parent: 1, name: "Team A", description: ""),
        Channel(channelId: 3, parent: 0, name: "AFK", description: "")
    ]
}

extension KnownServer {
    static let mocks = [
        KnownServer(host: "mumble.example.com", username: "Ben"),
        KnownServer(host: "games.example.com", port: 12345, username: "cool_user"),
        KnownServer(host: "192.168.1.20", username: "Ben")
    ]
}

extension ServerStatuses {
    /// One server doesn't reply.
    static var mock: ServerStatuses {
        ServerStatuses { server in
            switch server {
            case KnownServer.mocks[0]: ServerStats(users: 4, maxUsers: 100, roundTripMs: 48)
            case KnownServer.mocks[1]: ServerStats(users: 0, maxUsers: 25, roundTripMs: 212)
            default: throw SessionError.Failed(reason: "No reply")
            }
        }
    }
}

extension ServerModel {
    /// Can't connect to anything.
    static func mock(recentServers: [KnownServer]) -> ServerModel {
        // Kept apart from the servers and passwords you've really saved.
        let name = "mocks"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let recent = RecentServers(defaults: defaults, keychain: Keychain(service: name))
        for server in recentServers.reversed() { // the last one we add goes first
            recent.remember(ServerLogin(server: server.host, port: server.port, username: server.username))
        }
        return ServerModel(recentServers: recent) { _, _ in
            throw SessionError.Failed(reason: "Not implemented")
        }
    }
}
