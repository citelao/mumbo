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
