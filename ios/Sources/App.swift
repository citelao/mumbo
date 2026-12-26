import SwiftUI

@main
struct MumboApp: App {
    @State private var model = ServerModel()
    @State private var recentServers = RecentServers()

    var body: some Scene {
        WindowGroup {
            RootView(model: model, recentServers: recentServers)
        }
    }
}

struct ServerLogin {
    var server: String
    var port: UInt16?
    var password: String?
    var username: String
}

extension KnownServer {
    init(_ login: ServerLogin) {
        self.init(host: login.server, port: login.port, password: login.password, username: login.username)
    }
}

typealias ConnectAction = (ServerLogin) async throws -> Void

struct RootView: View {
    @Bindable var model: ServerModel
    @Bindable var recentServers: RecentServers

    var body: some View {
        Group {
            if let connection = model.connection, connection.endReason == nil {
                ConversationView(
                    serverName: connection.serverName,
                    users: connection.users,
                    channels: connection.channels,
                    onDisconnect: model.disconnect)
            } else {
                MainMenu(recentServers: recentServers) { login in
                    try await model.connect(login)
                    recentServers.remember(login)
                }
            }
        }
        .alert("Disconnected", isPresented: $model.wasDropped, presenting: model.connection?.endReason) { _ in
            Button("OK") {}
        } message: { reason in
            Text(reason)
        }
    }
}

struct MainMenu: View {
    var recentServers: RecentServers
    var onConnect: ConnectAction

    var body: some View {
        NavigationStack {
            Text("mumbo")
                .font(.largeTitle)
            Text(hello(name: "SwiftUI"))

            Spacer()
            
            List {
                ForEach(recentServers.servers) { server in
                    Button {
                        Task { await connect(to: server) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(server.address)
                                Text(server.username)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
//                            if connecting == server { ProgressView() }
                        }
                    }
                    .tint(.primary) // or the text would be blue
//                    .disabled(connecting != nil)
                }
                .onDelete { offsets in
                    for server in offsets.map({ recentServers.servers[$0] }) {
                        recentServers.forget(server)
                    }
                }
            }

            // Join a server
            NavigationLink("Join Server") {
                AddServerView(onConnect: onConnect)
            }
        }
//        .navigationDestination(for: KnownServer.self) { server in
//            AddServerView(server: server, onConnect: onConnect)
//        }
    }
    
    private func connect(to server: KnownServer) async {
        do {
            try await onConnect(ServerLogin(server))
        } catch {
            // TODO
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
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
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
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }

            Section {
                Button("Connect to server") {
                    Task { await connect() }
                }
                .disabled(isConnecting || server.isEmpty || username.isEmpty)
            } footer: {
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.leading)
                }
            }
        }
        .multilineTextAlignment(.trailing)
        .navigationTitle("Connect to server")
    }

    private func connect() async {
        guard let address = ServerAddress(server) else {
            errorMessage = "Enter a server like example.com or example.com:64738."
            return
        }

        isConnecting = true
        defer { isConnecting = false }
        errorMessage = nil
        do {
            try await onConnect(ServerLogin(
                server: address.host,
                port: address.port,
                password: password.isEmpty ? nil : password,
                username: username))
        } catch let error as SessionError {
            errorMessage = error.reason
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
    var users: [User]
    var channels: [Channel]
    var onDisconnect: () -> Void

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
                        onDisconnect()
                    }
                    .tint(.red)
                }
            }
        }
    }
}

#Preview("Main Menu") {
    MainMenu(recentServers: RecentServers()) { login in
        throw SessionError.Failed(reason: "Not implemented")
    }
}

#Preview("Add Server") {
    AddServerView { login in
        throw SessionError.Failed(reason: "Not implemented")
    }
}

#Preview("Conversation") {
    ConversationView(serverName: "WarmItUp", users: User.mocks, channels: Channel.mocks, onDisconnect: {})
}
