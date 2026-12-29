import SwiftUI

/// Something that stops us talking or listening, which we might not notice otherwise.
enum CallNotice {
    case deafenedByServer, mutedByServer

    /// The one that matters most, if any.
    init?(me: User?) {
        if me?.deaf == true {
            self = .deafenedByServer
        } else if me?.mute == true {
            self = .mutedByServer
        } else {
            return nil
        }
    }

    var title: String {
        switch self {
        case .deafenedByServer: "Deafened by the server"
        case .mutedByServer: "Muted by the server"
        }
    }

    var explanation: String {
        switch self {
        case .deafenedByServer: "You can’t hear or talk to anyone until a moderator undeafens you."
        case .mutedByServer: "Nobody can hear you until a moderator unmutes you."
        }
    }

    var icon: String {
        switch self {
        case .deafenedByServer: UserRow.deafenedIcon
        case .mutedByServer: "mic.slash.fill"
        }
    }
}

struct CallNoticeRow: View {
    var notice: CallNotice

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text(notice.title).bold()
                Text(notice.explanation)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: notice.icon)
                .foregroundStyle(.orange)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The mock conversation, with changes to how we appear in it.
struct NoticeDemo: View {
    var change: (inout User) -> Void = { _ in }

    var body: some View {
        var users = User.mocks
        change(&users[0]) // us
        return ConversationView(
            serverName: "WarmItUp", users: users, channels: Channel.mocks, isMuted: users[0].selfMute,
            isDeafened: users[0].selfDeaf, onDisconnect: {}, onToggleMute: {}, onToggleDeafen: {})
    }
}

#Preview("Muted by the server") {
    NoticeDemo { $0.mute = true }
}

#Preview("Deafened by the server") {
    NoticeDemo { $0.mute = true; $0.deaf = true }
}
