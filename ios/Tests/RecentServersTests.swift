import Foundation
import Testing
@testable import Mumbo

@MainActor
struct RecentServersTests {
    let defaults = UserDefaults(suiteName: "test-\(UUID())")!
    let keychain = Keychain(service: "test-\(UUID())")

    /// Like launching the app again.
    func load() -> RecentServers { RecentServers(defaults: defaults, keychain: keychain) }

    @Test func startsEmpty() {
        #expect(load().servers.isEmpty)
    }

    @Test func remembersAcrossLaunches() {
        let login = login("a.com", port: 1234, password: "secret")
        load().remember(login)

        let recent = load()
        #expect(recent.servers == [KnownServer(login)])
        #expect(recent.login(for: recent.servers[0]) == login)
    }

    @Test func listsTheMostRecentFirst() {
        let recent = load()
        for host in ["a.com", "b.com", "c.com"] { recent.remember(login(host)) }

        #expect(recent.servers.map(\.host) == ["c.com", "b.com", "a.com"])
        #expect(load().servers == recent.servers)
    }

    @Test func rejoiningMovesAServerToTheTop() {
        let recent = load()
        for host in ["a.com", "b.com", "a.com"] { recent.remember(login(host)) }
        #expect(recent.servers.map(\.host) == ["a.com", "b.com"])
    }

    @Test func aNewPasswordReplacesTheOldOne() {
        let recent = load()
        recent.remember(login("a.com", password: "old"))
        recent.remember(login("a.com", password: "new"))
        #expect(recent.servers.map { recent.login(for: $0).password } == ["new"])
    }

    @Test func noLongerNeedingAPasswordDropsTheOldOne() {
        let recent = load()
        recent.remember(login("a.com", password: "old"))
        recent.remember(login("a.com"))
        #expect(recent.login(for: recent.servers[0]).password == nil)
    }

    @Test func passwordsStayOutOfTheDefaults() throws {
        load().remember(login("a.com", password: "secret"))
        let saved = try #require(defaults.data(forKey: "recentServers"))
        #expect(!String(decoding: saved, as: UTF8.self).contains("secret"))
    }

    @Test func forgettingDeletesThePassword() throws {
        let recent = load()
        recent.remember(login("a.com", password: "secret"))
        recent.remember(login("b.com", password: "other"))
        let (b, a) = (recent.servers[0], recent.servers[1])
        recent.forget(a)

        #expect(try keychain.password(for: a.id) == nil)
        #expect(try keychain.password(for: b.id) == "other")
    }

    @Test func givingTheDefaultPortIsTheSameServer() {
        let recent = load()
        recent.remember(login("a.com"))
        recent.remember(login("a.com", port: 64738))
        #expect(recent.servers.count == 1)
    }

    @Test func otherPortsAndUsernamesAreOtherServers() {
        let recent = load()
        recent.remember(login("a.com"))
        recent.remember(login("a.com", port: 1234))
        recent.remember(login("a.com", username: "Frend"))
        #expect(recent.servers.count == 3)
    }

    @Test func forgetsForGood() {
        let recent = load()
        recent.remember(login("a.com"))
        recent.remember(login("b.com"))
        recent.forget(recent.servers[0])

        #expect(recent.servers.map(\.host) == ["a.com"])
        #expect(load().servers == recent.servers)
    }

    @Test func unreadableDataStartsEmptyAndStillSaves() {
        defaults.set(Data("nonsense".utf8), forKey: "recentServers")
        let recent = load()
        #expect(recent.servers.isEmpty)

        recent.remember(login("a.com"))
        #expect(load().servers == recent.servers)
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

extension RecentServers {
    /// Separate from the app's, and from other tests'.
    static func empty() -> RecentServers {
        let name = "test-\(UUID())"
        return RecentServers(defaults: UserDefaults(suiteName: name)!, keychain: Keychain(service: name))
    }
}
