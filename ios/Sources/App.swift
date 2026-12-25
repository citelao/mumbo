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
    var isSpeaking: Bool
}

struct ConversationView: View {
    var serverName: String

    var users: [User] = [
        User(name: "Ben", isSpeaking: false),
        User(name: "Frend", isSpeaking: true),
        User(name: "Another Frend With A Really Long Name So Long Indeed That It Wraps", isSpeaking: false)
    ]

    var body: some View {
        NavigationStack {
            List(users) { user in
                LabeledContent(user.name) {
                    if user.isSpeaking {
                        Text("Speaking")
                            .foregroundStyle(.green)
                    }
                }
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
