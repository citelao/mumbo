import SwiftUI

@main
struct MumboApp: App {
    @State private var model = ServerModel(recentServers: RecentServers())

    var body: some Scene {
        WindowGroup {
            if let screenshot = Screenshot.requested {
                screenshot
            } else {
                RootView(model: model)
            }
        }
    }
}

struct ServerLogin: Hashable {
    var server: String
    var port: UInt16?
    var password: String?
    var username: String
}

extension KnownServer {
    init(_ login: ServerLogin) {
        self.init(host: login.server, port: login.port, username: login.username)
    }
}

struct RootView: View {
    @Bindable var model: ServerModel

    @State private var publicServerList = PublicServerList()

    var body: some View {
        Group {
            if let connection = model.connection, connection.endReason == nil {
                ConversationView(
                    serverName: connection.serverName,
                    users: connection.users,
                    channels: connection.channels,
                    messages: connection.messages,
                    hasUnreadMessages: connection.hasUnreadMessages,
                    isMuted: connection.isSelfMuted,
                    isDeafened: connection.isSelfDeafened,
                    onSendMessage: connection.sendMessage,
                    onSendImage: connection.sendImage,
                    onReadMessages: connection.markMessagesRead,
                    onDisconnect: model.disconnect,
                    onToggleMute: connection.toggleMute,
                    onToggleDeafen: connection.toggleDeafen)
            } else {
                MainMenu(model: model, publicServers: publicServerList)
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
    /// `Image("rounded_icon")` only looks in asset catalogs, but we share this file with the Tauri app.
    static let icon = UIImage(named: "rounded_icon")!

    var model: ServerModel
    @State var statuses = ServerStatuses()
    /// `nil` hides them.
    var publicServers: PublicServerList?
    /// One that didn't work, to fix in the form.
    @State private var loginToFix: ServerLogin?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Group {
                if model.recentServers.servers.isEmpty {
                    welcome
                } else {
                    recentServers
                }
            }
            .navigationDestination(item: $loginToFix) { login in
                AddServerView(model: model, login: login)
            }
        }
    }

    /// Before you've joined any servers.
    private var welcome: some View {
        VStack(spacing: 20) {
            iconAndName(iconSize: 112)
            joinLink("Join server")
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            publicServersLink
            helpLink
        }
    }

    private var recentServers: some View {
        List {
            Section {} header: {
                iconAndName(iconSize: 80)
                    .frame(maxWidth: .infinity)
            }
            Section("Recent servers") {
                ForEach(model.recentServers.servers, content: row)
                    .onDelete { offsets in
                        for server in offsets.map({ model.recentServers.servers[$0] }) {
                            model.recentServers.forget(server)
                        }
                    }
            }
            Section {
                joinLink("Join new server")
                publicServersLink
            }
            Section {
                helpLink
            }
        }
        .navigationTitle("mumbo") // for the back button's menu
        .toolbar(.hidden, for: .navigationBar) // or the name would show twice
        // Restarts when we come back to the app, or the numbers would be old.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await statuses.keepUpdating { model.recentServers.servers }
        }
    }

