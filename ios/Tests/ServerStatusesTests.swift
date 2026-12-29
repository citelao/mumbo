import Testing
@testable import Mumbo

@MainActor
struct ServerStatusesTests {
    let a = KnownServer(host: "a.com", port: nil, username: "Ben")
    let b = KnownServer(host: "b.com", port: nil, username: "Ben")
    let stats = ServerStats(users: 1, maxUsers: 100, roundTripMs: 97)

    @Test func showsPeopleAndPing() {
        #expect(ServerStatus.online(stats).summary == "1 / 100 (49ms)")
        #expect(ServerStatus.online(stats).spokenSummary == "1 of 100 people, 49 milliseconds")
    }

    @Test func unknownIsNotEmpty() {
        let empty = ServerStatus.online(ServerStats(users: 0, maxUsers: 100, roundTripMs: 97))
        #expect(empty.summary == "0 / 100 (49ms)")
        #expect(ServerStatus.checking.summary == "Checking…")
        #expect(ServerStatus.noReply.summary == "(No reply)")
    }

    @Test func startsOutChecking() {
        #expect(ServerStatuses { _ in stats }[a] == .checking)
    }

    @Test func aSlowServerDoesNotHoldUpTheOthers() async {
        let (release, continuation) = AsyncStream<Void>.makeStream()
        let statuses = ServerStatuses { server in
            if server == a { for await _ in release {} }
            return stats
        }
        let updating = Task { await statuses.update([a, b]) }
        await until { statuses[b] == .online(stats) }
        #expect(statuses[a] == .checking)

        continuation.finish()
        await updating.value
        #expect(statuses[a] == .online(stats))
    }

    @Test func aFailureOnlyAffectsItsOwnServer() async {
        let statuses = ServerStatuses { server in
            if server == a { throw SessionError.Failed(reason: "a.com didn't respond.") }
            return stats
        }
        await statuses.update([a, b])
        #expect(statuses[a] == .noReply)
        #expect(statuses[b] == .online(stats))
    }

    @Test func goingOfflineReplacesTheOldNumbers() async {
        var isOnline = true
        let statuses = ServerStatuses { _ in
            guard isOnline else { throw SessionError.Failed(reason: "a.com didn't respond.") }
            return stats
        }
        await statuses.update([a])
        isOnline = false
        await statuses.update([a])
        #expect(statuses[a] == .noReply)
    }

    @Test func startingAgainForgetsTheOldNumbers() async {
        let statuses = ServerStatuses { _ in stats }
        await statuses.update([a])

        // Already cancelled, so it never gets to check.
        let updating = Task { await statuses.keepUpdating { [a] } }
        updating.cancel()
        await updating.value
        #expect(statuses[a] == .checking)
    }

    @Test(arguments: [
        ("a.com", nil, "a.com:64738"), ("a.com", 1234, "a.com:1234"), ("::1", nil, "[::1]:64738"),
    ] as [(String, UInt16?, String)])
    func locationAlwaysHasThePort(host: String, port: UInt16?, shown: String) {
        #expect(KnownServer(host: host, port: port, username: "Ben").location == shown)
    }

    /// Lets other tasks run until `condition` holds, or fails after a while.
    private func until(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { await Task.yield() }
        #expect(condition())
    }
}
