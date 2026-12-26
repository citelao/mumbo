import Testing
@testable import Mumbo

struct ServerAddressTests {
    @Test(arguments: [
        ("localhost", "localhost", nil),
        ("localhost:64738", "localhost", 64738),
        (" example.com:1234 ", "example.com", 1234),
        ("192.168.1.5:1234", "192.168.1.5", 1234),
        ("[::1]:1234", "::1", 1234),
    ] as [(String, String, UInt16?)])
    func splitsHostAndPort(text: String, host: String, port: UInt16?) {
        let address = ServerAddress(text)
        #expect(address?.host == host)
        #expect(address?.port == port)
    }

    @Test(arguments: ["", ":64738", "localhost:0", "localhost:99999", "localhost:abc", "localhost/path", "two words"])
    func rejectsInvalidAddresses(text: String) {
        #expect(ServerAddress(text) == nil)
    }
}
