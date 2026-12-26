import SwiftUI

@main
struct MumboApp: App {
    @State private var model = ServerModel()

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
        }
    }
}

struct ServerLogin {
    var server: String
    var port: UInt16?
    var password: String?
    var username: String
}

typealias ConnectAction = (ServerLogin) async throws -> Void

struct RootView: View {
    var model: ServerModel
    
    var body: some View {
        if model.session != nil {
            // TODO
            VStack {
                // TODO: server name
                // TODO: update users & channels
                ConversationView(
                    serverName: "Mumbo",
                    users: model.users,
                    channels: model.channels)
                Button("Disconnect") {
                    model.disconnect()
                }
            }
        } else {
            MainMenu(onConnect: connect)
        }
    }
    
    private func connect(_ login: ServerLogin) async throws {
        try await model.connect(server: login.server, port: login.port, password: login.password, username: login.username)
    }
}

struct MainMenu: View {
    var onConnect: ConnectAction
    
    var body: some View {
        NavigationStack {
            Text("mumbo")
                .font(.largeTitle)
            Text(hello(name: "SwiftUI"))

            Spacer()

            // Join a server
            NavigationLink("Join Server") {
                AddServerView(onConnect: onConnect)
            }
        }
    }
}

struct AddServerView: View {
    var onConnect: ConnectAction
    
    @State private var server = ""
    @State private var password = ""
    @State private var username = ""
    
    @State private var isConnecting = false
    @State private var errorMessage: String?
    
    var body: some View {
        Form {
            // TODO: remember
            Section {
                LabeledContent("URL") {
                    TextField("localhost:64738", text: $server)
                }

                LabeledContent("Password") {
                    SecureField("Required", text: $password)
                }
            } footer: {
                Text("Connects to port :64738 if none is specified.")
            }

            Section {
                LabeledContent("Username") {
                    TextField("cool_user", text: $username)
                }
            }

            Section {
                Button("Connect to server") {
                    Task { await connect() }
                }
            } footer: {
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }
        }
        .multilineTextAlignment(.trailing)
        .navigationTitle("Connect to server")
    }
    
    private func connect() async {
        isConnecting = true
        defer { isConnecting = false }
        errorMessage = nil
        do {
            // TODO: extract port from server
            try await onConnect(ServerLogin(
            server: server, port: 64738, password: password, username: username))
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// A channel, with its users and then its subchannels nested inside.
struct ChannelRow: View {
    var channel: Channel
    var channels: [Channel]
    var users: [User]
    @State private var isExpanded = true

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            ForEach(users.filter { $0.channelId == channel.channelId }) { user in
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
        var id = users.first(where: \.isMe)?.channelId
        while let current = id {
            if current == channel.channelId { return true }
            id = channels.first { $0.channelId == current }?.parent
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
                    .fontWeight(user.isMe ? .bold : nil)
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
        User(session: 1, name: "Ben", channelId: 1, isMe: true),
        User(session: 2, name: "Frend", channelId: 1, isSpeaking: true),
        User(session: 3, name: "Quiet Frend", channelId: 1, mute: true),
        User(session: 4, name: "Another Frend With A Really Long Name So Long Indeed That It Wraps", channelId: 2, selfMute: true),
        User(session: 5, name: "Chatty Frend", channelId: 2, isSpeaking: true),
        User(session: 6, name: "Sleepy Frend", channelId: 3, mute: true, deaf: true)
    ]

    var channels: [Channel] = [
        Channel(channelId: 0, parent: nil, name: "Root", description: ""),
        Channel(channelId: 1, parent: 0, name: "Games", description: ""),
        Channel(channelId: 2, parent: 1, name: "Team A", description: ""),
        Channel(channelId: 3, parent: 0, name: "AFK", description: "")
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
    MainMenu { login in
        throw SessionError.Failed(reason: "Not implemented")
    }
}

#Preview("Add Server") {
    AddServerView { login in
        throw SessionError.Failed(reason: "Not implemented")
    }
}

#Preview("Conversation") {
    ConversationView(serverName: "WarmItUp")
}
