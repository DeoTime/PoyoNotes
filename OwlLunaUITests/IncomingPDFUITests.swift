import XCTest

/// A PDF shared in (`-sharePDF`, as Files leaves one) asks on a sheet, as Import PDF does: a new notebook in a course, or after a notebook's last page.
@MainActor
final class IncomingPDFUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func launch(_ root: String, notebooks: Int = 3, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-storageRoot", root, "-resetStorage", "-seedLibrary", "\(notebooks)", "-sharePDF", "Lecture 4",
                               "-keepUndoVisible", "-appearance", "light"] + extra
        app.launch()
        return app
    }

    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func labelled(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// The sheet once it is up, on New Notebook.
    private func sheet(_ app: XCUIApplication) -> XCUIElement {
        let confirm = app.buttons["importPDF.confirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 40), "the sheet asks where the PDF goes")
        return confirm
    }

    private func choose(_ title: String, in app: XCUIApplication) {
        let confirm = sheet(app)
        app.buttons["importPDF.existing"].tap()
        let notebook = app.buttons["importPDF.notebook.\(title)"]
        XCTAssertTrue(notebook.waitForExistence(timeout: 10))
        notebook.tap()
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()
    }

    func testANewNotebookGoesIntoTheCourseChosenUnderTheNameTyped() {
        let app = launch("importnew")
        let confirm = sheet(app)
        XCTAssertTrue(app.element("importPDF.file").label.contains("Lecture 4.pdf"), "it names the file as it came")
        XCTAssertTrue(app.buttons["importPDF.new"].isSelected)
        XCTAssertTrue(app.buttons["importPDF.course."].isSelected, "no course is on show")
        let name = app.textFields["importPDF.name"]
        XCTAssertEqual(name.value as? String, "Lecture 4")
        attach("import-new")
        name.tap()
        name.typeText(" notes\n")
        let physics = app.buttons["importPDF.course.Physics"]
        physics.tap()
        XCTAssertTrue(physics.isSelected)
        confirm.tap()
        XCTAssertTrue(app.element("incomingPDF.slip").waitForExistence(timeout: 30))
        XCTAssertTrue(labelled(app, "“Lecture 4 notes” is in Physics").exists)
        attach("import-made")
        app.buttons["incomingPDF.slip.open"].tap()
        let ribbon = app.buttons["editor.ribbon"]
        XCTAssertTrue(ribbon.waitForExistence(timeout: 20))
        XCTAssertEqual(ribbon.label, "Page 1 of 3")
    }

    func testACourseCanBeMadeOnTheSpot() {
        let app = launch("importcourse")
        let confirm = sheet(app)
        app.buttons["importPDF.newCourse"].tap()
        XCTAssertTrue(app.buttons["Create"].firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        attach("import-new-course")
        // Its field is ready to type in. Return, since the keyboard that typing here hides can move the card from under a tap.
        app.typeText("Chemistry\n")
        let chemistry = app.buttons["importPDF.course.Chemistry"]
        XCTAssertTrue(chemistry.waitForExistence(timeout: 10))
        XCTAssertTrue(chemistry.isSelected, "the new course is chosen")
        confirm.tap()
        XCTAssertTrue(labelled(app, "“Lecture 4” is in Chemistry").waitForExistence(timeout: 30))
    }

    func testTheCourseOnShowIsChosenAndItsPageHasImportPDF() {
        let app = launch("importonshow", extra: ["-sharePDFAfter", "20"])
        XCTAssertTrue(app.buttons["notebook.Cell Biology 1"].waitForExistence(timeout: 30))
        let biology = app.element("folder.Biology"), back = app.buttons["library.back"].firstMatch
        if back.exists, back.isHittable { back.tap() } else if !biology.isHittable { app.buttons["ToggleSidebar"].firstMatch.tap() }
        XCTAssertTrue(biology.waitForExistence(timeout: 10))
        biology.tap()
        XCTAssertTrue(app.buttons["course.importPDF"].waitForExistence(timeout: 10))
        attach("course-import-button")
        let confirm = sheet(app)
        XCTAssertTrue(app.buttons["importPDF.course.Biology"].isSelected)
        confirm.tap()
        XCTAssertTrue(labelled(app, "“Lecture 4” is in Biology").waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["notebook.Lecture 4"].waitForExistence(timeout: 10))
    }

    func testChoosingANotebookAddsThePagesAndOpenGoesToTheFirstNewPage() {
        let app = launch("importadd")
        choose("Cell Biology 1", in: app)
        XCTAssertTrue(app.element("incomingPDF.slip").waitForExistence(timeout: 30), "the slip says where the pages went")
        XCTAssertTrue(labelled(app, "Added 3 pages to “Cell Biology 1”").exists)
        attach("import-added")
        XCTAssertFalse(app.buttons["notebook.Lecture 4"].exists, "no notebook was made of the PDF")
        app.buttons["incomingPDF.slip.open"].tap()
        let ribbon = app.buttons["editor.ribbon"]
        XCTAssertTrue(ribbon.waitForExistence(timeout: 20))
        wait(for: [expectation(for: NSPredicate(format: "label == 'Page 2 of 4'"), evaluatedWith: ribbon)], timeout: 15)
    }

    func testTheNotebooksCanBeSearchedByTitleAndCourse() {
        let app = launch("importsearch", notebooks: 6)
        let confirm = sheet(app)
        app.buttons["importPDF.existing"].tap()
        let latest = app.buttons["importPDF.notebook.Cell Biology 1"], other = app.buttons["importPDF.notebook.Studio Notes 2"]
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        XCTAssertTrue(latest.label.contains("1 page"), latest.label)
        XCTAssertFalse(confirm.isEnabled, "nothing is chosen yet")
        attach("import-existing")
        let search = app.searchFields["importPDF.search"]
        search.tap()
        search.typeText("biology")
        XCTAssertTrue(other.waitForNonExistence(timeout: 5), "the search narrows the list")
        XCTAssertTrue(latest.exists)
    }

    func testALockedPDFAsksForItsPasswordOnceTheSheetHasGone() {
        let app = launch("importlocked", extra: ["-sharePDFPassword", "owl"])
        sheet(app).tap()
        let password = app.secureTextFields["pdfImport.password"]
        XCTAssertTrue(password.waitForExistence(timeout: 20), "the notice shows itself after the sheet")
        attach("import-locked")
        password.tap()
        password.typeText("owl\n")
        XCTAssertTrue(labelled(app, "“Lecture 4” is in the library").waitForExistence(timeout: 30))
    }

    func testCancelImportsNothing() {
        let app = launch("importcancel")
        let confirm = sheet(app)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 10))
        sleep(3)
        XCTAssertFalse(app.buttons["notebook.Lecture 4"].exists, "no notebook was made")
        XCTAssertFalse(app.element("incomingPDF.slip").exists, "nothing was added")
        XCTAssertFalse(app.element("pdfImport.progress").exists)
        XCTAssertTrue(app.buttons["notebook.Cell Biology 1"].exists)
    }

    func testOverAnOpenEditorItsOwnNotebookIsChosenAndGoesToTheNewPages() {
        let app = launch("importeditor", extra: ["-sharePDFAfter", "12"])
        let notebook = app.buttons["notebook.Cell Biology 1"]
        XCTAssertTrue(notebook.waitForExistence(timeout: 30))
        notebook.tap()
        let ribbon = app.buttons["editor.ribbon"]
        XCTAssertTrue(ribbon.waitForExistence(timeout: 20))
        XCTAssertEqual(ribbon.label, "Page 1 of 1")
        let confirm = sheet(app)
        app.buttons["importPDF.existing"].tap()
        let mine = app.buttons["importPDF.notebook.Cell Biology 1"]
        XCTAssertTrue(mine.waitForExistence(timeout: 10), "the sheet comes over the editor")
        XCTAssertTrue(mine.isSelected, "the notebook on show is chosen")
        attach("import-over-editor")
        confirm.tap()
        wait(for: [expectation(for: NSPredicate(format: "label == 'Page 2 of 4'"), evaluatedWith: ribbon)], timeout: 30)
        XCTAssertFalse(app.element("incomingPDF.slip").exists, "the notebook is already open, so no slip to open it")
    }

    func testOverAnOpenEditorAnotherNotebookOpensFromTheSlip() {
        let app = launch("importother", extra: ["-sharePDFAfter", "12"])
        let notebook = app.buttons["notebook.Cell Biology 1"]
        XCTAssertTrue(notebook.waitForExistence(timeout: 30))
        notebook.tap()
        let ribbon = app.buttons["editor.ribbon"]
        XCTAssertTrue(ribbon.waitForExistence(timeout: 20))
        choose("Studio Notes 2", in: app)
        let open = app.buttons["incomingPDF.slip.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 30), "the slip shows over the editor")
        sleep(1)
        attach("import-slip-over-editor")
        XCTAssertEqual(ribbon.label, "Page 1 of 1", "the notebook on show is left alone")
        open.tap()
        wait(for: [expectation(for: NSPredicate(format: "label == 'Page 3 of 5'"), evaluatedWith: app.buttons["editor.ribbon"])], timeout: 30)
    }
}
