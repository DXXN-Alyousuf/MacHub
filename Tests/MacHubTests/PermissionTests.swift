import Foundation
import Testing
@testable import MacHub

/// macOS renamed the Accessibility permission in 27.0 and in 27.3. The wrong name sends people to the wrong page.
@Test(arguments: [(14, 0, "Accessibility", false), (26, 9, "Accessibility", false),
                  (27, 0, "Device Control and Data Access", false), (27, 2, "Device Control and Data Access", false),
                  (27, 3, "System & App Protection Override", true), (28, 0, "System & App Protection Override", true)])
func thePermissionHasTheNameThisMacOSShows(major: Int, minor: Int, name: String, needsSteps: Bool) {
    let page = Permission.accessibilityPage(on: OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 1))
    #expect(page.name == name)
    #expect((page.steps != nil) == needsSteps)
}

@Test func theAppShowsTheNameOfThisMac() {
    #expect(Permission.accessibility.title == Permission.accessibilityPage().name)
}
