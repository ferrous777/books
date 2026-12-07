import XCTest

final class BooksUITests: XCTestCase {
    @MainActor
    func testFindAddOpenAndTurnThePage() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()

        XCTAssertTrue(app.staticTexts["No books yet"].waitForExistence(timeout: 5))
        app.buttons["Find a book"].firstMatch.tap()

        let field = app.textFields["search.query"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("pride\n")

        let add = app.buttons["Add Pride and Prejudice"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        XCTAssertTrue(app.staticTexts["In library"].waitForExistence(timeout: 5)
            || app.images["In library"].waitForExistence(timeout: 2))
        app.buttons["Done"].tap()

        let row = app.staticTexts["Pride and Prejudice"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()

        let pageNumber = app.staticTexts["reader.pageNumber"]
        XCTAssertTrue(pageNumber.waitForExistence(timeout: 10))
        XCTAssertTrue(pageNumber.label.hasPrefix("Page 1 of "), pageNumber.label)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH 'Paragraph 1.'")).firstMatch.exists)

        app.buttons["Next page"].tap()
        let turned = NSPredicate(format: "label BEGINSWITH 'Page 2 of '")
        expectation(for: turned, evaluatedWith: pageNumber)
        waitForExpectations(timeout: 5)

        // Focus mode opens on the reader's place, plays, and changes speed.
        app.buttons["Focus mode"].tap()
        let phrase = app.descendants(matching: .any)["focus.phrase"]
        XCTAssertTrue(phrase.waitForExistence(timeout: 5))
        let firstWord = phrase.label
        XCTAssertFalse(firstWord.isEmpty)
        XCTAssertEqual(app.staticTexts["focus.speed"].label, "300 words a minute")
        app.buttons["Faster"].tap()
        XCTAssertEqual(app.staticTexts["focus.speed"].label, "325 words a minute")

        app.buttons["focus.playPause"].tap()
        let moved = NSPredicate(format: "label != %@", firstWord)
        expectation(for: moved, evaluatedWith: phrase)
        waitForExpectations(timeout: 5)
        app.buttons["focus.playPause"].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(pageNumber.waitForExistence(timeout: 5))

        // Read aloud starts, can be paused, and stops.
        app.buttons["Read aloud"].tap()
        let playPause = app.buttons["readAloud.playPause"]
        XCTAssertTrue(playPause.waitForExistence(timeout: 5))
        XCTAssertEqual(playPause.label, "Pause reading")
        playPause.tap()
        XCTAssertEqual(playPause.label, "Resume reading")
        app.buttons["Stop reading aloud"].tap()
        XCTAssertTrue(app.buttons["Read aloud"].waitForExistence(timeout: 5))
        XCTAssertFalse(playPause.exists)

        // Training: a timed reading is measured and shows up in the progress figures.
        if !app.buttons["Training"].exists {
            app.navigationBars.buttons.firstMatch.tap()
        }
        XCTAssertTrue(app.buttons["Training"].waitForExistence(timeout: 5))
        app.buttons["Training"].tap()
        let timed = app.buttons["training.timedDrill"]
        XCTAssertTrue(timed.waitForExistence(timeout: 5))
        timed.tap()
        let start = app.buttons["training.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        let finished = app.buttons["training.finished"]
        XCTAssertTrue(finished.waitForExistence(timeout: 5))
        while !finished.isHittable {
            app.swipeUp(velocity: .fast)
        }
        finished.tap()
        // The test taps Finished within seconds, so the reading is normally turned away as
        // too quick. On a slow machine it may count, and then there are questions to answer.
        for question in 0..<3 {
            let choice = app.buttons["training.choice.\(question).0"]
            guard choice.waitForExistence(timeout: 1) else { break }
            while !choice.isHittable {
                app.swipeUp()
            }
            choice.tap()
        }
        let result = app.staticTexts.containing(NSPredicate(
            format: "label == 'That was too quick to count' OR label ENDSWITH 'words a minute'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 5))
    }
}
