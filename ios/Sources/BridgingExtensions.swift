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
    /// What to draw, from top to bottom.
    enum Part {
        case text(AttributedString)
        case image(Data, CGSize)
        case hiddenImage
    }

    var parts: [Part] {
        var parts: [Part] = []
        for piece in pieces {
            switch piece {
            case .text(let text, let link):
                var new = AttributedString(text)
                new.link = link.flatMap { URL(string: $0) }
                if case .text(let previous) = parts.last {
                    parts[parts.count - 1] = .text(previous + new)
                } else {
                    parts.append(.text(new))
                }
            case .image(let data, let width, let height):
                parts.append(.image(data, CGSize(width: Int(width), height: Int(height))))
            case .hiddenImage:
                parts.append(.hiddenImage)
            }
        }
        return parts
    }

    var senderName: String { sender?.displayName ?? "Server" }

    /// Who can see a private message. `nil` if everyone in the channel can.
    var privacy: String? {
        if recipients.isEmpty { return nil }
        if recipients.allSatisfy(\.isMe) { return "Only you" }
        return "To " + recipients.map { $0.isMe ? "you" : $0.displayName }.joined(separator: " & ")
    }
}
