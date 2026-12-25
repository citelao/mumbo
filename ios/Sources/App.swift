import SwiftUI

@main
struct MumboApp: App {
    var body: some Scene {
        WindowGroup {
            MainMenu()
        }
    }
}

struct MainMenu: View {
    var body: some View {
        VStack {
            Text("Main Menu")
            Text(hello(name: "SwiftUI"))

            Spacer()

            // Join a server
            Button("Join Server") {
                // Action to join a server
            }
        }
    }
}

struct AddServerView: View {
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("URL") {
                        TextField("localhost:64738", text: .constant(""))
                    }

                    LabeledContent("Password") {
                        SecureField("Required", text: .constant(""))
                    }
                } footer: {
                    Text("Connects to port :64738 if none is specified.")
                }

                Section {
                    LabeledContent("Username") {
                        TextField("cool_user", text: .constant(""))
                    }
                }

                Section {
                    Button("Connect to server") {
                        // Connect to server.
                    }
                }
            }
            .multilineTextAlignment(.trailing)
            .navigationTitle("Connect to server")
        }
    }
}

struct User: Identifiable {
    var id = UUID()
    var name: String
    var channelId: UInt32
    var isSelf = false
    var isSpeaking = false
    var isMuted = false
    var isDeafened = false
}

struct Channel: Identifiable {
    var id: UInt32
    var parent: UInt32?
    var name: String
}

/// A channel, with its users and then its subchannels nested inside.
struct ChannelRow: View {
    var channel: Channel
    var channels: [Channel]
    var users: [User]
    @State private var isExpanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(users.filter { $0.channelId == channel.id }) { user in
                UserRow(user: user)
            }
            ForEach(channels.filter { $0.parent == channel.id }) { child in
                ChannelRow(channel: child, channels: channels, users: users)
            }
        } label: {
            Label(channel.name, systemImage: "number")
                .fontWeight(containsSelf ? .bold : nil)
        }
    }

    /// Whether we're in this channel or anywhere below it.
    private var containsSelf: Bool {
        var id = users.first(where: \.isSelf)?.channelId
        while let current = id {
            if current == channel.id { return true }
            id = channels.first { $0.id == current }?.parent
        }
        return false
    }
}

struct UserRow: View {
    var user: User

    var body: some View {
        // Not LabeledContent, which moves the status icon below long names.
        HStack {
            Label {
                Text(user.name)
                    .fontWeight(user.isSelf ? .bold : nil)
            } icon: {
                Image(systemName: user.isSpeaking ? "person.fill" : "person")
                    .foregroundStyle(user.isSpeaking ? Color.green : Color.accentColor)
            }

            Spacer()

            // Deafened people are muted too, so only show the stronger state.
            Group {
                if user.isDeafened {
                    Image(systemName: deafenedIcon)
                } else if user.isMuted {
                    Image(systemName: "mic.slash.fill")
                }
            }
            .foregroundStyle(.secondary)
        }
        // The icons are the only visual cues, so say them for VoiceOver.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(user.name)
        .accessibilityValue(status)
    }

    private var deafenedIcon: String {
        // headphones.slash is new in iOS 18; a missing symbol would show nothing.
        if #available(iOS 18, *) { "headphones.slash" } else { "speaker.slash.fill" }
    }

    private var status: String {
        if user.isDeafened { return "Deafened" }
        if user.isMuted { return "Muted" }
        return user.isSpeaking ? "Speaking" : ""
    }
}

struct ConversationView: View {
    var serverName: String

    var users: [User] = [
        User(name: "Ben", channelId: 1, isSelf: true),
        User(name: "Frend", channelId: 1, isSpeaking: true),
        User(name: "Quiet Frend", channelId: 1, isMuted: true),
        User(name: "Another Frend With A Really Long Name So Long Indeed That It Wraps", channelId: 2, isMuted: true),
        User(name: "Chatty Frend", channelId: 2, isSpeaking: true),
        User(name: "Sleepy Frend", channelId: 3, isMuted: true, isDeafened: true)
    ]

    var channels: [Channel] = [
        Channel(id: 0, parent: nil, name: "Root"),
        Channel(id: 1, parent: 0, name: "Games"),
        Channel(id: 2, parent: 1, name: "Team A"),
        Channel(id: 3, parent: 0, name: "AFK")
    ]

    var body: some View {
        NavigationStack {
            List(channels.filter { $0.parent == nil }) { root in
                ChannelRow(channel: root, channels: channels, users: users)
            }
            .navigationTitle("\(serverName)")
            .toolbar {
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Mute", systemImage: "mic.slash") {
                        // Mute action
                    }
                    Button("Deafen", systemImage: "headphones") {
                        // Deafen action
                    }

                    Spacer()

                    Button("Disconnect", systemImage: "phone.down", role: .destructive) {
                        // Disconnect action
                    }
                    .tint(.red)
                }
            }
        }
    }
}

#Preview("Main Menu") {
    MainMenu()
}

#Preview("Add Server") {
    AddServerView()
}

#Preview("Conversation") {
    ConversationView(serverName: "WarmItUp")
}
