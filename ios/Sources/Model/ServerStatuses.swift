import Observation

/// Asks a server who's on it, without joining. Tests swap in a fake one.
typealias FetchStats = @MainActor (KnownServer) async throws -> ServerStats

enum ServerStatus: Equatable {
    case checking
    case online(ServerStats)
    /// Offline, or it doesn't answer pings; it may still let us join.
    case noReply

    var summary: String {
        switch self {
        case .checking: "Checking…"
        case .online(let stats): "\(stats.users) / \(stats.maxUsers) (\(stats.pingMs)ms)"
        case .noReply: "(No reply)"
        }
    }

    /// For VoiceOver, which would read the slash and "ms" literally.
    var spokenSummary: String {
        switch self {
        case .checking, .noReply: summary
        case .online(let stats): "\(stats.users) of \(stats.maxUsers) people, \(stats.pingMs) milliseconds"
        }
    }
}

/// Who's on each server right now. Not saved, since it's soon out of date.
@MainActor @Observable
final class ServerStatuses {
    private var statuses: [KnownServer.ID: ServerStatus] = [:]
    private let fetchStats: FetchStats

    init(fetchStats: @escaping FetchStats = { try await serverStats(server: $0.host, port: $0.port) }) {
        self.fetchStats = fetchStats
    }

    subscript(server: KnownServer) -> ServerStatus { statuses[server.id] ?? .checking }

    func clear() { statuses = [:] }

    /// Checks again every 10 seconds until cancelled.
    func keepUpdating(_ servers: () -> [KnownServer]) async {
        clear() // from last time, so out of date
        while !Task.isCancelled {
            await update(servers())
            try? await Task.sleep(for: .seconds(10)) // only throws if cancelled
        }
    }

    /// Checks them all at once, so a slow one doesn't hold up the rest.
    func update(_ servers: [KnownServer]) async {
        await withTaskGroup(of: Void.self) { group in
            for server in servers {
                group.addTask { await self.update(server) }
            }
        }
    }

    private func update(_ server: KnownServer) async {
        let status: ServerStatus
        do {
            status = .online(try await fetchStats(server))
        } catch {
            status = .noReply
        }
        // Someone else may have started over by now.
        if !Task.isCancelled { statuses[server.id] = status }
    }
}
