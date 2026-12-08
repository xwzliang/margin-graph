import XCTest

final class MobileTests: XCTestCase {
  func testStudy() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(
        button.waitForExistence(timeout: 8), "Missing " + name + " " + app.debugDescription)
      button.tap()
    }
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'"))
      .firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12), app.debugDescription)
    notebook.tap()
    tap("Next page")
    tap("Find")
    let field = app.textFields["Find in PDF"]
    field.tap()
    field.typeText("Active recall\n")
    tap("Excerpt")
    tap("Save")
    tap("Map")
    tap("Active recall")
    tap("Cancel")
    tap("Outline")
    tap("Active recall")
    tap("Cancel")
    tap("More")
    tap("Review")
    tap("Show answer")
    tap("Good")
    XCTAssertTrue(app.staticTexts["No cards due"].waitForExistence(timeout: 5))
    tap("Done")
    tap("More")
    tap("Review")
    XCTAssertTrue(app.staticTexts["No cards due"].waitForExistence(timeout: 5))
  }
}

extension MobileTests {
  func testIndependentNotebook() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    XCTAssertTrue(app.buttons["Add"].waitForExistence(timeout: 12))
    app.buttons["Add"].tap()
    app.buttons["New notebook"].tap()
    let name = app.textFields["Name"]
    name.tap()
    name.typeText("Research")
    app.buttons["Create"].tap()
    XCTAssertTrue(app.navigationBars["Research"].waitForExistence(timeout: 5), app.debugDescription)
    app.buttons["New card"].tap()
    let title = app.textFields["Title"]
    XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
    title.tap()
    title.typeText("First idea")
    app.buttons["Save"].tap()
    XCTAssertTrue(app.buttons["First idea"].waitForExistence(timeout: 5), app.debugDescription)
    app.buttons["Map"].tap()
    app.buttons["Zoom out"].tap()
    app.buttons["First idea"].tap()
    app.buttons["Cancel"].tap()
    app.buttons["More"].tap()
    for label in ["Review", "Share Markdown", "Share OPML", "Share Org"] {
      let item = app.buttons[label]
      XCTAssertTrue(item.exists)
      XCTAssertTrue(app.frame.contains(item.frame))
    }
  }
}

extension MobileTests {
  func testImageExcerptAndTransferMenu() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'"))
      .firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12))
    app.buttons["Libraries"].tap()
    for label in ["Import library folder", "Export library with files"] {
      let item = app.buttons[label]
      XCTAssertTrue(item.waitForExistence(timeout: 5))
      XCTAssertTrue(app.frame.contains(item.frame))
    }
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.85)).tap()
    notebook.tap()
    XCTAssertTrue(app.buttons["Excerpt"].waitForExistence(timeout: 5))
    app.buttons["More"].tap()
    app.buttons["Capture image excerpt"].tap()
    let crop = app.otherElements["Page crop"].firstMatch
    XCTAssertTrue(crop.waitForExistence(timeout: 5), app.debugDescription)
    crop.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.1)).press(
      forDuration: 0.15,
      thenDragTo: crop.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.45)))
    app.buttons["Save"].tap()
    let card = app.buttons["Image · Page 1"]
    XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
    card.tap()
    XCTAssertTrue(app.images["Image excerpt"].waitForExistence(timeout: 5), app.debugDescription)
  }
}
