import SwiftUI

/// Explains Mumble to people who haven't used it.
struct HelpView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("**mumbo** is an open-source voice chat app that works with any **Mumble** server.")
                    .font(.title3)
                
                Text("Anyone can host their own Mumble **server**, and there are hundreds of public servers you are welcome to join!")
                    .font(.title3)
                
                HelpSection(title: "What is Mumble?", icon: "headphones") {
                    Text("""
                        **Mumble** is a voice chat app. It's been around for a while: since 2005! There are official apps, and, since the way it works is open, there are also unofficial apps, like **mumbo**.
                        
                        Learn more about Mumble:
                        """)
                    Link("mumble.info", destination: URL(string: "https://www.mumble.info")!)
                }

                HelpSection(title: "Do I need an account?", icon: "person.crop.circle") {
                    Text("""
                         Nope! If you have a public server's **URL**, you can join it with any **username** you like.
                         
                         Some private *servers* may have their own **password**. And, once you connect to a server, you can often *register* to prevent others from taking your username.
                         """)
                }
                
                HelpSection(title: "How do I find a server?", icon: "questionmark.circle") {
                    Text("""
                        There are hundreds of public servers. Many are affiliated with particular video games or hobbies. 
                        
                        You can also host your own! Find public servers online:
                        """)
                    Link("mumist.eu", destination: URL(string: "https://mumist.eu")!)
                }

                HelpSection(title: "Security & privacy", icon: "lock") {
                    Text("""
                         Mumble connections are **always encrypted.** Only people connected to your server can hear what you say.
                         
                         Of course, public servers are public: anyone who joins them (and the people who run them) will be able to hear what you say.
                         
                         **mumbo** does not collect any data about you whatsoever. Your conversations are entirely up to you. Everything is private and stays on your device.
                         """)
                }
                
                // gh link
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
        VStack(alignment: .leading, spacing: 8) {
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
