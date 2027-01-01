import Testing
@testable import Mumbo

@MainActor
struct HelpViewTests {
    @Test func mumblesIconAndLicenseAreInTheApp() {
        #expect(HelpView.mumbleIcon.size.width > 0) // crashes if it's missing
        #expect(HelpView.mumbleLicense.contains("The Mumble Developers"))
    }
}
