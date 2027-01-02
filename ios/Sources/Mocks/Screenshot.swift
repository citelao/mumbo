import SwiftUI

/// Made-up screens for `npm run ios:screenshots`, which sets the `SCREENSHOT` environment variable to pick one.
/// The names must match those in `scripts/ios-screenshots.mts`.
enum Screenshot: String, View {
    /// The main menu, before you've joined any servers.
    case welcome
    case recentServers
    case conversation
    case publicServers

    /// `nil` to run the app normally.
    static var requested: Screenshot? {
        guard let name = ProcessInfo.processInfo.environment["SCREENSHOT"] else { return nil }
        guard let screenshot = Screenshot(rawValue: name) else { fatalError("No screenshot named \(name)") }
        return screenshot
    }

    var body: some View {
        switch self {
        case .welcome:
            MainMenu(model: Self.newModel, publicServers: .mock)
        case .recentServers:
            MainMenu(
                model: Self.usedModel,
                statuses: ServerStatuses { known in
                    Self.visited.first { $0.server == known }!.stats
                },
                publicServers: .mock)
        case .conversation:
            ConversationView(
                serverName: "Friday Game Night",
                users: Self.users,
                channels: Self.channels,
                messages: [],
                hasUnreadMessages: false,
                isMuted: false,
                isDeafened: false,
                onSendMessage: { _ in },
                onSendImage: { _ in },
                onReadMessages: {},
                onDisconnect: {},
                onToggleMute: {},
                onToggleDeafen: {})
        case .publicServers:
            NavigationStack {
                PublicRegionView(
                    model: .mock(recentServers: []),
                    region: .europe,
                    servers: Self.servers.map(\.server).sortedByName,
                    statuses: ServerStatuses { known in
                        Self.servers.first { $0.server.known == known }!.stats
                    })
            }
            .defaultAppStorage(.mock(canCheckPublicServers: true))
        }
    }

    // Made once, or redrawing would replace them.
    private static let newModel = ServerModel.mock(recentServers: [])
    private static let usedModel = ServerModel.mock(recentServers: visited.map(\.server))

    private static let visited = [
        (server: KnownServer(host: "games.example.com", username: "Robin"),
         stats: ServerStats(users: 11, maxUsers: 50, roundTripMs: 36)),
        (server: KnownServer(host: "bookclub.example.com", username: "Robin"),
         stats: ServerStats(users: 4, maxUsers: 25, roundTripMs: 48)),
        (server: KnownServer(host: "family.example.com", username: "Robin"),
         stats: ServerStats(users: 2, maxUsers: 10, roundTripMs: 22))
    ]

    private static let channels = [
        Channel(channelId: 0, parent: nil, name: "Lobby", description: ""),
        Channel(channelId: 1, parent: 0, name: "Co-op Quest", description: ""),
        Channel(channelId: 2, parent: 0, name: "Board Games", description: ""),
        Channel(channelId: 3, parent: 0, name: "Music Corner", description: ""),
        Channel(channelId: 4, parent: 0, name: "Be Right Back", description: "")
    ]

    private static let users = [
        User(session: 1, name: "Robin", channelId: 1, isMe: true),
        User(session: 2, name: "besto", channelId: 1, isSpeaking: true),
        User(session: 3, name: "Juniper", channelId: 1, isSpeaking: true),
        User(session: 4, name: "Captain Waffles", channelId: 1),
        User(session: 5, name: "Mossy", channelId: 1, selfMute: true),
        User(session: 6, name: "Clementine", channelId: 2, isSpeaking: true),
        User(session: 7, name: "Marigold", channelId: 2),
        User(session: 8, name: "Theo", channelId: 2),
        User(session: 9, name: "LoFi Luca", channelId: 3, isSpeaking: true),
        User(session: 10, name: "Nightowl", channelId: 3, selfMute: true),
        User(session: 11, name: "Snackbreak", channelId: 4, selfMute: true, selfDeaf: true)
    ]

    private static let servers = [
        server("Café Vocal", "FR", users: 36, ping: 28),
        server("Les Joueurs du Soir", "FR", users: 13, ping: 31),
        server("Funkrunde", "DE", users: 64, ping: 22),
        server("Spieleabend", "DE", users: 27, ping: 24),
        server("Canal Boat Gamers", "NL", users: 24, ping: 19),
        server("Open Source Hangout", "NL", users: 41, ping: 20),
        server("Fjord Friends", "NO", users: 18, ping: 43),
        server("Tea and Tactics", "GB", users: 35, ping: 34)
    ]

    private static func server(
        _ name: String, _ countryCode: String, users: UInt32, ping: UInt64
    ) -> (server: PublicServer, stats: ServerStats) {
        let host = name.lowercased().replacing(" ", with: "-") + ".example.com"
        return (
            PublicServer(name: name, countryCode: countryCode, host: host),
            ServerStats(users: users, maxUsers: 100, roundTripMs: ping * 2)) // we show half, for one way
    }
}
