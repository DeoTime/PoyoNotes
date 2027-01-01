import XCTest
@testable import OwlLuna

@MainActor
final class AppIconTests: XCTestCase {
    /// The spare has to be declared in the generated Info.plist, or the system refuses to change icons. Nothing else is there to choose.
    func testTheOnlyAlternateIsTheSpare() throws {
        let icons = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: Device.isPhone ? "CFBundleIcons" : "CFBundleIcons~ipad") as? [String: Any])
        let alternates = try XCTUnwrap(icons["CFBundleAlternateIcons"] as? [String: Any])
        XCTAssertEqual(Array(alternates.keys), [HomeIcon.spare])
        let primary = try XCTUnwrap(icons["CFBundlePrimaryIcon"] as? [String: Any])
        XCTAssertEqual(primary["CFBundleIconName"] as? String, "AppIcon")
    }

    func testTheAboutMarkLoadsForLightAndDark() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            XCTAssertNotNil(UIImage(named: "AppMark", in: .main, compatibleWith: UITraitCollection(userInterfaceStyle: style)), "\(style.rawValue)")
        }
    }

    func testAnOwlGivesWayToTheAppsOwnIcon() async {
        let home = Home("AppIcon-Cobalt")
        await home.icon.settle()
        XCTAssertNil(home.name)
        XCTAssertEqual(home.asked, [nil])
        await home.icon.settle()
        XCTAssertEqual(home.asked, [nil], "it is only done once")
    }

    func testAnOwlThatStaysGivesWayToTheSpare() async {
        for refusal in [Home.Refusal.silent, .error] {
            let home = Home("AppIcon-Moss", refusingPrimary: refusal)
            await home.icon.settle()
            XCTAssertEqual(home.name, HomeIcon.spare)
            XCTAssertEqual(home.asked, [nil, HomeIcon.spare])
            await home.icon.settle()
            XCTAssertEqual(home.asked.count, 2, "the spare is left alone")
        }
    }

    func testTheAppsOwnIconIsLeftAlone() async {
        let home = Home(nil)
        await home.icon.settle()
        XCTAssertEqual(home.asked, [])
    }

    /// A Home Screen that remembers what it was asked for, and may refuse to go back to the primary icon.
    @MainActor
    private final class Home {
        enum Refusal: Error { case silent, error }

        var name: String?
        var asked: [String?] = []
        private let refusal: Refusal?

        init(_ name: String?, refusingPrimary refusal: Refusal? = nil) {
            self.name = name
            self.refusal = refusal
        }

        var icon: HomeIcon {
            HomeIcon(chosen: { self.name }, choose: { try self.change(to: $0) })
        }

        private func change(to new: String?) throws {
            asked.append(new)
            if new == nil, let refusal {
                if refusal == .error { throw refusal }
                return
            }
            name = new
        }
    }
}