    private func iconAndName(iconSize: CGFloat) -> some View {
        VStack {
            Image(uiImage: MainMenu.icon)
                .resizable()
                .scaledToFit()
                .frame(width: iconSize)
                .accessibilityHidden(true) // the name is right below it
            Text("mumbo")
                .font(.largeTitle.bold())
                .foregroundStyle(Color.primary) // a list's headers are gray
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func row(for server: KnownServer) -> some View {
        Button {
            Task { await connect(to: server) }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text("\(server.username) @ \(Text(server.location).bold())")
                    Text(statuses[server].summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isConnecting(to: server) {
                    ProgressView()
                } else {
                    Image(systemName: "chevron.right") // a button doesn't get one, unlike a NavigationLink
                        .font(.footnote.bold())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .tint(.primary) // or the text would be blue
        .accessibilityLabel("\(server.username) at \(server.location)")
        .accessibilityValue(isConnecting(to: server) ? "Connecting" : statuses[server].spokenSummary)
        .disabled(model.state.connectingTo != nil)
    }

    private func joinLink(_ title: String) -> some View {
        NavigationLink {
            AddServerView(model: model)
                .onAppear { model.dismissFailure() } // it's about another attempt
        } label: {
            Label(title, systemImage: "plus")
        }
        .disabled(model.state.connectingTo != nil)
    }

    @ViewBuilder private var publicServersLink: some View {
        if let publicServers {
            NavigationLink {
                PublicServersView(model: model, list: publicServers)
            } label: {
                Label("Browse public servers", systemImage: "globe")
            }
            .disabled(model.state.connectingTo != nil)
        }
    }

    private var helpLink: some View {
        NavigationLink {
            HelpView()
        } label: {
            Label("What is mumbo?", systemImage: "questionmark.circle")
        }
    }

    private func isConnecting(to server: KnownServer) -> Bool {
        model.state.connectingTo.map(KnownServer.init) == server
    }

    private func connect(to server: KnownServer) async {
        let login = model.recentServers.login(for: server)
        await model.connect(login)
        if case .failed = model.state { loginToFix = login }
    }
}

struct AddServerView: View {
    private enum Field { case server, password, username }

    var model: ServerModel

    @State private var server: String
    @State private var password: String
    @State private var username: String

    @State private var addressError: String?
    @FocusState private var focusedField: Field?

    private var canConnect: Bool {
        model.state.connectingTo == nil && !server.isEmpty && !username.isEmpty
    }

    /// Pass a login to start with it filled in.
    init(model: ServerModel, login: ServerLogin? = nil) {
        self.model = model
        _server = State(initialValue: login.map(KnownServer.init)?.address ?? "")
        _password = State(initialValue: login?.password ?? "")
        _username = State(initialValue: login?.username ?? "")
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("URL") {
                    TextField("localhost:64738", text: $server)
                        .focused($focusedField, equals: .server)
                        .submitLabel(.next)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                LabeledContent("Password") {
                    SecureField("Optional", text: $password)
                        .focused($focusedField, equals: .password)
                        .submitLabel(.next)
                }
            } footer: {
                Text("Connects to port :64738 if none is specified.")
            }

            Section {
                LabeledContent("Username") {
                    TextField("cool_user", text: $username)
                        .focused($focusedField, equals: .username)
                        .submitLabel(.go)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }

            Section {
                Button {
                    Task { await connect() }
                } label: {
                    HStack {
                        Text("Connect to server")
                        Spacer()
                        if model.state.connectingTo != nil { ProgressView() }
                    }
                }
                .disabled(!canConnect)
            } footer: {
                if let errorMessage = addressError ?? model.state.failureMessage {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.leading)
                }
            }
        }
        .multilineTextAlignment(.trailing)
        .navigationTitle("Connect to server")
        .onSubmit(submitField)
    }

    /// Return was pressed: go to the next field, or connect from the last one.
    private func submitField() {
        switch focusedField {
        case .server: focusedField = .password
        case .password: focusedField = .username
        case .username where canConnect: Task { await connect() }
        case .username: focusedField = server.isEmpty ? .server : .username // the one to fill in
        case nil: break
        }
    }

    private func connect() async {
        guard let address = ServerAddress(server) else {
            addressError = "Enter a server like example.com or example.com:64738."
            return
        }

        addressError = nil
        await model.connect(ServerLogin(
            server: address.host,
            port: address.port,
            password: password.isEmpty ? nil : password,
            username: username))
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
                    Image(systemName: Self.deafenedIcon)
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

    static var deafenedIcon: String {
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
    var messages: [Message]
    var hasUnreadMessages: Bool

    var isMuted: Bool
    var isDeafened: Bool

    var onSendMessage: (String) throws -> Void
    var onSendImage: (Data) async throws -> Void
    var onReadMessages: () -> Void
    var onDisconnect: () -> Void
    var onToggleMute: () -> Void
    var onToggleDeafen: () -> Void

    private var currentChannel: Channel? {
        let id = users.first(where: \.isMe)?.channelId
        return channels.first { $0.channelId == id }
    }

    var body: some View {
        NavigationStack {
            List(channels.filter { $0.parent == nil }) { root in
                ChannelRow(channel: root, channels: channels, users: users)
            }
            .navigationTitle("\(serverName)")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    if let currentChannel {
                        NavigationLink {
                            ChatView(
                                channelName: currentChannel.name, messages: messages,
                                onSend: onSendMessage, onSendImage: onSendImage, onRead: onReadMessages)
                        } label: {
                            // Not a Label, as toolbars only draw its icon, without the overlay.
                            Image(systemName: "bubble.left.and.bubble.right")
                                .overlay(alignment: .topTrailing) {
                                    if hasUnreadMessages {
                                        Circle().fill(.red).frame(width: 9, height: 9).offset(x: 3, y: -3)
                                    }
                                }
                        }
                        .accessibilityLabel("Chat")
                        .accessibilityValue(hasUnreadMessages ? "Unread messages" : "")
                    }
                }

                ToolbarItemGroup(placement: .bottomBar) {
                    Button(isMuted ? "Unmute" : "Mute", systemImage: isMuted ? "mic.slash.fill" : "mic.fill") {
                        onToggleMute()
                    }
                    Button(isDeafened ? "Undeafen" : "Deafen", systemImage: isDeafened ? UserRow.deafenedIcon : "headphones") {
                        onToggleDeafen()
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

#Preview("Main Menu, No Servers") {
    MainMenu(model: .mock(recentServers: []))
}

#Preview("Main Menu, Recent Servers") {
    MainMenu(model: .mock(recentServers: KnownServer.mocks), statuses: .mock)
}

#Preview("Add Server") {
    AddServerView(model: .mock(recentServers: []))
}

#Preview("Conversation") {
    ConversationView(serverName: "WarmItUp", users: User.mocks, channels: Channel.mocks, messages: [], hasUnreadMessages: true, isMuted: false, isDeafened: false, onSendMessage: { _ in }, onSendImage: { _ in }, onReadMessages: {}, onDisconnect: {}, onToggleMute: {}, onToggleDeafen: {})
}
