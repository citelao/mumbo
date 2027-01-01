// Stand-in servers and their contents, for previews.

import UIKit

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

#if DEBUG
extension Message {
    static var mocks: [Message] {
        func ago(_ minutes: Double) -> Date { .now.addingTimeInterval(-minutes * 60) }
        let me = Sender.user(user: User.mocks[0])
        let frend = Sender.user(user: User.mocks[1])
        let quietFrend = Sender.user(user: User.mocks[2])
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 260)).pngData { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 260))
            UIColor.systemYellow.setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 250, y: 40, width: 90, height: 90))
        }

        return [
            Message(time: ago(42), sender: .server, audience: .channel, blocks: [
                .text(spans: [TextSpan(text: "Welcome to Friday Game Night! Be nice.")])
            ]),
            Message(time: ago(30), sender: frend, audience: .channel, blocks: [
                .text(spans: [TextSpan(text: "anyone on tonight?")])
            ]),
            Message(time: ago(29), sender: frend, audience: .channel, blocks: [
                .text(spans: [TextSpan(text: "I have an hour, maybe two if I skip dinner, which I am strongly considering")])
            ]),
            Message(time: ago(27), sender: me, audience: .channel, blocks: [
                .text(spans: [TextSpan(text: "yes! give me ten minutes")])
            ]),
            Message(time: ago(12), sender: quietFrend, audience: .channel, blocks: [
                .text(spans: [TextSpan(text: "my mic is broken so I'm just typing")]),
                .image(file: ImageFile(data: picture, width: 400, height: 260)),
                .image(file: nil)
            ]),
            Message(time: ago(5), sender: .user(user: User.mocks[4]), audience: .direct(recipients: [User.mocks[0]]), blocks: [
                .text(spans: [TextSpan(text: "psst, come to Team A")])
            ]),
            Message(time: ago(4), sender: me, audience: .direct(recipients: [User.mocks[4], User.mocks[5]]), blocks: [
                .text(spans: [TextSpan(text: "in a minute")])
            ]),
            Message(time: ago(1), sender: frend, audience: .channel, blocks: [
                .text(spans: [
                    TextSpan(text: "new version is out: "),
                    TextSpan(text: "mumble.info", link: "https://www.mumble.info")
                ])
            ])
        ]
    }
}
#endif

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

extension PublicServer {
    static let mocks = [
        PublicServer(name: "Maple Lounge", countryCode: "CA", host: "maple.example.com"),
        PublicServer(name: "Northern Lights Gaming", countryCode: "CA", host: "north.example.com"),
        PublicServer(name: "Board Game Night", countryCode: "US", host: "boardgames.example.com"),
        PublicServer(name: "Late Night Gamers", countryCode: "US", host: "night.example.com", port: 12345),
        PublicServer(name: "Old Faithful", countryCode: "US", host: "old.example.com"), // no reply
        PublicServer(name: "Quiet Study Room", countryCode: "US", host: "study.example.com"), // empty
        PublicServer(name: "Raid Planning", countryCode: "US", host: "raid.example.com"),
        PublicServer(name: "The Extremely Friendly Community With A Really Long Name That Needs Several Lines", countryCode: "US", host: "long.example.com"),
        PublicServer(name: "Weekend Pilots", countryCode: "US", host: "pilots.example.com"),
        PublicServer(name: "Café Vocal", countryCode: "FR", host: "cafe.example.com"),
        PublicServer(name: "Les Joueurs du Soir", countryCode: "FR", host: "soir.example.com"),
        PublicServer(name: "Funkrunde", countryCode: "DE", host: "funk.example.com"),
        PublicServer(name: "Spieleabend", countryCode: "DE", host: "spiele.example.com"),
        PublicServer(name: "Canal Boat Gamers", countryCode: "NL", host: "canal.example.com"),
        PublicServer(name: "Open Source Hangout", countryCode: "NL", host: "oss.example.com"),
        PublicServer(name: "Fjord Radio", countryCode: "NO", host: "fjord.example.com"),
        PublicServer(name: "Tea and Tactics", countryCode: "GB", host: "tea.example.com"),
        PublicServer(name: "Lantern Voice", countryCode: "JP", host: "lantern.example.com"),
        PublicServer(name: "Midnight Game Club", countryCode: "JP", host: "midnight.example.com"),
        PublicServer(name: "Harbour Chat", countryCode: "SG", host: "harbour.example.com"),
        PublicServer(name: "Jogos da Noite", countryCode: "BR", host: "jogos.example.com"),
        PublicServer(name: "Montaña", countryCode: "CL", host: "montana.example.com"),
        PublicServer(name: "Reef Gamers", countryCode: "AU", host: "reef.example.com"),
        PublicServer(name: "Kiwi Corner", countryCode: "NZ", host: "kiwi.example.com"),
        PublicServer(name: "Table Mountain Talk", countryCode: "ZA", host: "table.example.com")
    ]

    /// Made-up numbers, after a made-up wait. Doesn't contact anything.
    @MainActor static func mockStats(for server: KnownServer) async throws -> ServerStats {
        try await Task.sleep(for: .milliseconds(.random(in: 300...1200)))
        guard let index = mocks.firstIndex(where: { $0.host == server.host }), server.host != "old.example.com" else {
            throw SessionError.Failed(reason: "No reply")
        }
        let isEmpty = server.host == "study.example.com"
        return ServerStats(
            users: isEmpty ? 0 : UInt32(3 + index * 17 % 40),
            maxUsers: [50, 100, 200][index % 3],
            roundTripMs: UInt64(38 + index * 11))
    }
}

extension PublicRegionView {
    @MainActor static func mock(_ region: PublicRegion) -> PublicRegionView {
        PublicRegionView(
            model: .mock(recentServers: []),
            region: region,
            servers: PublicServer.mocks.filter { $0.region == region },
            statuses: .publicMock)
    }
}

extension ServerStatuses {
    static var publicMock: ServerStatuses {
        ServerStatuses(fetchStats: limited(to: 4, PublicServer.mockStats))
    }
}

extension PublicServerList {
    // Made once: a preview that redraws would otherwise get a new one that never loads.
    static let mock = mock { PublicServer.mocks }
    static let failingMock = mock { throw URLError(.notConnectedToInternet) }

    /// Kept apart from the list you've really downloaded.
    static func mock(download: @escaping () async throws -> [PublicServer]) -> PublicServerList {
        PublicServerList(file: .temporaryDirectory.appending(path: "\(UUID()).json"), download: download)
    }
}

extension UserDefaults {
    /// Kept apart from your real choice.
    static func mock(canCheckPublicServers: Bool, hidesEmptyPublicServers: Bool = false) -> UserDefaults {
        let name = "publicServerMocks"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defaults.set(canCheckPublicServers, forKey: "canCheckPublicServers")
        defaults.set(hidesEmptyPublicServers, forKey: "hidesEmptyPublicServers")
        return defaults
    }
}
