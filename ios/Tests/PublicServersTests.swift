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

    @Test func pullingToRefreshChecksAgain() async throws {
        let defaults = UserDefaults.mock(canCheckPublicServers: true)
        var checks: [KnownServer.ID: Int] = [:]
        let window = try show(defaults: defaults, statuses: ServerStatuses { server in
            checks[server.id, default: 0] += 1
            return ServerStats(users: 1, maxUsers: 2, roundTripMs: 3)
        })
        defer { window.isHidden = true }
        try await until { !checks.isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(checks.values.allSatisfy { $0 == 1 })

        func pull() throws {
            func find(_ view: UIView) -> UIRefreshControl? {
                (view as? UIScrollView)?.refreshControl ?? view.subviews.lazy.compactMap(find).first
            }
            try #require(find(window)).sendActions(for: .valueChanged)
        }
        try pull()
        try await until { checks.values.allSatisfy { $0 == 2 } }

        defaults.set(false, forKey: "canCheckPublicServers")
        try await Task.sleep(for: .milliseconds(300))
        try pull()
        try await Task.sleep(for: .milliseconds(300))
        #expect(checks.values.allSatisfy { $0 == 2 })
    }

    @Test func sortsByUserCountOrPingWithSilentServersLast() async {
        // users, round trip
        let replies: [String: (UInt32, UInt64)] = ["a": (1, 100), "b": (5, 300), "c": (5, 200), "e": (0, 20)]
        let servers = ["d", "a", "b", "c", "e"].enumerated().map { index, name in
            PublicServer(name: name, countryCode: index % 2 == 0 ? "DE" : "FR", host: name, port: 1)
        }
        let statuses = ServerStatuses { server in
            guard let reply = replies.first(where: { server.host == $0.key })?.value else {
                throw SessionError.Failed(reason: "No reply")
            }
            return ServerStats(users: reply.0, maxUsers: 9, roundTripMs: reply.1)
        }
        await statuses.update(servers.map(\.known))
        let view = PublicRegionView(
            model: .mock(recentServers: []), region: .europe, servers: servers, statuses: statuses)
        #expect(view.sorted(by: .users).map(\.name) == ["c", "b", "a", "e", "d"])
        #expect(view.sorted(by: .ping).map(\.name) == ["e", "a", "c", "b", "d"])
    }

    @Test(arguments: [true, false])
    func sortingChecksEveryServerOnceButOnlyWithCountsOn(canCheck: Bool) async throws {
        let servers = (100..<160).map { PublicServer(name: "\($0)", countryCode: "DE", host: "\($0)", port: 1) }
        var checks: [KnownServer.ID: Int] = [:]
        let statuses = ServerStatuses(fetchStats: limited(to: 4) { server in
            checks[server.id, default: 0] += 1
            try await Task.sleep(for: .milliseconds(5))
            return ServerStats(users: 1, maxUsers: 2, roundTripMs: 3)
        })
        let window = try show(
            defaults: .mock(canCheckPublicServers: canCheck), statuses: statuses, servers: servers, sort: .users)
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(1.5))
        #expect(checks.count == (canCheck ? 60 : 0))
        #expect(checks.values.allSatisfy { $0 == 1 })
    }

    @Test(arguments: [true, false])
    func leavingOrTurningCountsOffStopsCheckingTheRegion(leaves: Bool) async throws {
        let servers = (100..<160).map { PublicServer(name: "\($0)", countryCode: "DE", host: "\($0)", port: 1) }
        var checks = 0
        let defaults = UserDefaults.mock(canCheckPublicServers: true)
        let window = try show(defaults: defaults, statuses: ServerStatuses(fetchStats: limited(to: 4) { _ in
            checks += 1
            try await Task.sleep(for: .milliseconds(100))
            return ServerStats(users: 1, maxUsers: 2, roundTripMs: 3)
        }), servers: servers, sort: .users)
        defer { window.isHidden = true }
        try await until { checks > 8 }
        if leaves { window.rootViewController = UIViewController() } else { defaults.set(false, forKey: "canCheckPublicServers") }
        try await Task.sleep(for: .milliseconds(200))
        let soFar = checks
        try await Task.sleep(for: .milliseconds(500))
        #expect(checks == soFar)
        #expect(soFar < 60)
    }

    @Test func onlyHidesServersWeKnowAreEmpty() async {
        let servers = ["empty", "busy", "silent", "unchecked"].map {
            PublicServer(name: $0, countryCode: "DE", host: "\($0).example.com", port: 1)
        } + [PublicServer(name: "empty", countryCode: "FR", host: "empty.example.com", port: 2)]
        let statuses = ServerStatuses { server in
            if server.host.hasPrefix("silent") { throw SessionError.Failed(reason: "No reply") }
            return ServerStats(users: server.host.hasPrefix("empty") ? 0 : 1, maxUsers: 2, roundTripMs: 3)
        }
        await statuses.update(servers.filter { $0.name != "unchecked" }.map(\.known))
        let view = PublicRegionView(
            model: .mock(recentServers: []), region: .europe, servers: servers, statuses: statuses)

        #expect(view.countries(hidingEmpty: false).flatMap(\.servers).count == 5)
        let shown = view.countries(hidingEmpty: true)
        #expect(shown.count == 1) // no heading for a country with nothing left
        #expect(shown.flatMap(\.servers).map(\.name) == ["busy", "silent", "unchecked"])
    }

    /// Really puts a region on screen, since the rows start the checks.
    private func show(
        defaults: UserDefaults, statuses: ServerStatuses,
        servers: [PublicServer] = PublicServer.mocks.filter { $0.region == .europe }, sort: PublicSort = .name
    ) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: PublicRegionView(
            model: .mock(recentServers: []),
            region: .europe,
            servers: servers,
            statuses: statuses,
            sort: sort).defaultAppStorage(defaults))
        window.isHidden = false
        return window
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(condition())
    }
}
