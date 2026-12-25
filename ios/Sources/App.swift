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
        VStack {
            Text("Connect to Server")
                .font(.largeTitle)

            Form {
                Section {
                    LabeledContent("URL") {
                        TextField("localhost:64738", text: .constant(""))
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                    }

                    LabeledContent("Password") {
                        SecureField("Required", text: .constant(""))
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                    }
                } footer: {
                    Text("Connects to port :64738 if none is specified.")
                        .foregroundStyle(.secondary)
                }

                Section {
                    LabeledContent("Username") {
                        TextField("cool_user", text: .constant(""))
                            .textFieldStyle(RoundedBorderTextFieldStyle())
                    }
                }
            }

            Spacer()

            Button("Connect to server") {
                // Connect to server.
            }
        }
    }
}

struct User: Identifiable {
    var id = UUID()
    var name: String
    var isSpeaking: Bool
}

struct ConversationView: View {
    var users: [User] = [
        User(name: "Ben", isSpeaking: false),
        User(name: "Frend", isSpeaking: true),
        User(name: "Another Frend With A Really Long Name So Long Indeed That It Wraps", isSpeaking: false)
    ]

    var body: some View {
        VStack {
            Text("Conversation")
                .font(.largeTitle)

            List(users) { user in
                HStack {
                    Text(user.name)
                    if user.isSpeaking {
                        Spacer()
                        Text("Speaking")
                            .foregroundColor(.green)
                    }
                }
            }

            Spacer()

            // Action menu:
            // Mute, deafen, disconnect
            // Icons for each
            HStack {
                Button(action: {
                    // Mute action
                }) {
                    // Bigger icon for visibility
                    Image(systemName: "mic.slash")
                        .font(.title)

                }
                Button(action: {
                    // Deafen action
                }) {
                    Image(systemName: "headphones")
                        .font(.title)
                }

                Spacer()

                Button(action: {
                    // Disconnect action
                }) {
                    Image(systemName: "phone.down")
                        .font(.title)
                }
            }
                .padding()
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
    ConversationView()
}
