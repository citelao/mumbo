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
        }
    }
}

#Preview {
    MainMenu()
}
