import XCTest

/// Line Smoothness in Settings: the strip slides anywhere between its ends and keeps the choice, and the slip under it keeps what is
/// written on it until Clear and takes a finger only when Draw With lets fingers draw.
@MainActor
final class LineSmoothnessSettingsUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-storageRoot", "smoothness", "-resetStorage", "-seedLibrary", "3", "-appearance", "light"] + extra
        app.launch()
        XCTAssertTrue(app.buttons["notebook.Physics II 3"].waitForExistence(timeout: 30))
        return app
    }

    /// The Settings page, scrolled from its edge so the slip, which never scrolls it, is not in the way.
    private func page(_ app: XCUIApplication) -> XCUIElement {
        app.scrollViews.containing(.any, identifier: "settings.pencil.smoothness").firstMatch
    }

    private func scroll(_ app: XCUIApplication, from: CGFloat, to: CGFloat) {
        let page = page(app)
        page.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: from))
            .press(forDuration: 0.05, thenDragTo: page.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: to)))
    }

    /// Opens Settings with the strip and the whole slip on screen.
    @discardableResult
    private func openStrip(_ app: XCUIApplication) -> XCUIElement {
        let settings = app.buttons["Settings"].firstMatch
        if !settings.waitForExistence(timeout: 10) || !settings.isHittable { app.buttons["ToggleSidebar"].firstMatch.tap() }
        settings.tap()
        let strip = app.element("settings.pencil.smoothness")
        XCTAssertTrue(strip.waitForExistence(timeout: 10), "Settings has the Line Smoothness strip")
        showSlip(app)
        return strip
    }

    private func showSlip(_ app: XCUIApplication) {
        let strip = app.element("settings.pencil.smoothness"), pad = app.element("settings.pencil.smoothness.pad")
        for _ in 0..<6 where !pad.exists || pad.frame.maxY > page(app).frame.maxY - 60 { scroll(app, from: 0.75, to: 0.45) }
        XCTAssertTrue(strip.isHittable && pad.isHittable, "the strip and the slip are on screen")
    }

    /// A place on the strip, from -1 at its sharp end to 1 at its round one: the knob is 14 pt wide and slides the rest.
    private func place(_ value: CGFloat, on strip: XCUIElement) -> XCUICoordinate {
        let x = 7 + (strip.frame.width - 14) * (value + 1) / 2
        return strip.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: strip.frame.height / 2))
    }

    private func assertReads(_ strip: XCUIElement, _ way: String, about percent: Int, _ message: String, line: UInt = #line) {
        let value = strip.value as? String ?? "", read = Int(value.filter(\.isNumber)) ?? -1
        XCTAssertTrue(value.hasPrefix(way) && abs(read - percent) <= 3, "\(message): \(value)", line: line)
    }

    func testTheStripSlidesAnywhereBetweenItsEndsAndKeepsIt() throws {
        let app = launch()
        var strip = openStrip(app)
        XCTAssertEqual(strip.value as? String, "Standard", "PencilKit's own line to begin with")

        place(-1, on: strip).tap()
        XCTAssertEqual(strip.value as? String, "Sharper 100%")
        attach("sharpest")
        place(1, on: strip).tap()
        XCTAssertEqual(strip.value as? String, "Rounder 100%")
        attach("roundest")
        for (value, way, percent) in [(-0.7, "Sharper", 70), (-0.3, "Sharper", 30), (0.25, "Rounder", 25), (0.6, "Rounder", 60)] as [(CGFloat, String, Int)] {
            place(value, on: strip).tap()
            assertReads(strip, way, about: percent, "a tap between the ends stays where it is")
        }
        place(0, on: strip).tap()
        XCTAssertEqual(strip.value as? String, "Standard", "tapping its mark goes back to Standard")

        place(0, on: strip).press(forDuration: 0.05, thenDragTo: place(1, on: strip).withOffset(CGVector(dx: 10, dy: 0)), withVelocity: 300, thenHoldForDuration: 0.1)
        XCTAssertEqual(strip.value as? String, "Rounder 100%", "the knob slides to the far end")
        // From away from the knob, which then comes under the finger; held by the knob, it trails by what the finger moved before it was a slide.
        place(0.5, on: strip).press(forDuration: 0.05, thenDragTo: place(0, on: strip).withOffset(CGVector(dx: 3, dy: 0)), withVelocity: 300, thenHoldForDuration: 0.1)
        XCTAssertEqual(strip.value as? String, "Standard", "let go close by the middle, it is the middle")
        place(-0.8, on: strip).press(forDuration: 0.05, thenDragTo: place(-0.4, on: strip), withVelocity: 300, thenHoldForDuration: 0.1)
        assertReads(strip, "Sharper", about: 40, "let go anywhere else, it stays there")
        let chosen = strip.value as? String
        attach("slid-between")

        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(strip.waitForNonExistence(timeout: 5))
        strip = openStrip(app)
        XCTAssertEqual(strip.value as? String, chosen, "the choice is kept when Settings opens again")
    }

    func testTheSlipKeepsWritingUntilClear() throws {
        let app = launch(["-lineSmoothness", "rounder", "-drawingInput", "anyInput"])
        let strip = openStrip(app)
        XCTAssertEqual(strip.value as? String, "Rounder 50%", "Rounder as it was saved when there were four stops is halfway")
        let pad = app.element("settings.pencil.smoothness.pad"), clear = app.buttons["settings.pencil.smoothness.clear"]
        XCTAssertEqual(pad.value as? String, "Sample", "before anything is written the slip shows the sample and the hint")
        XCTAssertFalse(clear.exists)
        attach("slip-sample-rounder")

        let before = pad.frame
        pad.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.2))
            .press(forDuration: 0.05, thenDragTo: pad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)), withVelocity: 300, thenHoldForDuration: 0.05)
        XCTAssertTrue(clear.waitForExistence(timeout: 5), "Clear comes once something is written")
        XCTAssertEqual(pad.frame, before, "writing down the slip doesn't scroll Settings")
        pad.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.25))
            .press(forDuration: 0.05, thenDragTo: pad.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.6)), withVelocity: 300, thenHoldForDuration: 0.05)
        XCTAssertEqual(pad.value as? String, "2 strokes", "both strokes are on the slip once they are reshaped")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertEqual(pad.value as? String, "2 strokes", "the slip leaves nothing for Undo to take back")
        attach("slip-written")

        scroll(app, from: 0.8, to: 0.6)
        XCTAssertLessThan(pad.frame.minY, before.minY - 40, "Settings still scrolls from beside the slip")
        scroll(app, from: 0.6, to: 0.8)

        clear.tap()
        XCTAssertEqual(pad.value as? String, "Sample", "Clear brings the sample and the hint back")
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
        attach("slip-cleared")
    }

    func testTheSlipFollowsDrawWith() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .phone, "an iPhone that has never seen a Pencil has no Draw With")
        let app = launch()
        openStrip(app)
        let pad = app.element("settings.pencil.smoothness.pad"), clear = app.buttons["settings.pencil.smoothness.clear"]
        let pencilOnly = app.buttons["Apple Pencil Only"].firstMatch, fingers = app.buttons["Pencil and Finger"].firstMatch
        XCTAssertTrue(pencilOnly.isHittable, "Draw With is on screen above the slip")
        pencilOnly.tap()
        XCTAssertEqual(pad.value as? String, "Sample")

        let before = pad.frame
        pad.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.8))
            .press(forDuration: 0.05, thenDragTo: pad.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: -0.4)))
        XCTAssertLessThan(pad.frame.minY, before.minY - 60, "with Apple Pencil Only a finger on the slip scrolls Settings")
        XCTAssertEqual(pad.value as? String, "Sample", "and writes nothing")
        XCTAssertFalse(clear.exists)
        attach("pencil-only-finger-scrolled")

        for _ in 0..<4 where !fingers.isHittable { scroll(app, from: 0.3, to: 0.7) }
        fingers.tap()
        showSlip(app)
        let shown = pad.frame
        pad.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.25))
            .press(forDuration: 0.05, thenDragTo: pad.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)), withVelocity: 300, thenHoldForDuration: 0.05)
        XCTAssertTrue(clear.waitForExistence(timeout: 5), "with Pencil and Finger, chosen in the same sheet, the finger writes")
        XCTAssertEqual(pad.value as? String, "1 stroke")
        XCTAssertEqual(pad.frame, shown, "and Settings stays put")
        attach("pencil-and-finger-written")
    }
}
