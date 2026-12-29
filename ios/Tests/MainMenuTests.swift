import Testing
@testable import Mumbo

@MainActor
struct MainMenuTests {
    @Test func theIconIsInTheApp() {
        #expect(MainMenu.icon.size.width > 0) // crashes if it's missing
    }
}
