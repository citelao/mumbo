import Foundation

/// A server as people type it: `example.com` or `example.com:1234`.
struct ServerAddress: Equatable {
    var host: String
    /// `nil` if they didn't give one.
    var port: UInt16?

    /// `nil` if the text isn't a valid address.
    init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Needs a scheme, or it would read "localhost:64738" as scheme "localhost".
        guard let url = URLComponents(string: "mumble://\(text)"),
              let host = url.host, !host.isEmpty,
              url.user == nil, url.path.isEmpty, url.query == nil, url.fragment == nil
        else { return nil }

        // IPv6 addresses are typed in brackets, but looked up without them.
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let port = url.port {
            guard let port = UInt16(exactly: port), port > 0 else { return nil }
            self.port = port
        }
    }
}
