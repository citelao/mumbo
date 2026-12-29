import SwiftUI

/// Something that stops us talking or listening, which we might not notice otherwise.
enum CallNotice {
    case onHold, deafenedByServer, mutedByServer

    /// The one that matters most, if any.
    init?(me: User?, isOnHold: Bool) {
        if isOnHold {
            self = .onHold
        } else if me?.deaf == true {
            self = .deafenedByServer
        } else if me?.mute == true {
            self = .mutedByServer
        } else {
            return nil
        }
    }

    var title: String {
        switch self {
        case .onHold: "On hold"
        case .deafenedByServer: "Deafened by the server"
        case .mutedByServer: "Muted by the server"
        }
    }

    var explanation: String {
        switch self {
        case .onHold: "You can’t hear anyone, and they can’t hear you."
        case .deafenedByServer: "You can’t hear or talk to anyone until a moderator undeafens you."
        case .mutedByServer: "Nobody can hear you until a moderator unmutes you."
        }
    }

    var icon: String {
        switch self {
        case .onHold: "pause.circle.fill"
        case .deafenedByServer: UserRow.deafenedIcon
        case .mutedByServer: "mic.slash.fill"
        }
    }
}

struct CallNoticeRow: View {
    var notice: CallNotice
    var onResume: () -> Void

    var body: some View {
        HStack {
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

            if notice == .onHold {
                Spacer()
                Button("Resume", action: onResume)
                    .buttonStyle(.bordered)
            }
        }
    }
}

extension View {
    /// Explains why unmuting didn't work.
    func microphoneAlert(isPresented: Binding<Bool>) -> some View {
        modifier(MicrophoneAlert(isPresented: isPresented))
    }
}

private struct MicrophoneAlert: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content.alert("mumbo can’t use your microphone", isPresented: $isPresented) {
            Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
            Button("Stay Muted", role: .cancel) {}
        } message: {
            Text("To talk, allow the microphone in Settings, then join the server again.")
        }
    }
}

/// The mock conversation, with changes to how we appear in it.
struct NoticeDemo: View {
    var isOnHold = false
    var needsMicrophone = false
    var change: (inout User) -> Void = { _ in }

    var body: some View {
        var users = User.mocks
        change(&users[0]) // us
        return ConversationView(
            serverName: "WarmItUp", users: users, channels: Channel.mocks, isMuted: users[0].selfMute,
            isDeafened: users[0].selfDeaf, isOnHold: isOnHold, onDisconnect: {}, onToggleMute: {}, onToggleDeafen: {})
            .microphoneAlert(isPresented: .constant(needsMicrophone))
    }
}

#Preview("Muted by the server") {
    NoticeDemo { $0.mute = true }
}

#Preview("Deafened by the server") {
    NoticeDemo { $0.mute = true; $0.deaf = true }
}

#Preview("On hold") {
    NoticeDemo(isOnHold: true)
}

#Preview("Microphone not allowed") {
    NoticeDemo(needsMicrophone: true) { $0.selfMute = true }
}
