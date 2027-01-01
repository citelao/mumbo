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

extension Person {
    var displayName: String { name ?? "Unknown" }
}

extension Message {
    var senderName: String { sender?.displayName ?? "Server" }
}
