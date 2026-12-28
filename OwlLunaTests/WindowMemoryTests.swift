import XCTest
@testable import OwlLuna

@MainActor
final class WindowMemoryTests: XCTestCase {
    func testAWindowKnowsWhetherItWillReopenANotebook() {
        let scene = "launch-\(UUID().uuidString)", notebook = UUID()
        defer { WindowMemory.keep(only: []) }
        XCTAssertFalse(WindowMemory.reopens(in: scene), "nothing kept, nothing noted")
        XCTAssertTrue(WindowMemory.reopens(in: scene, fallback: notebook.uuidString), "nothing kept yet, so the scene's own note counts")
        WindowMemory.remember(notebook, beside: nil, in: scene)
        XCTAssertTrue(WindowMemory.reopens(in: scene))
        WindowMemory.remember(nil, beside: nil, in: scene)
        XCTAssertFalse(WindowMemory.reopens(in: scene, fallback: notebook.uuidString), "back in the library: what is kept here wins over an older note")
    }
}
