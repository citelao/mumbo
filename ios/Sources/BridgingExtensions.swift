import Foundation

extension User: Identifiable {
    public var id: UInt32 { session }
}

/// Helper extensions for User
extension User {
    /// Is the user muted? Includes both self mute & server-initiated mute.
    var isMuted: Bool { mute || selfMute }

    /// Is the user deafened? Includes both self deafened & server-initiated.
    var isDeafened: Bool { deaf || selfDeaf }
}

extension Channel: Identifiable {
    public var id: UInt32 { channelId }
}

extension ServerStats {
    /// One way, so half the round trip
    var pingMs: UInt64 { (roundTripMs + 1) / 2 }
}

extension SessionError {
    /// The message to show people; `localizedDescription` is a debug string.
    var reason: String {
        switch self {
        case .Rejected(let reason), .Failed(let reason): reason
        }
    }
}

extension Error {
    /// The message to show people.
    var displayMessage: String {
        (self as? SessionError)?.reason ?? localizedDescription
    }
}

extension Sender {
    /// `nil` for the server, and people who left before we knew who they were.
    var user: User? {
        if case .user(let user) = self { user } else { nil }
    }

    var isSomeoneElse: Bool {
        switch self {
        case .server: false
        case .user(let user): !user.isMe
        case .unknown: true // we'd know ourselves
        }
    }

    var displayName: String {
        switch self {
        case .server: "Server"
        case .user(let user): user.name
        case .unknown: "Unknown"
        }
    }

    /// Whether these are the same person, even if they've since moved or muted.
    func isSame(as other: Sender) -> Bool {
        switch (self, other) {
        case (.user(let user), .user(let other)): user.session == other.session
        default: self == other
        }
    }
}

extension Audience {
    /// Whether these are the same people, even if they've since moved or muted.
    func isSame(as other: Audience) -> Bool {
        switch (self, other) {
        case (.direct(let recipients), .direct(let others)):
            recipients.map(\.session) == others.map(\.session)
        default: self == other
        }
    }
}

extension AttributedString {
    init(_ spans: [TextSpan]) {
        self.init()
        for span in spans {
            var new = AttributedString(span.text)
            new.link = span.link.flatMap { URL(string: $0) }
            append(new)
        }
    }
}
