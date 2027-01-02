import SwiftUI

/// Explains Mumble to people who haven't used it.
struct HelpView: View {
    static let mumbleIcon = UIImage(named: "mumble_icon")!
    /// Must be in the app, because Mumble's icon is.
    static let mumbleLicense = try! String(
        contentsOf: Bundle.main.url(forResource: "mumble_license", withExtension: "txt")!, encoding: .utf8)

    var model: ServerModel
    /// `nil` hides the link to them.
    var publicServers: PublicServerList?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                Image(uiImage: MainMenu.icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 80)
                    .frame(maxWidth: .infinity) // centers it
                    .accessibilityHidden(true) // the title already says mumbo

                VStack(alignment: .leading, spacing: 12) {
                    Text("**mumbo** is an open-source voice chat app that works with any **Mumble** server.")
                    Text("Anyone can host their own Mumble **server**, and there are 100s of public servers you are welcome to join!")
                }
                .font(.title3)

                HelpSection(title: "What is Mumble?", icon: Image(uiImage: Self.mumbleIcon)) {
                    Text("**Mumble** is voice chat that anyone can host. It's been around for a while: since 2005!")
                    Image(uiImage: Self.mumbleIcon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 56)
                        .frame(maxWidth: .infinity) // centers it
                        .accessibilityHidden(true) // the heading already says Mumble
                    Text("""
                    There are official apps, and, since the way it works is open, there are also unofficial apps, like **mumbo**. Learn more about Mumble:
                    """)
                    Link("mumble.info", destination: URL(string: "https://www.mumble.info")!)
                }

                HelpSection(title: "Do I need an account?", icon: Image(systemName: "person.crop.circle")) {
                    Text("Nope! If you have a public server's **URL**, you can join it with any **username** you like.")
                    Text("Some *private* servers may have their own **password**.")
                }

                HelpSection(title: "How do I find a server?", icon: Image(systemName: "questionmark.circle")) {
                    Text("There are 100s of public servers. Many are affiliated with particular video games or hobbies.")
                    if let publicServers {
                        NavigationLink("Browse public servers") {
                            PublicServersView(model: model, list: publicServers)
                        }
                    }
                    Text("You can also host your own!")
                }

                HelpSection(title: "Security & privacy", icon: Image(systemName: "lock")) {
                    Text("Mumble connections are **always encrypted** between you and the server. Only people connected to your server can hear what you say.")
                    Text("Of course, public servers are public: anyone who joins them (and the people who run them) will be able to hear what you say. Whoever runs a server can see your username and IP address, and can listen in or record.")
                    Text("This app, **mumbo**, does not collect any data about you whatsoever. Your data (for example, saved servers and passwords) stays on your device.")
                }

                HelpSection(title: "Learn more", icon: Image(systemName: "book")) {
                    Link("mumbo homepage", destination: URL(string: "https://github.com/citelao/mumbo")!)
                    Link("mumble.info", destination: URL(string: "https://www.mumble.info")!)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("mumbo isn't affiliated with the Mumble project. The Mumble icon is by Martin Skilnand.")
                        .foregroundStyle(.secondary)
                    NavigationLink("Mumble license") {
                        ScrollView {
                            Text(Self.mumbleLicense)
                                .padding()
                        }
                        .navigationTitle("Mumble license")
                    }
                }
                .font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        .navigationTitle("What is mumbo?")
    }
}

/// A heading with anything you like below it: text, images, links…
private struct HelpSection<Content: View>: View {
    var title: String
    var icon: Image
    @ViewBuilder var content: Content
    @ScaledMetric(relativeTo: .headline) private var iconSize = 22

    init(title: String, icon: Image, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(title)
            } icon: {
                icon
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
            }
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

#Preview("Help") {
    NavigationStack {
        HelpView(model: .mock(recentServers: []), publicServers: .mock)
    }
}
