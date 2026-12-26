import Foundation
import Testing
@testable import Mumbo

@MainActor
struct RecentServersTests {
    let defaults = emptyDefaults()

    @Test func startsEmpty() {
        #expect(RecentServers(defaults: defaults).servers.isEmpty)
    }

    @Test func remembersAcrossLaunches() {
        let login = login("a.com", port: 1234, password: "secret")
        RecentServers(defaults: defaults).remember(login)
        #expect(RecentServers(defaults: defaults).servers == [KnownServer(login)])
    }

    @Test func listsTheMostRecentFirst() {
        let recent = RecentServers(defaults: defaults)
        for host in ["a.com", "b.com", "c.com"] { recent.remember(login(host)) }

        #expect(recent.servers.map(\.host) == ["c.com", "b.com", "a.com"])
        #expect(RecentServers(defaults: defaults).servers == recent.servers)
    }

    @Test func rejoiningMovesAServerToTheTop() {
        let recent = RecentServers(defaults: defaults)
        for host in ["a.com", "b.com", "a.com"] { recent.remember(login(host)) }
        #expect(recent.servers.map(\.host) == ["a.com", "b.com"])
    }

    @Test func aNewPasswordReplacesTheOldOne() {
        let recent = RecentServers(defaults: defaults)
        recent.remember(login("a.com", password: "old"))
        recent.remember(login("a.com", password: "new"))
        #expect(recent.servers.map(\.password) == ["new"])
    }

    @Test func givingTheDefaultPortIsTheSameServer() {
        let recent = RecentServers(defaults: defaults)
        recent.remember(login("a.com"))
        recent.remember(login("a.com", port: 64738))
        #expect(recent.servers.count == 1)
    }

    @Test func otherPortsAndUsernamesAreOtherServers() {
        let recent = RecentServers(defaults: defaults)
        recent.remember(login("a.com"))
        recent.remember(login("a.com", port: 1234))
        recent.remember(login("a.com", username: "Frend"))
        #expect(recent.servers.count == 3)
    }

    @Test func forgetsForGood() {
        let recent = RecentServers(defaults: defaults)
        recent.remember(login("a.com"))
        recent.remember(login("b.com"))
        recent.forget(recent.servers[0])

        #expect(recent.servers.map(\.host) == ["a.com"])
        #expect(RecentServers(defaults: defaults).servers == recent.servers)
    }

    @Test func unreadableDataStartsEmptyAndStillSaves() {
        defaults.set(Data("nonsense".utf8), forKey: "recentServers")
        let recent = RecentServers(defaults: defaults)
        #expect(recent.servers.isEmpty)

        recent.remember(login("a.com"))
        #expect(RecentServers(defaults: defaults).servers == recent.servers)
    }

    /// The form is filled in with this, so it has to mean the same server.
    @Test(arguments: ["example.com", "example.com:1234", "[::1]", "[::1]:1234"])
    func addressReadsBackTheSame(text: String) throws {
        let address = try #require(ServerAddress(text))
        #expect(KnownServer(login(address.host, port: address.port)).address == text)
    }

    @Test func addressHidesTheDefaultPort() {
        #expect(KnownServer(login("example.com", port: 64738)).address == "example.com")
    }
}

private func login(_ host: String, port: UInt16? = nil, password: String? = nil, username: String = "Ben") -> ServerLogin {
    ServerLogin(server: host, port: port, password: password, username: username)
}

/// Separate from the app's, and from other tests'.
func emptyDefaults() -> UserDefaults {
    UserDefaults(suiteName: "test-\(UUID())")!
}
