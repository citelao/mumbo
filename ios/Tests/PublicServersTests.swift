import SwiftUI
import Testing
@testable import Mumbo

@MainActor
@Suite(.serialized) // they share the mock settings
struct PublicServersTests {
    let servers = (1...10).map { KnownServer(host: "\($0).example.com", username: "") }

    @Test(arguments: [
        ("US", .northAmerica), ("MX", .northAmerica), ("BR", .southAmerica), ("DE", .europe),
        ("JP", .asia), ("NZ", .oceania), ("ZA", .africa), ("XX", nil),
    ] as [(String, PublicRegion?)])
    func findsTheRegion(countryCode: String, region: PublicRegion?) {
        #expect(PublicRegion(countryCode: countryCode) == region)
    }

    @Test func onlyChecksAFewAtOnce() async {
        var running = 0
        var most = 0
        let statuses = ServerStatuses(fetchStats: limited(to: 4) { _ in
            running += 1
            most = max(most, running)
            defer { running -= 1 }
            try await Task.sleep(for: .milliseconds(20))
            return ServerStats(users: 1, maxUsers: 2, roundTripMs: 3)
        })
        await statuses.update(servers)
        #expect(most == 4)
        #expect(servers.allSatisfy { statuses[$0] != .checking && statuses[$0] != .noReply })
    }

    @Test func neverContactsAServerThatScrolledAwayWhileWaiting() async {
        let (release, continuation) = AsyncStream<Void>.makeStream()
        var contacted: [KnownServer] = []
        let statuses = ServerStatuses(fetchStats: limited(to: 1) { server in
            contacted.append(server)
            for await _ in release {}
            return ServerStats(users: 1, maxUsers: 2, roundTripMs: 3)
        })
        let first = Task { await statuses.update([servers[0]]) }
        while contacted.isEmpty { await Task.yield() }
        let second = Task { await statuses.update([servers[1]]) }
        await Task.yield()
        second.cancel()
        await second.value

        continuation.finish()
        await first.value
        #expect(contacted == [servers[0]])
        #expect(statuses[servers[1]] == .checking) // so it's checked if it comes back
    }

    @Test func contactsNothingUntilYouTurnItOn() async throws {
        let defaults = UserDefaults.mock(canCheckPublicServers: false)
        var contacted: [KnownServer] = []
        let window = try show(defaults: defaults, statuses: ServerStatuses { server in
            contacted.append(server)
            return ServerStats(users: 1, maxUsers: 2, roundTripMs: 3)
        })
        defer { window.isHidden = true }
        try await Task.sleep(for: .milliseconds(500))
        #expect(contacted.isEmpty)

        defaults.set(true, forKey: "canCheckPublicServers")
        try await until { !contacted.isEmpty }
    }

    @Test func turningItOffStopsTheWaitingChecks() async throws {
        let defaults = UserDefaults.mock(canCheckPublicServers: true)
        var contacted: [KnownServer] = []
        let window = try show(defaults: defaults, statuses: ServerStatuses(fetchStats: limited(to: 1) { server in
            contacted.append(server)
            try await Task.sleep(for: .milliseconds(500))
            return ServerStats(users: 1, maxUsers: 2, roundTripMs: 3)
        }))
        defer { window.isHidden = true }
        try await until { !contacted.isEmpty }

        defaults.set(false, forKey: "canCheckPublicServers")
        try await Task.sleep(for: .seconds(1)) // enough for the next one's turn
        #expect(contacted.count == 1)
    }

    /// Really puts a region on screen, since the rows start the checks.
    private func show(defaults: UserDefaults, statuses: ServerStatuses) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PublicRegionView(
            model: .mock(recentServers: []),
            region: .europe,
            servers: PublicServer.mocks.filter { $0.region == .europe },
            statuses: statuses).defaultAppStorage(defaults))
        window.isHidden = false
        return window
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(condition())
    }
}
