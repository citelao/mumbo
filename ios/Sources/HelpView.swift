import SwiftUI

/// Explains Mumble to people who haven't used it.
struct HelpView: View {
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
                    Text("Anyone can host their own Mumble **server**, and there are hundreds of public servers you are welcome to join!")
                }
                .font(.title3)

                HelpSection(title: "What is Mumble?", icon: "headphones") {
                    Text("**Mumble** is voice chat that anyone can host. It's been around for a while: since 2005! There are official apps, and, since the way it works is open, there are also unofficial apps, like **mumbo**.")
                    Text("Learn more about Mumble:")
                    Link("mumble.info", destination: URL(string: "https://www.mumble.info")!)
                }

                HelpSection(title: "Do I need an account?", icon: "person.crop.circle") {
                    Text("Nope! If you have a public server's **URL**, you can join it with any **username** you like.")
                    Text("Some *private* servers may have their own **password**.")
                }

                HelpSection(title: "How do I find a server?", icon: "questionmark.circle") {
                    Text("There are hundreds of public servers. Many are affiliated with particular video games or hobbies.")
                    Text("You can browse some here:")
                    Link("mumist.eu", destination: URL(string: "https://mumist.eu")!)
                    Text("You can also host your own!")
                }

                HelpSection(title: "Security & privacy", icon: "lock") {
                    Text("Mumble connections are **always encrypted** between you and the server. Only people connected to your server can hear what you say.")
                    Text("Of course, public servers are public: anyone who joins them (and the people who run them) will be able to hear what you say. Whoever runs a server can see your username and IP address, and can listen in or record.")
                    Text("This app, **mumbo** does not collect any data about you whatsoever. Your data (for example, saved servers and passwords) stays on your device.")
                }

                HelpSection(title: "Learn more", icon: "book") {
                    Link("mumbo homepage", destination: URL(string: "https://github.com/citelao/mumbo")!)
                    Link("mumble.info", destination: URL(string: "https://www.mumble.info")!)
                }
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
    var icon: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title, systemImage: icon)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content
        }
    }
}

#Preview("Help") {
    NavigationStack {
        HelpView()
    }
}
