import Foundation
import Testing
@testable import Mumbo

@MainActor
struct PublicServerListTests {
    let file = URL.temporaryDirectory.appending(path: "\(UUID()).json")
    let server = PublicServer(name: "A", countryCode: "DE", host: "a.example.com", port: 1)

    @Test func readsMumblesList() throws {
        let servers = try PublicServer.parse(Data("""
            <?xml version='1.0' standalone='yes'?>
            <servers>
                <server name=" Tea &amp; Tactics " ca="0" continent_code="EU" country="Germany" country_code="DE" ip="tea.example.com" port="64738" region="Bayern" url="https://example.com"/>
            </servers>
            """.utf8))
        let server = try #require(servers.first)
        #expect(servers.count == 1)
        #expect(server.name == "Tea & Tactics")
        #expect(server.region == .europe)
        #expect(server.host == "tea.example.com")
        #expect(server.port == 64738)
    }

    @Test func leavesOutBadServersAndRepeats() throws {
        let servers = try PublicServer.parse(Data("""
            <servers>
                <server name="Good" country_code="DE" ip="good.example.com" port="1"/>
                <server name="Repeat" country_code="DE" ip="good.example.com" port="1"/>
                <server name=" " country_code="DE" ip="noname.example.com" port="1"/>
                <server name="No address" country_code="DE" ip="" port="1"/>
                <server name="Bad port" country_code="DE" ip="port.example.com" port="99999"/>
                <server name="No country" ip="country.example.com" port="1"/>
            </servers>
            """.utf8))
        #expect(servers.map(\.name) == ["Good"])
    }

    @Test(arguments: ["", "<servers><server", "<html><body>Sign in to Wi-Fi</body></html>"])
    func rejectsSomethingElse(xml: String) {
        #expect(throws: (any Error).self) { try PublicServer.parse(Data(xml.utf8)) }
    }

    @Test func downloadsOnceADay() async throws {
        var downloads = 0
        let download = { downloads += 1; return [server] }
        await PublicServerList(file: file, download: download).loadIfNeeded()
        let reopened = PublicServerList(file: file, download: download)
        await reopened.loadIfNeeded()
        #expect(downloads == 1)
        #expect(reopened.servers?.map(\.name) == ["A"])

        await reopened.refresh()
        #expect(downloads == 2)

        try saveOldList()
        await PublicServerList(file: file, download: download).loadIfNeeded()
        #expect(downloads == 3)
    }

    @Test func keepsTheOldListIfRefreshingFails() async throws {
        try saveOldList()
        let list = PublicServerList(file: file) { throw URLError(.notConnectedToInternet) }
        await list.loadIfNeeded()
        #expect(list.servers?.map(\.name) == ["A"])
        #expect(list.failure != nil)
        #expect(!list.isLoading)
    }

    @Test func downloadsAgainIfTheSavedListIsUnreadable() async throws {
        try Data("not JSON".utf8).write(to: file)
        let list = PublicServerList(file: file) { [server] }
        await list.loadIfNeeded()
        #expect(list.servers?.count == 1)
    }

    private func saveOldList() throws {
        let old = PublicServerList.Saved(date: .now.addingTimeInterval(-25 * 60 * 60), servers: [server])
        try JSONEncoder().encode(old).write(to: file)
    }
}
