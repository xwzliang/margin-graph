import GameController
import PDFKit
import XCTest

final class MobileTests: XCTestCase {
  override func setUp() {
    super.setUp()
    // A failed assertion with continueAfterFailure = false can bypass Swift
    // defer. Don't leave the next test in the failed test's rotated layout.
    let prior = XCUIDevice.shared.orientation
    let original = prior.isValidInterfaceOrientation ? prior : .portrait
    addTeardownBlock {
      let device = XCUIDevice.shared
      if device.orientation != original { device.orientation = original }
    }
  }

  func testAppShortcutDestinations() {
    continueAfterFailure = false
    let app = XCUIApplication()
    XCUIDevice.shared.orientation = .portrait
    app.launchArguments = ["-isolatedStudyTest", "-emptyShelf", "-sampleThoughtIntent", "-TestAppearance", "light"]
    app.launch()
    let match = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'zettelMatch.'")).firstMatch
    XCTAssertTrue(match.waitForExistence(timeout: 10), app.debugDescription)
    XCTAssertTrue(match.label.contains("tidal observation"), match.label)
    XCTAssertTrue(match.isHittable && app.frame.contains(match.frame))
    captureNotebookShelf("Shortcut search")
    app.terminate()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview", "-sampleDueIntent", "-TestAppearance", "dark"]
    app.launch()
    let review = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Review library'")).firstMatch
    XCTAssertTrue(review.waitForExistence(timeout: 10), app.debugDescription)
    captureNotebookShelf("Shortcut reviews")
    review.tap()
    XCTAssertTrue(app.buttons["Show Answer"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
  }

  func testNotesRowSwipesAndUndo() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), name + app.debugDescription)
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), name + app.debugDescription)
      button.tap()
    }
    for mode in ["light", "dark"] {
      app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle",
                             "-sampleZettelConnections", "-TestAppearance", mode]
      app.launch()
      tap("library-Notes")
      tap("Literature")
      let river = app.buttons.matching(NSPredicate(format: "label CONTAINS 'River surveys reveal'")).firstMatch
      XCTAssertTrue(river.waitForExistence(timeout: 8), app.debugDescription)
      if UIDevice.current.userInterfaceIdiom == .phone {
        river.swipeRight()
        captureNotebookShelf(mode + " swipe leading")
        tap("Bookmark")
        XCTAssertTrue(app.buttons["#bookmark"].firstMatch.waitForExistence(timeout: 4), app.debugDescription)
        tap("swipe.undo")
        XCTAssertTrue(app.buttons["#bookmark"].firstMatch.waitForNonExistence(timeout: 4))
        river.swipeLeft()
        tap("Tag")
        let alert = app.alerts["Add Tags"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.textFields.firstMatch.typeText("tidal")
        alert.buttons["Add"].tap()
        XCTAssertTrue(app.buttons["#tidal"].firstMatch.waitForExistence(timeout: 4), app.debugDescription)
        river.swipeLeft()
        captureNotebookShelf(mode + " swipe trailing")
        tap("Delete")
        XCTAssertTrue(river.waitForNonExistence(timeout: 4))
        captureNotebookShelf(mode + " swipe undo")
        tap("swipe.undo")
        XCTAssertTrue(river.waitForExistence(timeout: 4))
        river.swipeRight()
        let review = app.buttons.matching(NSPredicate(format: "label == 'Review' AND identifier != 'library-Review'")).firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 4), app.debugDescription)
        review.tap()
        XCTAssertTrue(app.staticTexts["Enrolled in Review"].waitForExistence(timeout: 4))
        tap("library-Review")
        XCTAssertTrue(app.buttons["review.zettel"].waitForExistence(timeout: 5))
      } else {
        river.tap()
        XCTAssertTrue(app.textFields["Abstract"].firstMatch.waitForExistence(timeout: 5))
        captureNotebookShelf(mode + " wide Notes")
      }
      app.terminate()
    }
  }

  func testInterfaceTheme() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleShelfFolders", "-cloudPickerTest"]
    app.launch()
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), name)
      XCTAssertTrue(item.isHittable && app.frame.contains(item.frame), name)
      return item
    }
    button("Settings").tap()
    button("Dark").tap()
    XCTAssertTrue(button("Dark").isSelected)
    captureNotebookShelf("Dark settings")
    button("Done").tap()
    app.terminate()
    app.launch()
    button("Settings").tap()
    XCTAssertTrue(button("Dark").isSelected)
    XCUIDevice.shared.orientation = .landscapeLeft
    button("Light").tap()
    XCTAssertTrue(button("Light").isSelected)
    captureNotebookShelf("Light settings")
    button("System").tap()
    XCTAssertTrue(button("System").isSelected)
    button("Done").tap()
    XCTAssertTrue(button("Settings").exists)
  }

  func testCloudConnectionTransfer() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleShelfFolders", "-cloudPickerTest"]
    app.launch()
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), name)
      XCTAssertTrue(app.frame.contains(item.frame), name)
      return item
    }
    button("Cloud options for Field notes").tap()
    button("Account").tap()
    XCTAssertTrue(button("Import Connection…").isEnabled)
    captureNotebookShelf("Transfer account")
    button("Export Connection…").tap()
    XCTAssertFalse(button("Save File…").isEnabled)
    XCTAssertTrue(app.secureTextFields["Transfer password"].exists)
    XCTAssertTrue(app.secureTextFields["Confirm password"].exists)
    captureNotebookShelf("Export connection")
    XCUIDevice.shared.orientation = .landscapeLeft
    XCTAssertTrue(button("Cancel").exists)
    captureNotebookShelf("Export landscape")
    XCUIDevice.shared.orientation = .portrait
    button("Cancel").tap()
    XCTAssertTrue(button("Export Connection…").isEnabled)
    button("Disconnect").tap()
    XCTAssertTrue(button("Import Connection…").isEnabled)
    XCTAssertFalse(app.buttons["Export Connection…"].exists)
  }

  func testPullToSyncTestingShelf() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleShelfFolders", "-cloudPickerTest"]
    app.launch()
    let options = app.buttons["Cloud options for Field notes"].firstMatch
    XCTAssertTrue(options.waitForExistence(timeout: 10))
    options.tap()
    app.buttons["testing"].tap()
    XCTAssertTrue(app.staticTexts["Cloud Library: testing"].waitForExistence(timeout: 6))
    app.buttons["Done"].tap()
    XCTAssertTrue(options.waitForExistence(timeout: 5))
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.27))
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.84))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.25)
    if !app.staticTexts["Sync complete"].waitForExistence(timeout: 5) {
      options.tap()
      app.buttons["Sync health"].firstMatch.tap()
      XCTFail(app.debugDescription)
    }
    captureNotebookShelf("Pull to sync")
  }

  func testShelfShortcutsAndCleanNoteRows() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle", "-sampleZettelConnections"]
    app.launch()
    func tab(_ key: String, _ name: String) {
      app.typeKey(key, modifierFlags: .command)
      let button = app.buttons["library-" + name]
      let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: button)
      XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed, name)
    }
    XCTAssertTrue(app.buttons["book-Field notes"].firstMatch.waitForExistence(timeout: 12))
    XCTAssertFalse(app.statusBars.firstMatch.exists)
    captureNotebookShelf("Document shelf")
    app.typeKey(.command, modifierFlags: [])
    tab("2", "Study")
    captureNotebookShelf("Study notebooks")
    tab("3", "Notes")
    app.buttons["Literature"].firstMatch.tap()
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'River surveys reveal seasonal change'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 8))
    XCTAssertEqual(row.value as? String, "Earlier surveys. Follow Seasons shape the migration of swallows along the river.")
    captureNotebookShelf("Resolved Literature preview")
    row.tap()
    let more = app.buttons["More Actions"].firstMatch
    XCTAssertTrue(more.waitForExistence(timeout: 6))
    more.tap()
    let delete = app.buttons["Delete Note"].firstMatch
    XCTAssertTrue(delete.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(delete.frame) && delete.isHittable)
    captureNotebookShelf("Note actions")
    // iOS 18.1 XCTest drops synthetic Escape. Exercise the alternate cancel
    // shortcut here and send the registered Escape action in StudyTests.
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(delete.waitForNonExistence(timeout: 4))
    tab("4", "Review")
    captureNotebookShelf("Review workspace")
    tab("5", "Reference")
    captureNotebookShelf("Reference workspace")
    tab("1", "Document")
    XCTAssertTrue(app.buttons["book-Field notes"].firstMatch.waitForExistence(timeout: 6))
  }

  func testZettelLiteratureSearchAndHistory() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle", "-sampleReadingExcerpt"]
    app.launch()
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), name + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame) && button.isHittable, name + app.debugDescription)
      button.tap()
    }
    func row(_ title: String) -> XCUIElement {
      app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }
    tap("library-Notes")
    tap("Literature")
    var edge: CGFloat = 0
    for name in ["Fleeting", "Literature", "Permanent", "Projects"] {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame))
      XCTAssertGreaterThanOrEqual(button.frame.minX, edge)
      edge = button.frame.maxX
    }
    XCTAssertFalse(app.buttons["notesUndo"].isEnabled)
    let observation = "We learn from field observations"
    XCTAssertTrue(row(observation).waitForExistence(timeout: 8), app.debugDescription)
    captureNotebookShelf("Literature rows")
    row(observation).tap()
    XCTAssertTrue(app.buttons["More Actions"].waitForExistence(timeout: 6))
    let excerpt = app.textFields["Excerpt"].firstMatch
    XCTAssertTrue((excerpt.value as? String)?.contains("the reeds") == true)
    XCTAssertGreaterThan(excerpt.frame.minY, app.textFields["Abstract"].firstMatch.frame.maxY)
    XCTAssertTrue(app.frame.contains(excerpt.frame))
    XCTAssertFalse(app.buttons["Delete Study Card"].exists)
    XCTAssertEqual(app.textFields["Abstract"].firstMatch.value as? String, observation)
    captureNotebookShelf("Study editor in Notes")
    XCUIDevice.shared.orientation = .landscapeLeft
    XCTAssertTrue(app.buttons["New Literature"].waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertEqual(app.textFields["Abstract"].firstMatch.value as? String, observation)
    captureNotebookShelf("Wide Study editor")
    tap("New Literature")
    let field = app.textFields["Abstract"].firstMatch
    let title = "Notebook ideas become durable memories"
    field.tap()
    field.typeText(title)
    tap("Save")
    if app.buttons["Note list"].exists { tap("Note list") }
    XCTAssertTrue(row(title).waitForExistence(timeout: 6), app.debugDescription)
    tap("notesUndo")
    XCTAssertTrue(row(title).waitForNonExistence(timeout: 6))
    tap("notesRedo")
    XCTAssertTrue(row(title).waitForExistence(timeout: 6))
    XCUIDevice.shared.orientation = .portrait
    tap("Fleeting")
    tap("Search All Notes")
    let search = app.textFields["Search all notes"].firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 6))
    search.typeText("DURABLE mem.*es")
    XCTAssertTrue(row(title).waitForExistence(timeout: 6), app.debugDescription)
    captureNotebookShelf("All Notes results")
    tap("Close Search")
    tap("Search library")
    let library = app.searchFields.firstMatch
    XCTAssertTrue(library.waitForExistence(timeout: 6))
    library.tap()
    library.typeText("durable")
    XCTAssertTrue(row(title).waitForExistence(timeout: 8), app.debugDescription)
    captureNotebookShelf("Library search notes")
    row(title).tap()
    XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertEqual(field.value as? String, title)
  }

  func testZettelStudyRowDeletion() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle", "-sampleReadingExcerpt"]
    app.launch()
    app.buttons["library-Notes"].firstMatch.tap()
    app.buttons["Literature"].firstMatch.tap()
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'We learn from field observations'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 8))
    row.press(forDuration: 0.8)
    let menu = app.buttons["Delete Study Card"].firstMatch
    XCTAssertTrue(menu.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(app.frame.contains(menu.frame))
    XCTAssertFalse(app.textFields["Abstract"].exists, app.debugDescription)
    captureNotebookShelf("Study row menu")
    menu.tap()
    app.alerts.firstMatch.buttons["Delete"].tap()
    XCTAssertTrue(row.waitForNonExistence(timeout: 5))
    app.buttons["notesUndo"].firstMatch.tap()
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    app.buttons["notesRedo"].firstMatch.tap()
    XCTAssertTrue(row.waitForNonExistence(timeout: 5))
  }

  func testZettelGraph() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    func tap(_ title: String) {
      let button = app.buttons[title].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), title + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), title)
      XCTAssertTrue(button.isEnabled, title)
      button.tap()
    }
    tap("library-Notes")
    XCTAssertFalse(app.buttons["Graph"].exists)
    tap("Permanent")
    tap("Graph")
    XCTAssertTrue(app.staticTexts["No notes to map yet"].waitForExistence(timeout: 10), app.debugDescription)
    tap("Close Graph")
    tap("New Permanent")
    let field = app.textFields["Abstract"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    let title = "Each connection deepens our understanding"
    field.tap()
    field.typeText(title)
    tap("Save")
    if app.buttons["Note list"].exists { tap("Note list") }
    else { tap("Fleeting"); tap("Permanent") }
    tap("Graph")
    let count = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '1 node · 0 links'")).firstMatch
    XCTAssertTrue(count.waitForExistence(timeout: 6), app.debugDescription)
    let fit = app.buttons["Fit Graph"].firstMatch
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: fit)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, app.debugDescription)
    if app.buttons["Graph Filters"].exists { tap("Graph Filters") }
    tap("Connected only")
    XCTAssertTrue(app.staticTexts["No nodes match these filters"].waitForExistence(timeout: 5))
    tap("Connected only")
    tap("graphKind.permanent")
    XCTAssertTrue(app.staticTexts["No nodes match these filters"].waitForExistence(timeout: 5))
    tap("graphKind.permanent")
    XCTAssertTrue(count.waitForExistence(timeout: 5))
    captureNotebookShelf("Knowledge graph filters")
    if app.buttons["Graph Filters"].exists { tap("Graph Filters") }
    let search = app.textFields["Search graph"].firstMatch
    search.tap()
    search.typeText("connection")
    tap("1 match")
    let preview = app.buttons["Open in Notes"].firstMatch
    XCTAssertTrue(preview.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(app.webViews.firstMatch.frame.contains(preview.frame))
    captureNotebookShelf("Knowledge graph 2D")
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertGreaterThanOrEqual(app.buttons["Clear Graph Search"].firstMatch.frame.minY, 24)
    }
    tap("Clear Graph Search")
    // Wait for SwiftUI to remove the match controls and restore field focus.
    XCTAssertTrue(app.buttons["Clear Graph Search"].firstMatch.waitForNonExistence(timeout: 4))
    search.typeText("deepens\n")
    XCTAssertTrue(preview.waitForExistence(timeout: 5))

    tap("3D")
    tap("Fit Graph")
    XCUIDevice.shared.orientation = .landscapeLeft
    let wide = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      app.frame.width > app.frame.height && app.webViews.firstMatch.frame.width > app.webViews.firstMatch.frame.height
    }, object: app)
    XCTAssertEqual(XCTWaiter.wait(for: [wide], timeout: 8), .completed)
    tap("Fit Graph")
    for label in ["Close Graph", "2D", "3D", "Fit Graph"] {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(app.frame.contains(button.frame) && button.isHittable, label)
    }
    XCTAssertTrue(app.buttons["3D"].firstMatch.isSelected)
    XCTAssertFalse(app.staticTexts["Couldn’t load the graph."].exists)
    captureNotebookShelf("Knowledge graph 3D")
    tap("2D")
    let web = app.webViews.firstMatch
    XCTAssertTrue(web.waitForExistence(timeout: 5))
    web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(preview.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(web.frame.contains(preview.frame))
    captureNotebookShelf("Knowledge graph tap preview")
    preview.tap()
    XCTAssertTrue(field.waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertEqual(field.value as? String, title)
    XCTAssertFalse(app.buttons["Close Graph"].exists)
  }

  func testZettelMapConnections() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle", "-sampleZettelConnections"]
    app.launch()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    let title = "Seasons shape the migration of swallows"
    tap("book-Field notes")
    chooseStudyMode("Map", in: app)
    tap("We learn from field observations")
    tap("Card row Link")
    tap("Link to Zettel Note")
    let query = app.textFields["Search notes · regex"].firstMatch
    XCTAssertTrue(query.waitForExistence(timeout: 6))
    query.tap()
    query.typeText("swallows")
    captureNotebookShelf("Study link picker")
    tap(title)
    let pill = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'studyZettel.'")).firstMatch
    XCTAssertTrue(pill.waitForExistence(timeout: 6), app.debugDescription)
    captureNotebookShelf("Study link pill")
    pill.tap()
    let field = app.textFields["Abstract"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertEqual(field.value as? String, title)
    tap("Links Inspector")
    tap("Backlinks")
    for context in ["Follow " + title + " along the river.", "Field notes, What did we see? · " + title] {
      let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", context)).firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
      XCTAssertFalse(row.label.contains("[[id:"))
    }
    captureNotebookShelf("Contextual backlinks")
  }

  func testZettelReferenceBridge() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-sampleReview"]
    app.launch()
    openStudy(app)
    func tap(_ title: String) {
      let button = app.buttons[title].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), title + app.debugDescription)
      if !button.isHittable { app.swipeUp() }
      XCTAssertTrue(app.frame.contains(button.frame), title)
      button.tap()
    }
    tap("library-Reference")
    tap("Open sample bibliography")
    tap("reference-reading")
    XCTAssertTrue(app.staticTexts["Literature Notes (1)"].waitForExistence(timeout: 6), app.debugDescription)
    let card = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'referenceCard.'")).firstMatch
    // On compact screens the first lazy row starts below the viewport.
    if !card.exists || !card.isHittable { app.swipeUp() }
    XCTAssertTrue(card.waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertTrue(app.frame.contains(card.frame))
    XCTAssertTrue(card.label.contains("Active recall"), card.label)
    captureNotebookShelf("Reference literature")
    tap("New Literature Note")
    XCTAssertTrue(app.buttons["Open Reference reading"].waitForExistence(timeout: 6), app.debugDescription)
    let field = app.textFields["Abstract"].firstMatch
    field.tap()
    field.typeText("Reading helps us understand the world")
    tap("Save")
    captureNotebookShelf("Literature draft")
    tap("Open Reference reading")
    XCTAssertTrue(app.staticTexts["Citation Notes (1)"].waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertTrue(app.staticTexts["Literature Notes (1)"].exists)
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Reading helps us understand'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    if !row.isHittable { app.swipeUp() }
    row.tap()
    XCTAssertTrue(app.buttons["Open Reference reading"].waitForExistence(timeout: 6))
  }

  func testZettelStudyBridge() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle", "-sampleReadingExcerpt"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    let title = "We learn from field observations"
    let card = app.buttons[title].firstMatch
    func openMenu() {
      XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
      card.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.45)).press(forDuration: 0.8)
      for name in ["Distill to Literature Note", "Promote to Permanent Note"] {
        let action = app.buttons[name].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.frame.contains(action.frame))
      }
    }
    openMenu()
    captureNotebookShelf("Study card actions")
    app.buttons["Distill to Literature Note"].tap()
    let field = app.textFields["Abstract"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertEqual(field.value as? String, title)
    XCTAssertEqual(app.textFields["Page / Location"].firstMatch.value as? String, "p. 1")
    app.buttons["Save"].firstMatch.tap()
    XCTAssertTrue((app.textFields["Excerpt"].firstMatch.value as? String)?.contains("the reeds") == true)
    captureNotebookShelf("Distilled Literature note")
    let more = app.buttons["More Actions"].firstMatch
    XCTAssertTrue(app.frame.contains(more.frame))
    more.tap()
    let jump = app.buttons["Jump to Source Card"].firstMatch
    XCTAssertTrue(jump.waitForExistence(timeout: 5))
    XCTAssertTrue(jump.isHittable && app.frame.contains(jump.frame))
    XCTAssertTrue(app.frame.contains(app.buttons["Delete Note"].firstMatch.frame))
    captureNotebookShelf("Literature actions")
    jump.tap()
    openMenu()
    app.buttons["Promote to Permanent Note"].tap()
    XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertTrue((app.textViews["Detail"].firstMatch.value as? String)?.contains("[[id:") == true)
    let resolved = app.buttons.matching(NSPredicate(format: "label == %@", title)).firstMatch
    XCTAssertTrue(resolved.waitForExistence(timeout: 5), app.debugDescription)
    captureNotebookShelf("Promotion with Literature link")
  }

  func testZettelWorkspace() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    func tap(_ title: String) {
      let button = app.buttons[title].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), title + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), title)
      button.tap()
    }
    func capture(_ name: String) {
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    tap("Quick Fleeting Capture")
    let editor = app.textViews.firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 6))
    editor.typeText("Temporary mobile thought")
    tap("Save")
    tap("library-Notes")
    XCTAssertTrue(app.staticTexts["Quick Notes"].waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertFalse(app.textFields["Search notes · regex"].exists)
    XCTAssertFalse(app.buttons["Links Inspector"].exists)
    capture("Fleeting")
    let thought = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Temporary mobile thought'")).firstMatch
    XCTAssertTrue(thought.waitForExistence(timeout: 5), app.debugDescription)
    thought.tap()
    tap("More Actions")
    capture("Fleeting actions")
    tap("Convert to Permanent")
    let field = app.textFields["Abstract"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("Small ideas")
    XCTAssertFalse(app.buttons["Save"].firstMatch.isEnabled)
    field.typeText(" grow through clear writing")
    tap("Save")
    capture("Permanent")
    tap("Preview Formatted Note")
    XCTAssertTrue(app.staticTexts["Temporary mobile thought"].firstMatch.waitForExistence(timeout: 5))
    tap("Edit Note")
    XCTAssertEqual(app.textViews["Detail"].firstMatch.value as? String, "Temporary mobile thought")
    tap("Links Inspector")
    tap("Backlinks")
    XCTAssertTrue(app.staticTexts["No backlinks"].waitForExistence(timeout: 5))
    capture("Inspector")
    if app.buttons["Done"].exists { tap("Done") }
    XCUIDevice.shared.orientation = .landscapeLeft
    XCTAssertTrue(app.buttons["Insert Note Link"].waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertTrue(app.buttons["New Permanent"].waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertEqual(app.textFields["Abstract"].firstMatch.value as? String, "Small ideas grow through clear writing")
    capture("Rotated editor")
    tap("Sort Notes")
    capture("Sort notes")
    tap("Most Linked")
    tap("Filter by Tag")
    XCTAssertTrue(app.staticTexts["No matching tags"].waitForExistence(timeout: 6))
    capture("Tag filter")
    app.typeKey(.command, modifierFlags: [])
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(app.staticTexts["No matching tags"].waitForNonExistence(timeout: 4))
    tap("Insert Note Link")
    XCTAssertTrue(app.staticTexts["No matching notes"].waitForExistence(timeout: 6))
    capture("Link picker")
    tap("Cancel")
    XCUIDevice.shared.orientation = .portrait
    tap("More Actions")
    tap("Delete Note")
    tap("Delete")
    tap("Hide Literature Notes")
    tap("Show Literature Notes")
    tap("Projects")
    capture("Projects")
    tap("New Project")
    XCTAssertTrue(app.textFields["Name"].waitForExistence(timeout: 5))
    tap("Cancel")
  }

  func testNotebookCitation() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    device.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    openStudy(app)
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), name + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), name)
      button.tap()
    }
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12))
    notebook.tap()
    openNotebookActions(app)
    tap("Choose BibTeX citation")
    tap("Create citation from document")
    let author = app.textFields["citation-field-author"]
    XCTAssertTrue(author.waitForExistence(timeout: 5))
    author.tap()
    author.typeText("Study Author")
    tap("Add Field")
    let search = app.textFields["Search fields or enter a custom name"]
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(search.frame))
    search.tap()
    search.typeText("place of publication")
    let add = app.buttons["confirm-reference-field"]
    XCTAssertTrue(add.isEnabled, app.debugDescription)
    device.orientation = .landscapeLeft
    XCTAssertGreaterThan(app.frame.width, app.frame.height)
    let result = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'location'")).firstMatch
    XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(result.isHittable)
    XCTAssertTrue(app.frame.contains(result.frame))
    XCTAssertEqual(search.value as? String, "place of publication")
    tap("confirm-reference-field")
    let location = app.textFields["citation-field-location"]
    XCTAssertTrue(location.waitForExistence(timeout: 5))
    location.tap()
    location.typeText("Shanghai")
    device.orientation = .portrait
    XCTAssertEqual(location.value as? String, "Shanghai")
    tap("BibTeX preview")
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Shanghai'")).firstMatch.waitForExistence(timeout: 5))
    tap("Done")
    tap("Save Entry")
    XCTAssertTrue(app.buttons["Back"].firstMatch.waitForExistence(timeout: 5))
    app.buttons["Back"].firstMatch.tap()
    tap("library-Reference")
    tap("Notebook citations")
    tap("citation-Field notes")
    tap("Done")
    tap("Open notebook Field notes")
    openNotebookActions(app)
    tap("Citation · FieldNotes")
    XCTAssertTrue(app.buttons["Share BibTeX"].waitForExistence(timeout: 5))
    tap("Update reference files")
    XCTAssertTrue(app.buttons["Choose bibliography"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Choose Org folder"].exists)
    tap("Preview sample bibliography")
    let write = app.buttons["Save changes"]
    XCTAssertTrue(write.waitForExistence(timeout: 6))
    if !write.isHittable { app.swipeUp() }
    tap("Save changes")
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Saved '")).firstMatch.waitForExistence(timeout: 6))
    app.navigationBars["Update reference files"].buttons.element(boundBy: 0).tap()
    tap("Edit citation")
    XCTAssertTrue(author.waitForExistence(timeout: 5))
    XCTAssertEqual(author.value as? String, "Study Author")
    XCTAssertEqual(location.value as? String, "Shanghai")
    let remove = app.buttons["Remove location"]
    if !remove.isHittable { author.swipeUp() }
    tap("Remove location")
    XCTAssertFalse(location.exists)
    tap("Save Entry")
    openNotebookActions(app)
    tap("Citation · FieldNotes")
    tap("Clear citation")
    openNotebookActions(app)
    tap("Choose BibTeX citation")
    XCTAssertFalse(app.buttons["Clear citation"].exists)
    tap("Add Entry…")
    let key = app.textFields["Citation key"]
    XCTAssertTrue(key.waitForExistence(timeout: 5))
    key.tap()
    key.typeText("newEntry")
    tap("Add Field")
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("AUTHOR")
    XCTAssertFalse(add.isEnabled)
    tap("Clear search")
    search.typeText("readinggroup")
    tap("confirm-reference-field")
    XCTAssertTrue(app.textFields["citation-field-readinggroup"].waitForExistence(timeout: 5))
    tap("Cancel")
    XCTAssertFalse(app.buttons["Clear citation"].exists)
    tap("Done")
  }

  func testPDFTextBoxInReader() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    let surface = app.otherElements["Text box surface"].firstMatch
    let field = app.descendants(matching: .any)["pdf-box-text"].firstMatch
    let save = app.buttons["Save"].firstMatch
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), label)
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), label)
      button.tap()
    }
    func begin() {
      let strip = app.scrollViews["PDF annotation tools"].firstMatch
      XCTAssertTrue(strip.waitForExistence(timeout: 6))
      let tool = strip.buttons["Text Box"].firstMatch
      if !strip.frame.insetBy(dx: -1, dy: -1).contains(tool.frame) {
        let start = app.coordinate(withNormalizedOffset: .zero).withOffset(
          CGVector(dx: strip.frame.maxX - app.frame.minX - 10, dy: app.buttons["Find"].frame.midY - app.frame.minY))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -strip.frame.width, dy: 0)))
      }
      tap("Text Box")
      XCTAssertTrue(surface.waitForExistence(timeout: 6))
      XCTAssertFalse(save.isEnabled)
    }
    begin()
    let center = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.52))
    center.tap()
    XCTAssertTrue(field.waitForExistence(timeout: 6))
    XCTAssertFalse(app.buttons["Apply"].firstMatch.isEnabled)
    field.typeText("Read again")
    tap("Blue")
    tap("22 pt")
    capture("PDF text editor")
    tap("Apply")
    XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    XCTAssertTrue(save.isEnabled)
    capture("PDF text placed")
    tap("Undo")
    XCTAssertFalse(save.isEnabled)
    tap("Redo")
    let destination = center.withOffset(CGVector(dx: 42, dy: 65))
    center.press(forDuration: 0.12, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0.15)
    capture("PDF text moved")
    destination.tap()
    XCTAssertTrue(field.waitForExistence(timeout: 6))
    XCTAssertEqual(field.value as? String, "Read again")
    XCTAssertTrue(app.buttons["Blue"].firstMatch.isSelected)
    field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.15)).tap()
    field.typeText(" soon")
    XCTAssertEqual(field.value as? String, "Read again soon")
    tap("Apply")
    tap("Save")
    tap("Save version")
    XCTAssertTrue(surface.waitForNonExistence(timeout: 12))
    // The editor also disappears if PDFKit crashes while posting a page
    // accessibility update. Verify the actual page is still readable.
    XCTAssertTrue(app.otherElements["Field notes"].firstMatch.waitForExistence(timeout: 6))
    capture("PDF text saved")
    begin()
    destination.tap()
    XCTAssertTrue(field.waitForExistence(timeout: 6))
    XCTAssertEqual(field.value as? String, "Read again soon")
    XCTAssertTrue(app.buttons["Blue"].firstMatch.isSelected)
    XCTAssertTrue(app.buttons["22 pt"].firstMatch.isSelected)
    capture("PDF text reopened")
    tap("Delete text box")
    XCTAssertTrue(save.isEnabled)
    tap("Undo")
    XCTAssertFalse(save.isEnabled)
    tap("Cancel")
    XCTAssertTrue(surface.waitForNonExistence(timeout: 5))
  }

  func testDrawOnPDF() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes, 1 card'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12))
    notebook.tap()
    revealDocumentControlsIfNeeded(app)
    let heading = app.otherElements["Field notes"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 5))
    let before = heading.frame
    tap("Pen and marker")
    let canvas = app.otherElements["Drawing surface"].firstMatch
    XCTAssertTrue(canvas.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertTrue(app.frame.contains(canvas.frame))
    XCTAssertTrue(app.buttons["Pen"].firstMatch.isSelected)
    XCTAssertEqual(before.midY, heading.frame.midY, accuracy: 1)
    XCTAssertEqual(before.width, heading.frame.width, accuracy: 1)
    let save = app.buttons["Save"].firstMatch
    func draw(at y: CGFloat) {
      let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: y))
      let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: y + 0.05))
      start.press(forDuration: 0.1, thenDragTo: end)
    }
    func capture(_ title: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = title
      shot.lifetime = .keepAlways
      add(shot)
    }
    tap("Hand / Drag")
    XCTAssertTrue(canvas.waitForNonExistence(timeout: 5))
    tap("Pen")
    if UIDevice.current.userInterfaceIdiom == .pad {
      let pencil = app.buttons["Pencil only"].firstMatch
      XCTAssertTrue(pencil.waitForExistence(timeout: 5), app.debugDescription)
      pencil.tap()
      draw(at: 0.3)
      XCTAssertFalse(save.isEnabled)
      pencil.tap()
    }
    tap("Red")
    draw(at: 0.3)
    XCTAssertTrue(save.isEnabled)
    capture("Inline pen in document pane")
    tap("Undo")
    XCTAssertFalse(save.isEnabled)
    tap("Redo")
    tap("Hand / Drag")
    tap("Next drawing page")
    tap("Highlighter")
    draw(at: 0.65)
    capture("Inline marker on second page")
    tap("Cancel")
    tap("Keep drawing")
    tap("Save")
    tap("Save version")
    XCTAssertTrue(canvas.waitForNonExistence(timeout: 10), app.debugDescription)
    tap("Pen and marker")
    XCTAssertTrue(canvas.waitForExistence(timeout: 8))
    tap("Eraser")
    draw(at: 0.65)
    XCTAssertTrue(save.isEnabled)
    tap("Cancel")
    tap("Discard changes")
    XCTAssertTrue(canvas.waitForNonExistence(timeout: 5))
    notebookDocumentAction("Replace PDF or restore version", in: app)
    XCTAssertTrue(app.buttons["Restore previous PDF"].waitForExistence(timeout: 8))
  }

  func testZoomAndNavigateWhileDrawing() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, original = device.orientation
    device.orientation = .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    app.buttons["Pen and marker"].firstMatch.tap()
    let surface = app.otherElements["Drawing surface"].firstMatch
    XCTAssertTrue(surface.waitForExistence(timeout: 5))
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    let heading = app.otherElements[pad ? "Active recall" : "Field notes"].firstMatch
    let width = heading.frame.width
    let undo = app.buttons["Undo"].firstMatch, save = app.buttons["Save"].firstMatch
    XCTAssertGreaterThan(width, 0)
    surface.pinch(withScale: 1.4, velocity: 1)
    XCTAssertGreaterThan(heading.frame.width, width * 1.05)
    XCTAssertTrue(app.buttons["Pen"].firstMatch.isSelected)
    XCTAssertFalse(undo.isEnabled || save.isEnabled)
    let zoomed = heading.frame
    let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.34, dy: 0.39))
    start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 85, dy: 32)))
    XCTAssertTrue(undo.isEnabled && save.isEnabled)
    XCTAssertEqual(heading.frame.midY, zoomed.midY, accuracy: 2)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Pen at reader zoom"
    shot.lifetime = .keepAlways
    add(shot)
    undo.tap()
    let redo = app.buttons["Redo"].firstMatch
    XCTAssertFalse(save.isEnabled)
    app.buttons["Eraser"].firstMatch.tap()
    if pad {
      // A portrait Mini nearly fits both sample pages after zooming out.
      // Exercise finger navigation while there is still room to scroll.
      app.buttons["Pencil only"].firstMatch.tap()
      let y = heading.frame.midY
      let from = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.6))
      from.press(forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -110)))
      XCTAssertLessThan(heading.frame.midY, y - 20)
      XCTAssertTrue(redo.isEnabled && !save.isEnabled)
      app.buttons["Pencil only"].firstMatch.tap()
    }
    surface.pinch(withScale: 0.8, velocity: -1)
    XCTAssertLessThan(heading.frame.width, zoomed.width * 0.95)
    XCTAssertTrue(redo.isEnabled && !undo.isEnabled && !save.isEnabled)
    redo.tap()
    XCTAssertTrue(save.isEnabled)
    app.buttons["Cancel"].firstMatch.tap()
    app.buttons["Discard changes"].firstMatch.tap()
    XCTAssertTrue(surface.waitForNonExistence(timeout: 5))
  }

  func testSwitchFromInkToExcerptTools() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    let strip = app.scrollViews["PDF annotation tools"].firstMatch
    XCTAssertTrue(strip.waitForExistence(timeout: 6))
    let commands = ["Hand / Drag", "Text Excerpt", "Capture area", "Lasso Excerpt", "Crop Excerpt", "Pen and marker", "Highlighter", "Eraser", "Text Box", "Select Area"]
    let originalFrames = commands.map { strip.buttons[$0].firstMatch.frame }
    strip.buttons["Pen and marker"].firstMatch.tap()
    let surface = app.otherElements["Drawing surface"].firstMatch
    XCTAssertTrue(surface.waitForExistence(timeout: 5))
    for (index, label) in commands.enumerated() {
      let item = app.buttons[label == "Pen and marker" ? "Pen" : label].firstMatch
      XCTAssertTrue(app.frame.contains(item.frame), label)
      XCTAssertEqual(item.frame.midX, originalFrames[index].midX, accuracy: 1, label)
    }
    app.buttons["Text Excerpt"].firstMatch.tap()
    XCTAssertTrue(surface.waitForNonExistence(timeout: 5))
    XCTAssertTrue(strip.buttons["Text Excerpt"].firstMatch.isSelected)
    strip.buttons["Highlighter"].firstMatch.tap()
    XCTAssertTrue(surface.waitForExistence(timeout: 5))
    let start = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.25))
    start.press(forDuration: 0.12, thenDragTo: start.withOffset(CGVector(dx: 60, dy: 10)))
    let capture = app.buttons["Capture area"].firstMatch
    capture.tap()
    let prompt = app.alerts["Finish drawing?"].firstMatch
    XCTAssertTrue(prompt.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(prompt.frame))
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Switch tools with a draft"
    shot.lifetime = .keepAlways
    add(shot)
    prompt.buttons["Keep drawing"].tap()
    XCTAssertTrue(app.buttons["Highlighter"].firstMatch.isSelected && app.buttons["Save"].firstMatch.isEnabled)
    capture.tap()
    prompt.buttons["Save version"].tap()
    XCTAssertTrue(app.otherElements["Page crop"].firstMatch.waitForExistence(timeout: 10))
    XCTAssertTrue(capture.isSelected)
    XCTAssertFalse(surface.exists)
    strip.buttons["Pen and marker"].firstMatch.tap()
    XCTAssertTrue(surface.waitForExistence(timeout: 5))
    app.buttons["Crop Excerpt"].firstMatch.tap()
    let whole = app.buttons["Select whole page"].firstMatch
    XCTAssertTrue(whole.waitForExistence(timeout: 5))
    XCTAssertTrue(whole.isHittable && app.frame.contains(whole.frame))
    app.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(whole.waitForNonExistence(timeout: 5))
    XCTAssertTrue(strip.buttons["Hand / Drag"].firstMatch.isSelected)
  }

  func testInkAcrossVisiblePagesAndRotation() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, original = device.orientation
    device.orientation = .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    let heading = app.otherElements["Active recall"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 6))
    let before = heading.frame
    app.buttons["Pen and marker"].firstMatch.tap()
    let surface = app.otherElements["Drawing surface"].firstMatch
    XCTAssertTrue(surface.waitForExistence(timeout: 5))
    let pen = app.buttons["Pen"].firstMatch
    XCTAssertTrue(pen.isSelected)
    pen.tap()
    XCTAssertFalse(app.buttons["Red"].firstMatch.exists)
    XCTAssertTrue(surface.frame.contains(before), app.debugDescription)
    let start = app.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(dx: before.minX - app.frame.minX, dy: before.midY - app.frame.minY))
    start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: before.width, dy: 0)))
    let save = app.buttons["Save"].firstMatch
    XCTAssertTrue(save.isEnabled)
    XCTAssertEqual(heading.frame.midY, before.midY, accuracy: 1)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Pen on partially visible second page"
    shot.lifetime = .keepAlways
    add(shot)
    let portrait = surface.frame
    let undo = app.buttons["Undo"].firstMatch
    let portraitUndo = undo.frame
    device.orientation = .landscapeLeft
    let landscape = NSPredicate { _, _ in surface.exists && surface.frame.height < portrait.height }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: landscape, object: app)], timeout: 5),
                   .completed, app.debugDescription)
    for label in ["Hand / Drag", "Pen", "Highlighter", "Eraser", "Undo", "Redo", "Cancel", "Save"] {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.exists && app.frame.contains(button.frame), label)
    }
    XCTAssertTrue(save.isEnabled && pen.isSelected)
    device.orientation = .portrait
    // Orientation changes before the split and toolbar finish resizing.
    // Tap only once the actual ink toolbar is back over the portrait page.
    let restored = NSPredicate { _, _ in
      surface.frame == portrait && undo.frame == portraitUndo && undo.isHittable
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restored, object: app)], timeout: 5),
                   .completed, app.debugDescription)
    undo.tap()
    XCTAssertFalse(save.isEnabled)
    app.buttons["Redo"].firstMatch.tap()
    XCTAssertTrue(save.isEnabled)
    app.buttons["Cancel"].firstMatch.tap()
    app.buttons["Discard changes"].firstMatch.tap()
    XCTAssertTrue(surface.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Hand / Drag"].firstMatch.isSelected)
  }

  func testJumpFromReviewToNotebook() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, original = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview", "-sampleReviewShelf"]
    app.launch()

    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame))
      tapVisibleCenter(button, in: app)
    }
    func jump() {
      tap("Show Answer")
      tap("Jump to PDF")
      if pad {
        XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Document Options"].isHittable)
      } else {
        XCTAssertTrue(app.otherElements["document.reading"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.otherElements["Active recall"].firstMatch.waitForExistence(timeout: 5))
      }
      XCTAssertTrue(app.scrollViews["Saved PDF highlight actions"].waitForExistence(timeout: 5), app.debugDescription)
      XCTAssertFalse(app.buttons["Return to review"].exists)
      XCTAssertFalse(app.navigationBars["Edit Card"].exists)
    }

    tap("library-Review")
    tap("Practice")
    jump()
    if pad {
      let dock = app.buttons["Card row Add Comment"].firstMatch
      XCTAssertTrue(dock.wait(for: \.isHittable, toEqual: true, timeout: 5))
      XCTAssertFalse(app.buttons["Edit selected card"].exists)
      assertMapCardCentered("Active recall", in: app, dock: dock)
    }
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Review passage in notebook"
    shot.lifetime = .keepAlways
    add(shot)
    tapSelectionAction("Edit Note", in: app, toolbar: "Saved PDF highlight actions")
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "value == %@", "Active recall")).firstMatch.exists, app.debugDescription)
    tap("Cancel")
    if !app.buttons["Document Options"].exists { chooseStudyMode("Read", in: app) }
    notebookDocumentAction("Previous page", in: app)
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 5))
    if app.buttons["Restore study pane"].exists { tap("Restore study pane") }
    notebookSetting("Review Flashcards", in: app)
    jump()
    tap("Back")
    tap("library-Review")
    tap("Study schedule")
    tap("Review library (1)")
    jump()
  }

  func testJumpFromReviewToMedia() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMedia"]
    app.launch()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), label + app.debugDescription)
      tapVisibleCenter(button, in: app)
    }
    tap("book-Field recording")
    let excerpt = app.buttons["Excerpt 30s"]
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: excerpt)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
    tap("Forward 5 seconds")
    tap("Excerpt 30s")
    tap("Back")
    tap("library-Review")
    XCTAssertTrue(app.staticTexts["No custom decks"].waitForExistence(timeout: 5))
    tap("Filter review decks")
    tap("Notebooks")
    tap("Field recording")
    tap("Show Answer")
    tap("Jump to Media")
    XCTAssertTrue(excerpt.waitForExistence(timeout: 10), app.debugDescription)
    XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 8))
    tap("Pause")
    playSavedExcerpt("00:05 - 00:35", in: app)
  }

  private func checkReviewControls(_ app: XCUIApplication, answers: Bool) {
    let scroll = app.scrollViews["Review session"].firstMatch
    XCTAssertTrue(scroll.waitForExistence(timeout: 5))
    let frame = scroll.frame
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    if pad, #available(iOS 18, *) {
      XCTAssertEqual(frame.width, 680, accuracy: 1)
      XCTAssertEqual(frame.height, 560, accuracy: 1)
    }
    let gradeNames = ["Again", "Hard", "Good", "Easy"]
    let controls = answers ? gradeNames + ["Jump to PDF", "Preview source"] : ["Show Answer"]
    for name in ["Close"] + controls {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.isHittable, name)
      XCTAssertTrue(frame.insetBy(dx: -1, dy: -1).contains(button.frame), name)
      XCTAssertGreaterThanOrEqual(button.frame.width, 43.99, name)
      XCTAssertGreaterThanOrEqual(button.frame.height, 43.99, name)
    }
    if answers {
      XCTAssertEqual(app.buttons["Jump to PDF"].frame.midX, frame.midX, accuracy: 1)
      let grades = gradeNames.map { app.buttons[$0].frame }
      for (left, right) in zip(grades, grades.dropFirst()) {
        XCTAssertLessThanOrEqual(left.maxX, right.minX)
        XCTAssertEqual(left.midY, right.midY, accuracy: 1)
        if frame.width >= 436 { XCTAssertEqual(right.midX - left.midX, 112, accuracy: 1) }
      }
    }
  }

  func testReviewLargeTextAndRotation() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, previous = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview", "-sampleReviewShelf",
                           "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    app.launch()
    let tab = app.buttons["library-Review"]
    XCTAssertTrue(tab.waitForExistence(timeout: 12))
    tab.tap()
    let practice = app.buttons["Practice"]
    XCTAssertTrue(practice.waitForExistence(timeout: 8))
    practice.tap()
    let reveal = app.buttons["Show Answer"], scroll = app.scrollViews["Review session"].firstMatch
    XCTAssertTrue(reveal.waitForExistence(timeout: 5))
    if !reveal.isHittable { scroll.swipeUp() }
    reveal.tap()
    let grades = ["Again", "Hard", "Good", "Easy"].map { app.buttons[$0] }
    XCTAssertTrue(grades[0].waitForExistence(timeout: 5))
    func showGrades() {
      for _ in 0..<4 {
        if scroll.frame.contains(grades.last!.frame) && grades.last!.isHittable { break }
        scroll.swipeUp()
      }
      for (index, button) in grades.enumerated() {
        XCTAssertGreaterThanOrEqual(button.frame.height, 43.99)
        XCTAssertGreaterThanOrEqual(button.frame.width, 43.99)
        XCTAssertGreaterThanOrEqual(button.frame.minX, scroll.frame.minX)
        XCTAssertLessThanOrEqual(button.frame.maxX, scroll.frame.maxX)
        for other in grades.prefix(index) { XCTAssertFalse(button.frame.intersects(other.frame)) }
      }
      XCTAssertTrue(grades.last!.isHittable)
      XCTAssertFalse(reveal.exists)
    }
    showGrades()
    if !pad { XCTAssertGreaterThan(grades[3].frame.midY, grades[0].frame.midY) }
    captureNotebookShelf("Accessible review grades")
    device.orientation = pad ? .portrait : .landscapeLeft
    let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      (app.frame.width > app.frame.height) != pad && scroll.exists && app.frame.contains(scroll.frame)
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 8), .completed)
    showGrades()
    XCTAssertEqual(grades[3].frame.midY, grades[0].frame.midY, accuracy: 1)
    captureNotebookShelf("Rotated review grades")
    grades[3].tap()
    XCTAssertTrue(app.staticTexts["Review Complete"].waitForExistence(timeout: 5))
  }

  func testReviewSourceAndUndo() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = "Review session " + name
      shot.lifetime = .keepAlways
      add(shot)
    }
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes, 1 card'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12), app.debugDescription)
    notebook.tap()
    openNotebookSettings(app)
    tap("Review Flashcards")
    XCTAssertTrue(app.staticTexts["Card 1 of 1"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Close"].isHittable)
    capture("question")
    tap("Show Answer")
    let grades = ["Again", "Hard", "Good", "Easy"].map { app.buttons[$0] }
    for (left, right) in zip(grades, grades.dropFirst()) {
      XCTAssertLessThan(left.frame.midX, right.frame.midX)
      XCTAssertTrue(app.frame.contains(right.frame))
    }
    capture("answer")
    tap("Preview source")
    XCTAssertTrue(app.otherElements["Active recall"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Page 2 of 2"].waitForExistence(timeout: 5), app.debugDescription)
    tap("Review previous page")
    XCTAssertTrue(app.staticTexts["Page 1 of 2"].waitForExistence(timeout: 5))
    tap("Return to passage")
    XCTAssertTrue(app.staticTexts["Page 2 of 2"].waitForExistence(timeout: 5), app.debugDescription)
    tap("Return to review")
    tap("Hard")
    XCTAssertTrue(app.staticTexts["Accuracy: 0%"].waitForExistence(timeout: 5))
    tap("Undo last grade")
    tap("Good")
    XCTAssertTrue(app.staticTexts["Accuracy: 100%"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["1 card reviewed"].exists)
    capture("completion")
    tap("Grade details")
    XCTAssertTrue(app.staticTexts["Good and Easy count as recalled."].waitForExistence(timeout: 5))
    tap("Grade details")
    tap("Review all cards early")
    tap("Start review")
    tap("Show Answer")
    XCTAssertEqual(app.buttons["Good"].value as? String, "6 days")
    tap("Good")
    XCTAssertTrue(app.staticTexts["Review Complete"].waitForExistence(timeout: 5))
  }

  func testStudy() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    openStudy(app)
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
    revealDocumentControlsIfNeeded(app)
    tap("Open bookmarks")
    tap("Bookmark page 1")
    dismissBookmarks(app)
    notebookDocumentAction("Next page", in: app)
    tap("Open bookmarks")
    tap("Page 1")
    tap("Open bookmarks")
    tap("Remove current bookmark")
    XCTAssertTrue(app.staticTexts["No Bookmarks in this document"].waitForExistence(timeout: 5))
    dismissBookmarks(app)
    notebookDocumentAction("Next page", in: app)
    tap("Find")
    let field = pdfFindField(in: app)
    field.typeText("Active recall\n")
    tapSelectionAction("Excerpt", in: app)
    tap("Save")
    notebookDocumentAction("Cards on this page", in: app)
    tapPresentedCard("Active recall", in: app)
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 5))
    tap("Cancel")
    let line = app.otherElements["Active recall"].firstMatch
    XCTAssertTrue(line.waitForExistence(timeout: 5), app.debugDescription)
    line.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    tapSelectionAction("Edit Note", in: app, toolbar: "Saved PDF highlight actions")
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 5))
    tap("Cancel")
    // Holding a saved highlight must still allow a second, overlapping excerpt.
    let word = line.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
    word.press(forDuration: 1)
    tapSelectionAction("Excerpt", in: app)
    XCTAssertTrue(app.navigationBars["New card"].waitForExistence(timeout: 5))
    app.textViews["Title"].tap()
    app.textViews["Title"].typeText("Two excerpts share this passage")
    tap("Save")
    XCTAssertTrue(app.navigationBars["New card"].waitForNonExistence(timeout: 5))
    word.tap()
    let saved = app.scrollViews["Saved PDF highlight actions"].firstMatch
    XCTAssertTrue(saved.waitForExistence(timeout: 5))
    XCTAssertFalse(app.navigationBars["Overlapping highlights"].exists)
    // Wait for the chosen passage to replace the previous toolbar value.
    func expectPassage(_ title: String) {
      let change = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", title), object: saved)
      XCTAssertEqual(XCTWaiter.wait(for: [change], timeout: 5), .completed, String(describing: saved.value))
    }
    let first = saved.value as? String ?? ""
    XCTAssertTrue(["Active recall", "Two excerpts share this passage"].contains(first))
    word.tap()
    expectPassage(first == "Active recall" ? "Two excerpts share this passage" : "Active recall")
    word.tap()
    expectPassage(first)
    if first != "Two excerpts share this passage" {
      word.tap()
      expectPassage("Two excerpts share this passage")
    }
    tapSelectionAction("Edit Note", in: app, toolbar: "Saved PDF highlight actions")
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textViews["Title"].value as? String, "Two excerpts share this passage")
    // On the Mini the first swipe can expand the sheet without scrolling
    // to the last row. Scroll within the form until the action is reachable.
    let remove = app.buttons["Delete card"].firstMatch
    let form = app.collectionViews.containing(.button, identifier: "Formatted notes").firstMatch
    // A partially visible row can report isHittable even when its center
    // overlaps the home indicator. Bring the whole row above that area.
    let safeBottom = app.frame.maxY - 34
    for _ in 0..<4 {
      if remove.exists && remove.isHittable && remove.frame.maxY <= safeBottom { break }
      form.swipeUp()
    }
    XCTAssertTrue(remove.isHittable, app.debugDescription)
    remove.tap()
    tap("Delete card")
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForNonExistence(timeout: 5), app.debugDescription)
    chooseStudyMode("Map", in: app)
    tap("Active recall")
    openSelectedEditor(app)
    tap("Cancel")
    chooseStudyMode("Outline", in: app)
    tap("Active recall")
    openSelectedEditor(app)
    tap("Cancel")
    openNotebookSettings(app)
    tap("Review Flashcards")
    tap("Show Answer")
    tap("Good")
    XCTAssertTrue(app.staticTexts["Review Complete"].waitForExistence(timeout: 5))
    tap("Done")
    openNotebookSettings(app)
    tap("Review Flashcards")
    XCTAssertTrue(app.staticTexts["No cards due"].waitForExistence(timeout: 5))
  }
}

extension MobileTests {
  func testIndependentNotebook() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    openStudy(app)
    openShelfMenu("Add", in: app)
    app.buttons["New notebook"].tap()
    let name = app.textFields["Name"]
    name.tap()
    name.typeText("Research")
    app.buttons["Create"].tap()
    XCTAssertTrue(app.buttons["Back"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    openNotebookActions(app)
    XCTAssertEqual(app.buttons.matching(identifier: "New card").count, 1)
    app.buttons["New card"].tap()
    let title = app.textViews["Title"]
    XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
    title.tap()
    title.typeText("This is my first idea")
    app.buttons["Save"].tap()
    XCTAssertTrue(app.buttons["This is my first idea"].waitForExistence(timeout: 5), app.debugDescription)
    chooseStudyMode("Map", in: app)
    app.buttons["Zoom out"].tap()
    app.buttons["This is my first idea"].tap()
    openSelectedEditor(app)
    app.buttons["Cancel"].tap()
    app.buttons["Share / Export"].tap()
    for label in ["Export to Markdown…", "Export to OPML…", "Export to Anki (TSV)…", "Import MarginNote 3…"] {
      let item = app.buttons[label]
      XCTAssertTrue(item.exists)
      XCTAssertTrue(app.frame.contains(item.frame))
    }
    app.buttons["More export options"].tap()
    XCTAssertTrue(app.buttons["Share Org"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Export to MarginNote Package (.marginpkg)…"].exists)
    app.buttons["Back to Share / Export"].tap()
    app.buttons["Export to Markdown…"].tap()
    assertSaveToFilesAvailable(in: app)
  }
}

extension MobileTests {
  func testAnnotationToolsScrollAndReturnOnExpansion() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    let strip = app.scrollViews["PDF annotation tools"].firstMatch
    XCTAssertTrue(strip.waitForExistence(timeout: 6), app.debugDescription)
    func visible(_ label: String) -> Bool {
      let item = strip.buttons[label].firstMatch
      return item.exists && strip.frame.insetBy(dx: -1, dy: -1).contains(item.frame) && item.isHittable
    }
    func capture(_ title: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = title
      shot.lifetime = .keepAlways
      add(shot)
    }
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    if grip.exists {
      let center = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      let direction: CGFloat = strip.frame.midX > grip.frame.midX ? 1 : -1
      center.press(forDuration: 0.15, thenDragTo: center.withOffset(CGVector(dx: direction * 130, dy: 0)))
    }
    let find = app.buttons["Find"].firstMatch
    let initial = find.frame
    XCTAssertTrue(visible("Hand / Drag") && visible("Capture area"))
    if !visible("Select Area") {
      // SwiftUI includes the status area in the horizontal scroll view's
      // accessibility frame. Swipe at the actual toolbar button height.
      let y = initial.midY - app.frame.minY
      let start = app.coordinate(withNormalizedOffset: .zero).withOffset(
        CGVector(dx: strip.frame.maxX - app.frame.minX - 10, dy: y))
      start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: -strip.frame.width, dy: 0)))
    }
    let end = NSPredicate { _, _ in visible("Highlighter") && visible("Eraser") && visible("Text Box") && visible("Select Area") }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: end, object: app)], timeout: 5),
                   .completed, app.debugDescription)
    XCTAssertEqual(find.frame, initial)
    XCTAssertLessThanOrEqual(strip.frame.maxX, find.frame.minX + 1)
    capture("Drawing tools on narrow toolbar")
    strip.buttons["Highlighter"].firstMatch.tap()
    let marker = app.buttons["Highlighter"].firstMatch
    XCTAssertTrue(marker.waitForExistence(timeout: 6) && marker.isSelected)
    app.buttons["Cancel"].firstMatch.tap()
    if grip.exists { grip.doubleTap() }
    device.orientation = .landscapeLeft
    let expanded = NSPredicate { _, _ in visible("Hand / Drag") && visible("Select Area") }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: expanded, object: app)], timeout: 6),
                   .completed, app.debugDescription)
    XCTAssertTrue(app.frame.contains(strip.frame))
    capture("Full annotation toolbar")
    strip.buttons["Eraser"].firstMatch.tap()
    let erase = app.buttons["Eraser"].firstMatch
    XCTAssertTrue(erase.waitForExistence(timeout: 6) && erase.isSelected)
    app.buttons["Cancel"].firstMatch.tap()
  }

  func testCaptureKeepsViewportAndAllowsPinch() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    let heading = app.otherElements["Field notes"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 5))
    let before = heading.frame
    let capture = app.buttons["Capture area"].firstMatch
    capture.tap()
    let paper = app.otherElements["Page crop"].firstMatch
    XCTAssertTrue(paper.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(capture.isSelected)
    let scan = app.buttons["Crop Excerpt"].firstMatch
    XCTAssertTrue(scan.isHittable && app.frame.contains(scan.frame))
    XCTAssertEqual(capture.frame.midY, scan.frame.midY, accuracy: 1)
    XCTAssertEqual(before.midY, heading.frame.midY, accuracy: 1)
    XCTAssertEqual(before.width, heading.frame.width, accuracy: 1)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Capture in document toolbar"
    shot.lifetime = .keepAlways
    add(shot)
    // On a physical Mini XCTest clips a landscape pinch on the trailing
    // pane to a 127-point strip. Rotate with capture active so both touches
    // start inside the PDF. Keep the split and use its new fitted scale.
    if UIDevice.current.userInterfaceIdiom == .pad {
      device.orientation = .portrait
      let rotated = NSPredicate { _, _ in paper.exists && paper.frame.height > paper.frame.width * 2 }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: rotated, object: app)], timeout: 6),
                     .completed, app.debugDescription)
      XCTAssertTrue(capture.isSelected && scan.isHittable)
    }
    // The first heading may leave the viewport when zooming in around
    // the center of the split. Track the second heading on a tall page.
    let reference = UIDevice.current.userInterfaceIdiom == .pad
      ? app.otherElements["Active recall"].firstMatch : heading
    let fitted = reference.frame.width
    paper.pinch(withScale: 1.4, velocity: 1)
    XCTAssertTrue(capture.isSelected)
    XCTAssertFalse(app.buttons["Undo"].firstMatch.isEnabled)
    XCTAssertGreaterThan(reference.frame.width, fitted * 1.05)
    let zoom = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    zoom.name = "Zoomed capture"
    zoom.lifetime = .keepAlways
    add(zoom)
    let zoomed = reference.frame
    app.buttons["Hand / Drag"].tap()
    XCTAssertTrue(paper.waitForNonExistence(timeout: 5))
    XCTAssertEqual(zoomed.width, reference.frame.width, accuracy: 1)
    XCTAssertEqual(zoomed.midY, reference.frame.midY, accuracy: 1)
  }

  func testAdjustCropExcerptAndUndo() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    let crop = app.buttons["Crop Excerpt"].firstMatch
    XCTAssertTrue(crop.waitForExistence(timeout: 6))
    XCTAssertTrue(crop.isHittable && app.frame.contains(crop.frame))
    crop.tap()
    let page = app.otherElements["Page crop"].firstMatch
    XCTAssertTrue(page.waitForExistence(timeout: 6))
    let save = app.buttons["Save"].firstMatch
    XCTAssertFalse(save.isEnabled)
    for name in ["Select whole page", "Clear", "Recognize text", "Cancel", "Save"] {
      XCTAssertTrue(app.frame.contains(app.buttons[name].firstMatch.frame), name)
    }
    func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
      page.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y))
    }
    func snapshot(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    point(0.05, 0.06).press(forDuration: 0.12, thenDragTo: point(0.86, 0.44))
    XCTAssertTrue(save.isEnabled)
    let before = page.value as? String
    point(0.86, 0.44).press(forDuration: 0.12, thenDragTo: point(0.68, 0.20))
    XCTAssertNotEqual(page.value as? String, before)
    snapshot("Adjusted crop")
    let prior = page.value as? String
    let orientation = device.orientation
    func rotate(_ target: UIDeviceOrientation) {
      device.orientation = target
      let settled = NSPredicate { _, _ in
        let bounds = app.frame
        guard (bounds.width > bounds.height) == target.isLandscape,
              page.exists && bounds.contains(page.frame), save.isHittable && save.isEnabled else { return false }
        let image = page.frame
        return image.height > 100 && abs(image.width / image.height - 420.0 / 590.0) < 0.02
      }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: app)], timeout: 6),
                     .completed)
      for name in ["Select whole page", "Clear", "Recognize text", "Cancel", "Save"] {
        let button = app.buttons[name].firstMatch
        XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), name)
      }
    }
    rotate(orientation.isLandscape ? .portrait : .landscapeLeft)
    if UIDevice.current.userInterfaceIdiom == .phone {
      XCTAssertGreaterThan(page.frame.height, app.frame.height * 0.62)
      XCTAssertLessThan(page.frame.maxX, app.buttons["Recognize text"].firstMatch.frame.minX)
    }
    snapshot("Rotated crop")
    rotate(orientation)
    let restored = NSPredicate { _, _ in (page.value as? String) == prior && save.isHittable }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restored, object: page)], timeout: 6),
                   .completed)
    save.tap()
    XCTAssertTrue(page.waitForNonExistence(timeout: 5))
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 5))
    let actions = app.scrollViews["Saved PDF highlight actions"].firstMatch
    XCTAssertTrue(actions.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(actions.frame))
    snapshot("Crop source")
    app.buttons["Undo"].firstMatch.tap()
    XCTAssertTrue(actions.waitForNonExistence(timeout: 5))
    app.buttons["Redo"].firstMatch.tap()
    if !app.buttons["Edit Card"].firstMatch.exists { app.buttons["Restore study pane"].tap() }
    app.buttons["Edit Card"].firstMatch.tap()
    let image = app.images["Image excerpt"].firstMatch
    XCTAssertTrue(image.waitForExistence(timeout: 5))
    XCTAssertGreaterThan(image.frame.width, 2 * image.frame.height)
    snapshot("Crop image")
  }

  func testLassoExcerptInReader() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    let tool = app.buttons["Lasso Excerpt"].firstMatch
    XCTAssertTrue(tool.waitForExistence(timeout: 6))
    tool.tap()
    let paper = app.otherElements["Page lasso"].firstMatch
    XCTAssertTrue(paper.waitForExistence(timeout: 5))
    XCTAssertTrue(tool.isSelected)
    let width = paper.frame.width
    let origin = paper.coordinate(withNormalizedOffset: .zero)
    func vertex(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
      origin.withOffset(CGVector(dx: x * width, dy: y * width))
    }
    func snapshot(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    let first = vertex(0.04, 0.10)
    first.tap()
    vertex(0.70, 0.10).tap()
    vertex(0.70, 0.28).tap()
    vertex(0.35, 0.28).tap()
    vertex(0.35, 0.48).tap()
    vertex(0.04, 0.48).tap()
    snapshot("Lasso in progress")
    XCTAssertEqual(paper.value as? String, "6 points")
    first.tap()
    let actions = app.scrollViews["Saved PDF highlight actions"].firstMatch
    XCTAssertTrue(actions.waitForExistence(timeout: 5))
    XCTAssertTrue(paper.frame.contains(actions.frame))
    XCTAssertFalse(app.descendants(matching: .any)["Start of highlight"].firstMatch.exists)
    snapshot("Lasso excerpt in reader")
    tool.tap()
    XCTAssertTrue(paper.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Hand / Drag"].firstMatch.isSelected)
    app.buttons["Undo"].firstMatch.tap()
    XCTAssertTrue(actions.waitForNonExistence(timeout: 5))
    app.buttons["Redo"].firstMatch.tap()
    if !app.buttons["Edit Card"].firstMatch.exists { app.buttons["Restore study pane"].tap() }
    app.buttons["Edit Card"].firstMatch.tap()
    XCTAssertTrue(app.images["Image excerpt"].waitForExistence(timeout: 5))
    snapshot("Lasso image in editor")
  }

  func testImageExcerptAndTransferMenu() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    openStudy(app)
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'"))
      .firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12))
    openShelfMenu("Libraries", in: app)
    app.buttons["Library Tools…"].tap()
    for label in ["Import library folder", "Export library with files"] {
      let item = app.buttons[label]
      XCTAssertTrue(item.waitForExistence(timeout: 5))
      XCTAssertTrue(app.frame.contains(item.frame))
    }
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.85)).tap()
    notebook.tap()
    revealDocumentControlsIfNeeded(app)
    XCTAssertTrue(app.buttons["Document Options"].firstMatch.waitForExistence(timeout: 5))
    app.buttons["Capture area"].tap()
    let crop = app.otherElements["Page crop"].firstMatch
    XCTAssertTrue(crop.waitForExistence(timeout: 5), app.debugDescription)
    crop.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.47)).press(
      forDuration: 0.15,
      thenDragTo: crop.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.08)))
    let undo = app.buttons["Undo"].firstMatch
    let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: undo)
    XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 5), .completed)
    let actions = app.scrollViews["Saved PDF highlight actions"]
    XCTAssertTrue(actions.waitForExistence(timeout: 5))
    XCTAssertTrue(crop.frame.contains(actions.frame))
    XCTAssertTrue(actions.buttons["pdf-selection-Copy"].isHittable)
    let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    capture.name = "Rectangle captured in reader"
    capture.lifetime = .keepAlways
    add(capture)
    let first = app.descendants(matching: .any)["Start of highlight"].firstMatch
    let last = app.descendants(matching: .any)["End of highlight"].firstMatch
    XCTAssertTrue(last.waitForExistence(timeout: 5))
    for handle in [first, last] {
      XCTAssertTrue(crop.frame.contains(handle.frame))
      XCTAssertGreaterThanOrEqual(handle.frame.width, 44)
      XCTAssertGreaterThanOrEqual(handle.frame.height, 44)
      XCTAssertFalse(actions.frame.contains(CGPoint(x: handle.frame.midX, y: handle.frame.midY)))
    }
    app.buttons["Capture area"].tap()
    XCTAssertTrue(crop.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Hand / Drag"].isSelected)
    XCTAssertTrue(first.isHittable && last.isHittable)
    let width = last.frame.midX - first.frame.midX
    XCTAssertGreaterThan(width, 40)
    let knob = last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    knob.press(forDuration: 0.25, thenDragTo: knob.withOffset(CGVector(dx: -width * 0.45, dy: 0)))
    XCTAssertTrue(last.waitForExistence(timeout: 5))
    let shortened = last.frame.midX - first.frame.midX
    XCTAssertLessThan(shortened, width * 0.85)
    let adjusted = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    adjusted.name = "Adjusted image excerpt"
    adjusted.lifetime = .keepAlways
    add(adjusted)
    undo.tap()
    XCTAssertEqual(last.frame.midX - first.frame.midX, width, accuracy: 3)
    app.buttons["Redo"].firstMatch.tap()
    XCTAssertEqual(last.frame.midX - first.frame.midX, shortened, accuracy: 3)
    undo.tap()
    undo.tap()
    XCTAssertTrue(app.buttons["Redo"].firstMatch.isEnabled)
    app.buttons["Redo"].firstMatch.tap()
    if !app.buttons["Edit Card"].firstMatch.exists { app.buttons["Restore study pane"].tap() }
    app.buttons["Edit Card"].firstMatch.tap()
    XCTAssertTrue(app.images["Image excerpt"].waitForExistence(timeout: 5), app.debugDescription)
  }
}

extension MobileTests {
  func testReviewShelfGrid() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, previous = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview", "-sampleReviewShelf"]
    app.launch()
    let tab = app.buttons["library-Review"]
    XCTAssertTrue(tab.waitForExistence(timeout: 12))
    tab.tap()
    let deck = app.buttons["Practice"], notebook = app.buttons["Field notes"]
    XCTAssertTrue(deck.waitForExistence(timeout: 10), app.debugDescription)
    let filter = app.buttons["Filter review decks"]
    XCTAssertEqual(filter.value as? String, "Custom")
    XCTAssertTrue(app.buttons["Empty deck"].exists)
    XCTAssertFalse(notebook.exists)
    captureNotebookShelf("Default custom review decks")
    filter.tap()
    app.scrollViews["review.actions"].firstMatch.buttons["All"].tap()
    XCTAssertTrue(notebook.waitForExistence(timeout: 5))
    app.buttons["Recent"].tap()
    XCTAssertLessThan(deck.frame.midX, notebook.frame.midX)
    XCTAssertFalse(app.buttons["Empty deck"].exists)
    XCTAssertEqual(deck.value as? String, "1 due, 1 card")
    app.buttons["Name"].tap()
    XCTAssertLessThan(notebook.frame.midX, deck.frame.midX)
    for tile in [deck, notebook] { XCTAssertTrue(tile.isHittable && app.frame.contains(tile.frame)) }
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Review shelf"
    shot.lifetime = .keepAlways
    add(shot)
    tapVisibleCenter(app.buttons["Search review decks"], in: app)
    let query = app.textFields["Search card decks…"]
    XCTAssertTrue(query.waitForExistence(timeout: 5), app.debugDescription)
    query.tap()
    query.typeText("missing")
    XCTAssertTrue(app.staticTexts["No Decks Found"].waitForExistence(timeout: 5))
    if UIDevice.current.userInterfaceIdiom == .pad {
      for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
        device.orientation = orientation
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
          (app.frame.width > app.frame.height) == orientation.isLandscape
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 5), .completed)
        XCTAssertEqual(query.value as? String, "missing")
      }
    }
    tapVisibleCenter(app.buttons["Cancel"], in: app)
    XCTAssertTrue(deck.waitForExistence(timeout: 5) && deck.isHittable)
    XCTAssertLessThan(notebook.frame.midX, deck.frame.midX)
    tapVisibleCenter(app.buttons["Search review decks"], in: app)
    query.tap()
    query.typeText("Prac")
    XCTAssertFalse(notebook.exists)
    deck.tap()
    let answer = app.buttons["Show Answer"]
    XCTAssertTrue(answer.waitForExistence(timeout: 5))
    let sessionShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    sessionShot.name = "Review from shelf"
    sessionShot.lifetime = .keepAlways
    add(sessionShot)
    answer.tap()
    app.buttons["Good"].tap()
    app.buttons["Done"].tap()
    let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0 due, 1 card'"), object: deck)
    XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 6), .completed)
    XCTAssertEqual(query.value as? String, "Prac")
    XCTAssertFalse(notebook.exists)
    tapVisibleCenter(app.buttons["Cancel"], in: app)
    notebook.tap()
    XCTAssertTrue(answer.waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Card 1 of 1"].exists)
    app.buttons["Close"].tap()
    app.buttons["Recent"].tap()
    let recent = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      notebook.exists && deck.exists && notebook.frame.midX < deck.frame.midX
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [recent], timeout: 6), .completed)
    XCTAssertEqual(notebook.value as? String, "0 due, 1 card")
    deck.tap()
    XCTAssertTrue(answer.waitForExistence(timeout: 5))
    checkReviewControls(app, answers: false)
    captureNotebookShelf("Shelf practice question")
    answer.tap()
    let good = app.buttons["Good"]
    XCTAssertTrue(good.waitForExistence(timeout: 5))
    XCTAssertEqual(good.value as? String, "6 days")
    checkReviewControls(app, answers: true)
    captureNotebookShelf("Shelf practice answer")
    good.tap()
    app.buttons["Undo last grade"].tap()
    XCTAssertTrue(good.waitForExistence(timeout: 5))
    XCTAssertEqual(good.value as? String, "6 days")
    app.buttons["Close"].tap()
    app.buttons["Filter review decks"].tap()
    app.buttons["Due"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["No decks due"].waitForExistence(timeout: 5))
    app.buttons["Manage decks"].tap()
    let empty = app.buttons["Empty deck"]
    XCTAssertTrue(empty.waitForExistence(timeout: 5))
    empty.tap()
    XCTAssertTrue(app.buttons["Add cards"].waitForExistence(timeout: 5))
  }

  func testManageDeck() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    func enter(_ field: String, _ text: String) {
      let input = field == "Title" ? app.textViews[field].firstMatch : app.textFields[field].firstMatch
      XCTAssertTrue(input.waitForExistence(timeout: 5))
      input.tap()
      input.typeText(text)
    }
    openShelfMenu("Add", in: app)
    tap("New notebook")
    enter("Name", "Research")
    tap("Create")
    openNotebookActions(app)
    tap("New card")
    enter("Title", "Recall")
    tap("Save")
    app.buttons["Back"].firstMatch.tap()
    tap("library-Review")
    tap("Study schedule")
    tap("Review library (1)")
    tap("Show Answer")
    tap("Again")
    tap("Undo last grade")
    tap("Close")
    XCTAssertTrue(app.buttons["Review library (1)"].waitForExistence(timeout: 5))
    app.navigationBars["Study schedule"].buttons.element(boundBy: 0).tap()
    tap("New deck")
    enter("Name", "Practice")
    tap("Create")
    XCTAssertTrue(app.navigationBars["Practice"].waitForExistence(timeout: 5))
    tap("Add cards")
    tap("Research")
    tap("Select visible")
    tap("Add selected (1)")
    tap("Review due cards (1)")
    tap("Show Answer")
    tap("Good")
    tap("Done")
    XCTAssertTrue(app.buttons["Review due cards (0)"].waitForExistence(timeout: 5))
    tap("Review due cards (0)")
    XCTAssertTrue(app.staticTexts["No cards due"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Show Answer"].exists)
    tap("Close")
    let member = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Recall'")).firstMatch
    XCTAssertTrue(member.waitForExistence(timeout: 5))
    member.tap()
    XCTAssertTrue(app.textViews["Title"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textViews["Title"].value as? String, "Recall")
    tap("Cancel")
    app.buttons["Back"].firstMatch.tap()
    tap("Rename deck")
    enter("Name", " today")
    tap("Save")
    XCTAssertTrue(app.navigationBars["Practice today"].waitForExistence(timeout: 5))
    tap("Delete deck")
    tap("Delete")
    XCTAssertTrue(app.buttons["New deck"].waitForExistence(timeout: 5))
    tap("Search library")
    let search = app.searchFields.firstMatch
    search.tap()
    search.typeText("Recal")
    let result = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Recall'")).firstMatch
    XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
    result.tap()
    XCTAssertTrue(app.textViews["Title"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textViews["Title"].value as? String, "Recall")
  }
}

extension MobileTests {
  func testCloudHealthAndConflictSheet() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let device = XCUIDevice.shared, previous = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), name + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), name)
      button.tap()
    }
    for mode in ["light", "dark"] {
      app.launchArguments = ["-isolatedStudyTest", "-sampleShelfFolders", "-cloudPickerTest",
                             "-CloudConflictTest", "YES", "-TestAppearance", mode]
      app.launch()
      tap("Cloud options for Field notes")
      tap("testing")
      tap("Sync health")
      tap("Verify Local Integrity")
      XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'No local integrity issues'"))
        .firstMatch.waitForExistence(timeout: 8), app.debugDescription)
      XCTAssertEqual(app.switches["Smart Auto-Sync"].firstMatch.value as? String, "0")
      captureNotebookShelf("Cloud health " + mode)
      tap("Conflicts (1)")
      XCTAssertTrue(app.staticTexts["Swallows returned in May."].waitForExistence(timeout: 5), app.debugDescription)
      captureNotebookShelf("Conflict diff " + mode)
      tap("Merge Manually")
      let merged = app.textViews["Merged text"].firstMatch
      XCTAssertTrue(merged.waitForExistence(timeout: 5))
      XCTAssertTrue(app.frame.contains(merged.frame))
      tap("Cancel")
      tap("Keep Mine")
      XCTAssertTrue(app.buttons["Conflicts (1)"].waitForNonExistence(timeout: 5))
      tap("Sync health")
      tap("Done")
      app.terminate()
    }
  }

  func testCloudUploadProgressStaysInsidePanel() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-largeStudy", "-sampleShelfFolders", "-cloudPickerTest"]
    app.launch()
    let open = app.buttons["Cloud options for Field notes"].firstMatch
    XCTAssertTrue(open.waitForExistence(timeout: 10))
    open.tap()
    let space = app.buttons["testing"].firstMatch
    XCTAssertTrue(space.waitForExistence(timeout: 6))
    space.tap()
    let sync = app.buttons["Sync to Cloud"].firstMatch
    XCTAssertTrue(sync.waitForExistence(timeout: 6))
    let original = sync.frame
    sync.tap()
    let progress = app.progressIndicators["Sync progress"].firstMatch
    XCTAssertTrue(progress.waitForExistence(timeout: 4), app.debugDescription)
    let caption = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Uploading'")).firstMatch
    XCTAssertTrue(caption.waitForExistence(timeout: 2))
    XCTAssertTrue(app.frame.contains(progress.frame) && app.frame.contains(caption.frame))
    XCTAssertEqual(sync.frame.minY, original.minY, accuracy: 1)
    captureNotebookShelf("OpenCloud upload progress")
    XCTAssertTrue(progress.waitForNonExistence(timeout: 8))
    XCTAssertTrue(app.buttons["Done"].isHittable)
    app.buttons["Done"].tap()
  }

  func testCloudGroupsNotebooksAndLabelsEmptyTitles() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleShelfFolders", "-cloudPickerTest"]
    app.launch()
    let button = app.buttons["Cloud options for Field notes"].firstMatch
    XCTAssertTrue(button.waitForExistence(timeout: 12))
    button.tap()
    app.buttons["testing"].tap()
    app.buttons["Show All Items"].tap()
    app.buttons["Cloud Only"].tap()
    let show = app.buttons["Show notebooks (2)"].firstMatch
    XCTAssertTrue(show.waitForExistence(timeout: 8))
    XCTAssertTrue(app.frame.contains(show.frame))
    XCTAssertEqual(app.staticTexts.matching(identifier: "A cloud book").count, 1)
    let backup = app.staticTexts["Backup 2025-04-05 06:07:08 · A cloud book"]
    XCTAssertTrue(backup.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(backup.frame))
    XCTAssertFalse(app.staticTexts["(null)"].exists)
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Untitled Notebook'")).firstMatch.exists)
    captureNotebookShelf("Grouped cloud books")
    show.tap()
    let children = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Notebook · ' AND NOT label CONTAINS 'Cloud only'"))
    XCTAssertTrue(children.firstMatch.waitForExistence(timeout: 5))
    XCTAssertNotEqual(children.element(boundBy: 0).label, children.element(boundBy: 1).label)
    captureNotebookShelf("Expanded cloud book")
    app.buttons["Hide notebooks"].tap()
    XCTAssertTrue(show.waitForExistence(timeout: 5))
    app.buttons["Done"].tap()
  }

  func testCloudDefaultsToMainWithoutLegacyUploads() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-largeStudy", "-sampleShelfFolders", "-cloudPickerTest", "-cloudMainTest"]
    app.launch()
    let open = app.buttons["Cloud options for Field notes"].firstMatch
    XCTAssertTrue(open.waitForExistence(timeout: 10))
    open.tap()
    // Once default library `main` is bound, tapping the shelf sync button starts
    // syncing in the background without popping up the modal; open OpenCloud
    // from the toolbar (or a second tap) to inspect the bound library.
    XCTAssertFalse(app.staticTexts["Cloud Library: main"].exists)
    let cloudToolbar = app.buttons["OpenCloud"].firstMatch
    XCTAssertTrue(cloudToolbar.waitForExistence(timeout: 5))
    cloudToolbar.tap()
    let title = app.staticTexts["Cloud Library: main"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertTrue(app.frame.contains(title.frame))
    XCTAssertFalse(app.statusBars.firstMatch.exists)
    captureNotebookShelf("Default cloud library")
    app.buttons["Switch…"].tap()
    XCTAssertTrue(app.buttons["testing"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Root (Legacy)"].exists)
    app.buttons["testing"].tap()
    XCTAssertTrue(app.staticTexts["Cloud Library: testing"].waitForExistence(timeout: 5))
    app.buttons["Done"].tap()
  }

  func testCloudLibraryPickerPreservesFocus() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-largeStudy", "-sampleShelfFolders", "-cloudPickerTest"]
    app.launch()
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 10), name + app.debugDescription)
      XCTAssertTrue(app.frame.contains(item.frame) && item.isHittable, name + app.debugDescription)
      return item
    }
    button("Cloud options for Field notes").tap()
    XCTAssertTrue(app.staticTexts["Choose Cloud Library"].waitForExistence(timeout: 6))
    XCTAssertFalse(app.buttons["Root (Legacy)"].exists)
    _ = button("Create & Use")
    button("Refresh").tap()
    captureNotebookShelf("Cloud library picker")
    button("testing").tap()
    XCTAssertTrue(app.staticTexts["Cloud Library: testing"].waitForExistence(timeout: 6))
    _ = button("Sync to Cloud")
    _ = button("Show All Items")
    captureNotebookShelf("Focused cloud item")
    XCUIDevice.shared.orientation = .landscapeLeft
    button("Switch…").tap()
    _ = button("testing")
    captureNotebookShelf("Wide cloud picker")
    XCUIDevice.shared.orientation = .portrait
    button("Cancel").tap()
    button("Show All Items").tap()
    button("Sync Now").tap()
    XCTAssertTrue(app.textFields["Search titles"].waitForExistence(timeout: 6))
    button("Done").tap()
    XCTAssertTrue(app.textFields["Search titles"].waitForNonExistence(timeout: 5))
  }

  func testShelfCoverMenusAndDestinations() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    device.orientation = phone ? .portrait : .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-largeStudy", "-sampleShelfFolders"]
    app.launch()
    let panel = app.scrollViews["shelf.actions"].firstMatch
    let book = app.buttons["book-Field notes"]
    let bookButton = app.buttons["Actions for Field notes"].firstMatch
    let folderButton = app.buttons["Actions for folder ImportedDocuments"].firstMatch
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func check(_ names: [String], width: CGFloat, anchor: CGRect, name: String) {
      XCTAssertTrue(panel.waitForExistence(timeout: 5))
      let frame = panel.frame
      capture(name)
      XCTAssertEqual(frame.width, width, accuracy: 1)
      XCTAssertTrue(app.frame.insetBy(dx: 11, dy: 11).contains(frame), panel.debugDescription)
      XCTAssertEqual(anchor.width, 44, accuracy: 1)
      XCTAssertEqual(anchor.height, 44, accuracy: 1)
      // The Mac ellipsis is 22 by 16, inset 4 from the right and 6 from the title.
      let glyph = CGPoint(x: anchor.maxX - 15, y: anchor.minY + 14)
      XCTAssertTrue(frame.minX <= glyph.x && glyph.x <= frame.maxX, "Anchor \(anchor), panel \(frame)")
      let edge = frame.midY < glyph.y ? frame.maxY : frame.minY
      XCTAssertEqual(abs(edge - glyph.y), 18, accuracy: 2, "Anchor \(anchor), panel \(frame)")
      var bottom = frame.minY
      for label in names {
        let item = panel.buttons[label].firstMatch
        XCTAssertTrue(item.isHittable, label)
        XCTAssertGreaterThanOrEqual(item.frame.height, 44 - 0.001, label)
        XCTAssertTrue(frame.insetBy(dx: -1, dy: -1).contains(item.frame), label)
        XCTAssertGreaterThanOrEqual(item.frame.minY, bottom - 1)
        bottom = item.frame.maxY
      }
    }
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    let bookAnchor = bookButton.frame
    let folder = app.buttons["folder-ImportedDocuments"]
    XCTAssertEqual(book.frame.width, 148, accuracy: 1)
    XCTAssertEqual(folder.frame.width, book.frame.width, accuracy: 1)
    XCTAssertEqual(book.frame.height, 214, accuracy: 1)
    XCTAssertEqual(folder.frame.maxY, book.frame.maxY, accuracy: 1)
    XCTAssertEqual(bookAnchor.minY, book.frame.maxY, accuracy: 1)
    XCTAssertEqual(bookAnchor.maxX, book.frame.maxX, accuracy: 1)
    XCTAssertFalse(app.staticTexts["Page 1 of 441"].exists)
    let cloud = app.buttons["Cloud options for Field notes"].firstMatch
    XCTAssertTrue(cloud.isHittable)
    XCTAssertEqual(cloud.frame.midX, book.frame.midX, accuracy: 1)
    XCTAssertLessThanOrEqual(cloud.frame.maxX, bookAnchor.minX)
    capture("Shelf book and folder")
    bookButton.tap()
    let export = "Export to MarginNote Package (.marginpkg)…"
    check(["Add to Study…", "Move to…", "Move to Library…", "Rename…", "Import PDF Highlights…", export, "Delete"],
          width: 220, anchor: bookAnchor, name: "Shelf document actions")
    panel.buttons["Move to…"].tap()
    let root = panel.buttons["All Documents (Root)"].firstMatch
    XCTAssertTrue(root.waitForExistence(timeout: 5))
    XCTAssertTrue(root.isSelected && !root.isEnabled)
    capture("Shelf move destinations")
    device.orientation = phone ? .landscapeLeft : .portrait
    let settled = NSPredicate { _, _ in
      (app.frame.width > app.frame.height) == phone && root.exists && root.isSelected
        && app.frame.insetBy(dx: 11, dy: 11).contains(panel.frame)
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: app)],
                                  timeout: 6), .completed)
    capture("Rotated move destinations")
    panel.buttons["Back from Move to"].tap()
    panel.buttons["Rename…"].tap()
    XCTAssertTrue(app.textFields["Document Title"].waitForExistence(timeout: 5))
    app.buttons["Cancel"].firstMatch.tap()
    device.orientation = phone ? .portrait : .landscapeLeft
    XCTAssertTrue(folderButton.waitForExistence(timeout: 5))
    let folderAnchor = folderButton.frame
    folderButton.tap()
    check(["Add to Study…", "Move to…", "Rename Folder…", export, "Delete Folder"],
          width: 210, anchor: folderAnchor, name: "Shelf folder actions")
    XCTAssertFalse(panel.buttons["Add to Study…"].isEnabled)
    panel.buttons["Move to…"].tap()
    XCTAssertTrue(root.waitForExistence(timeout: 5))
    XCTAssertFalse(panel.buttons["ImportedDocuments"].exists)
    XCTAssertFalse(panel.buttons["ImportedDocuments / Archive"].exists)
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.15)).tap()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    bookButton.tap()
    panel.buttons["Move to…"].tap()
    let field = panel.textFields["Find a folder"]
    field.tap()
    field.typeText("winter")
    let winter = panel.buttons["ImportedDocuments / Archive / Winter"].firstMatch
    XCTAssertTrue(winter.waitForExistence(timeout: 5))
    XCTAssertTrue(winter.isHittable)
    capture("Matching shelf destination")
    winter.tap()
    XCTAssertTrue(book.waitForNonExistence(timeout: 5))
    app.buttons["folder-ImportedDocuments"].tap()
    app.buttons["folder-Archive"].tap()
    app.buttons["folder-Winter"].tap()
    XCTAssertTrue(book.waitForExistence(timeout: 5))
    bookButton.tap()
    panel.buttons["Move to…"].tap()
    XCTAssertTrue(winter.isSelected && !winter.isEnabled)
    root.tap()
    XCTAssertTrue(book.waitForNonExistence(timeout: 5))
    for _ in 0..<3 { app.buttons["Up one level"].tap() }
    XCTAssertTrue(book.waitForExistence(timeout: 5))
  }

  func testShelfDocumentNamingKeepsDraftThroughRotation() {
    checkDocumentNaming(largeText: false)
  }

  func testShelfDocumentNamingAtLargeText() {
    checkDocumentNaming(largeText: true)
  }

  private func checkDocumentNaming(largeText: Bool) {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let previous = device.orientation
    device.orientation = .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    if largeText {
      app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    }
    app.launch()

    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = (largeText ? "Large text " : "") + name
      shot.lifetime = .keepAlways
      add(shot)
    }
    let field = app.textFields["Document Title"].firstMatch
    let cancel = app.buttons["Cancel"].firstMatch
    let rename = app.buttons["Rename"].firstMatch
    let original = app.buttons["book-Field notes"].firstMatch
    func openEditor() {
      XCTAssertTrue(original.waitForExistence(timeout: 10))
      openShelfMenu("Actions for Field notes", in: app)
      app.buttons["Rename…"].firstMatch.tap()
      XCTAssertTrue(field.waitForExistence(timeout: 5))
      XCTAssertEqual(field.value as? String, "Field notes")
      XCTAssertTrue(app.staticTexts["Rename Document"].exists)
    }
    func checkLayout() {
      XCTAssertEqual(field.frame.width, min(320, app.frame.width - 64), accuracy: 1)
      XCTAssertEqual(field.frame.midX, app.frame.midX, accuracy: 1)
      XCTAssertEqual(cancel.frame.minX, field.frame.minX, accuracy: 1)
      XCTAssertEqual(rename.frame.maxX, field.frame.maxX, accuracy: 1)
      XCTAssertLessThan(cancel.frame.maxX, rename.frame.minX)
      let keyboard = app.keyboards.firstMatch
      for element in [field, cancel, rename] {
        XCTAssertTrue(element.isHittable && app.frame.contains(element.frame), element.debugDescription)
        if keyboard.exists && !keyboard.frame.isEmpty {
          XCTAssertFalse(keyboard.frame.intersects(element.frame), element.debugDescription)
        }
      }
    }

    openEditor()
    field.typeText("   ")
    XCTAssertFalse(rename.isEnabled)
    field.typeText("Discard")
    checkLayout()
    cancel.tap()
    XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    openEditor()
    field.typeText("  Field jour")
    field.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    checkLayout()
    capture("Rename Document portrait")
    device.orientation = .landscapeLeft
    let settled = NSPredicate { _, _ in
      app.frame.width > app.frame.height && field.isHittable && rename.isHittable
        && abs(field.frame.midX - app.frame.midX) < 1
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: app)],
                                  timeout: 6), .completed)
    field.typeText("nal  ")
    XCTAssertEqual(field.value as? String, "  Field journal  ")
    checkLayout()
    capture("Rename Document landscape")
    field.typeText("\n")
    let renamed = app.buttons["book-Field journal"].firstMatch
    XCTAssertTrue(renamed.waitForExistence(timeout: 8))
    XCTAssertFalse(original.exists)
    renamed.tap()
    revealDocumentControlsIfNeeded(app)
    XCTAssertTrue(app.buttons["Document Options"].firstMatch.waitForExistence(timeout: 8))
  }

  func testEmptyShelfAndNestedFolderActions() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let previous = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-emptyShelf"]
    app.launch()
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), name)
      XCTAssertTrue(item.isHittable && app.frame.contains(item.frame), item.debugDescription)
      XCTAssertGreaterThanOrEqual(item.frame.height, 43.5)
      return item
    }
    func create(_ action: String, _ name: String) {
      button(action).tap()
      let field = app.textFields["Folder Name"].firstMatch
      XCTAssertTrue(field.waitForExistence(timeout: 5))
      field.typeText(name)
      app.buttons["Create"].firstMatch.tap()
      app.buttons["folder-" + name].firstMatch.tap()
    }

    XCTAssertTrue(app.staticTexts["No Documents"].waitForExistence(timeout: 12))
    let open = button("Import Document / Media…")
    let createFolder = button("Create Folder")
    XCTAssertEqual(open.frame.midY, createFolder.frame.midY, accuracy: 1)
    XCTAssertLessThan(open.frame.maxX, createFolder.frame.minX)
    _ = button("Try a sample PDF")
    capture("Empty bookshelf")
    create("Create Folder", "Study")
    let back = button("Back to All Documents")
    let subfolder = button("shelf.empty.create")
    let picker = button("Import to Folder…")
    if pad {
      XCTAssertEqual(back.frame.midY, subfolder.frame.midY, accuracy: 1)
      XCTAssertLessThan(subfolder.frame.maxX, picker.frame.minX)
      XCTAssertLessThan(picker.frame.maxX, back.frame.minX)
    } else {
      XCTAssertLessThan(subfolder.frame.maxY, picker.frame.minY)
      XCTAssertLessThan(picker.frame.maxY, back.frame.minY)
    }
    capture("Empty Study folder")
    picker.tap()
    let cancel = app.buttons["Cancel"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 10))
    cancel.tap()
    button("Back to All Documents").tap()
    app.buttons["folder-Study"].firstMatch.tap()
    create("shelf.empty.create", "Reading")
    device.orientation = pad ? .portrait : .landscapeLeft
    let parent = app.buttons["Back to Parent Folder"].firstMatch
    XCTAssertTrue(parent.waitForExistence(timeout: 6))
    XCTAssertEqual(parent.frame.midY, subfolder.frame.midY, accuracy: 1)
    device.orientation = pad ? .landscapeLeft : .portrait
    button("Back to Parent Folder").tap()
    XCTAssertTrue(app.buttons["folder-Reading"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["folder-Study"].exists)
  }

  func testEmptyFolderAtLargeText() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let previous = device.orientation
    device.orientation = .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-dropIntoFolder",
                           "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    app.launch()
    let folder = app.buttons["folder-Reading"].firstMatch
    XCTAssertTrue(folder.waitForExistence(timeout: 12))
    folder.tap()
    let back = app.buttons["Back to All Documents"].firstMatch
    XCTAssertTrue(back.waitForExistence(timeout: 5))
    let picker = app.buttons["Import to Folder…"].firstMatch
    XCTAssertGreaterThanOrEqual(back.frame.minY, picker.frame.maxY)
    if !back.isHittable { picker.swipeUp() }
    XCTAssertTrue(back.isHittable && app.frame.contains(back.frame), back.debugDescription)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Large text empty folder"
    shot.lifetime = .keepAlways
    add(shot)
    back.tap()
    XCTAssertTrue(folder.waitForExistence(timeout: 5))
  }

  func testBookshelfFolders() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    func verifyFolder(_ name: String) {
      let title = app.buttons["library-Study"].frame.minX < app.buttons["library-Document"].frame.maxX
        ? app.buttons["current-" + name] : app.navigationBars[name]
      XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
    }
    func create(_ name: String) {
      if app.buttons["shelf.manageLibraries"].exists {
        tap(app.buttons["current-Bookshelf"].exists ? "New Folder" : "New Subfolder")
      } else {
        tap("Folder actions")
        tap(app.navigationBars["Bookshelf"].exists ? "New Folder…" : "New Subfolder…")
      }
      let field = app.textFields["Folder Name"]
      XCTAssertTrue(field.waitForExistence(timeout: 5))
      XCTAssertEqual(field.value as? String, name == "Study" ? "Folder 1" : "Folder 2")
      XCTAssertTrue(app.staticTexts[name == "Study" ? "New Folder" : "New Subfolder in \"Study\""].exists)
      XCTAssertEqual(field.frame.width, 260, accuracy: 1)
      field.typeText(name)
      XCTAssertEqual(field.value as? String, name)
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name == "Study" ? "New Folder" : "New Subfolder"
      shot.lifetime = .keepAlways
      add(shot)
      tap("Create")
    }
    // The shelf appears before the asynchronous sample import enables navigation.
    let sample = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'")).firstMatch
    XCTAssertTrue(sample.waitForExistence(timeout: 12))
    create("Study")
    tap("folder-Study")
    create("Reading")
    tap("Up one level")
    tap("Select")
    tap("folder-Study")
    XCTAssertTrue(app.buttons["Add to Study…"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Add to Study…"].isEnabled)
    tap("Cancel selection")
    tap("Select")
    tap("book-Field notes")
    openShelfMenu("Move to…", in: app)
    XCTAssertFalse(app.buttons["All Documents (Root)"].isEnabled)
    tap("Study / Reading")
    // Like the Mac, a batch move leaves the source shelf open.
    verifyFolder("Bookshelf")
    XCTAssertFalse(app.buttons["book-Field notes"].exists)
    if app.buttons["current-Bookshelf"].exists { tap("current-Bookshelf") }
    else { tap("Folder actions"); tap("Folders…") }
    tap("Study / Reading")
    verifyFolder("Reading")
    tap("Folder actions")
    tap("Rename Folder…")
    let field = app.textFields["Folder Name"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "Reading")
    XCTAssertTrue(app.staticTexts["Rename Folder"].exists)
    field.typeText("Reading list")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Rename Folder"
    shot.lifetime = .keepAlways
    add(shot)
    tap("Rename")
    verifyFolder("Reading list")
    tap("Folder actions")
    tap("Move to…")
    XCTAssertFalse(app.buttons["Study / Reading list"].exists)
    tap("All Documents (Root)")
    openShelfMenu("Actions for folder Reading list", in: app)
    tap("Add to Study…")
    XCTAssertTrue(app.staticTexts["1 document selected"].waitForExistence(timeout: 6))
    tap("Cancel")
    tap("folder-Reading list")
    verifyFolder("Reading list")
    tap("Folder actions")
    tap("Delete Folder")
    tap("Delete")
    verifyFolder("Bookshelf")
    tap("book-Field notes")
    revealDocumentControlsIfNeeded(app)
    XCTAssertTrue(app.buttons["Document Options"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
  }
}

extension MobileTests {
  func testEditNoteTable() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let wide = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = wide ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTable"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes,'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 10))
    notebook.tap()
    chooseStudyMode("Outline", in: app)
    func openTable() {
      tap("Survey")
      openSelectedEditor(app)
      if !wide { tapCardEditorButton("Formatted notes", in: app) }
    }
    openTable()
    let note = app.textViews["Note text"]
    XCTAssertTrue(note.waitForExistence(timeout: 5))
    XCTAssertEqual(app.navigationBars["Formatted notes"].exists, !wide)
    if wide { XCTAssertEqual(note.frame.height, 330, accuracy: 2) }
    let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    capture.name = "Editable survey table"
    capture.lifetime = .keepAlways
    add(capture)
    let cell = note.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(dx: wide ? 73 : 80, dy: wide ? 79 : 87))
    cell.tap()
    note.typeText("Breezy")
    let expected = note.value as? String
    let lines = expected?.components(separatedBy: "\n") ?? []
    guard lines.count == 7 else { return XCTFail("Unexpected table contents: \(lines)") }
    XCTAssertTrue(lines[4].contains("Breezy"))
    XCTAssertEqual(lines[4].replacingOccurrences(of: "Breezy", with: ""), "Calm")
    XCTAssertEqual(Array(lines.prefix(4)), ["Checklist", "Question", "Answer", "Weather?"])
    XCTAssertEqual(Array(lines.suffix(2)), ["End note.", ""])
    if wide {
      assertWritingFieldVisible(note, in: app, lineOffset: 79)
      device.orientation = .portrait
      XCTAssertEqual(note.value as? String, expected)
      device.orientation = .landscapeLeft
      assertWritingFieldVisible(note, in: app, lineOffset: 79)
    } else { tap("Apply") }
    tap("Save")
    openTable()
    XCTAssertEqual(note.value as? String, expected)
    cell.tap()
    note.typeText("Cloudy")
    XCTAssertTrue((note.value as? String)?.contains("Cloudy") == true)
    let cancel = app.navigationBars[wide ? "Edit Card" : "Formatted notes"].buttons["Cancel"]
    XCTAssertTrue(cancel.isHittable && app.frame.contains(cancel.frame))
    cancel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    if wide {
      openTable()
      XCTAssertEqual(note.value as? String, expected)
      cell.tap()
      note.typeText("Local")
      let inlineText = note.value as? String
      tapCardEditorButton("Formatted notes", in: app)
      XCTAssertEqual(note.value as? String, inlineText)
      note.tap()
      note.typeText("Discard")
      app.navigationBars["Formatted notes"].buttons["Cancel"].tap()
      XCTAssertEqual(note.value as? String, inlineText)
      app.navigationBars["Edit Card"].buttons["Cancel"].tap()
      openTable()
    } else { tapCardEditorButton("Formatted notes", in: app) }
    XCTAssertEqual(note.value as? String, expected)
  }

  func testFormattedNote() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'"))
      .firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12))
    notebook.tap()
    openNotebookActions(app)
    tap("New card")
    let title = app.textViews["Title"]
    title.tap()
    title.typeText("This is the key idea")
    tapCardEditorButton("Formatted notes", in: app)
    let note = app.textViews["Note text"]
    XCTAssertTrue(note.waitForExistence(timeout: 5))
    note.tap()
    note.typeText("Remember this")
    tap("note.selectAll")
    tap("note.format.bold")
    tap("note.format.italic")
    tap("note.format.underline")
    func revealStyles() {
      if app.buttons["More formatting"].exists && !app.buttons["Strikethrough"].exists {
        tap("More formatting")
      }
    }
    revealStyles()
    let size = app.staticTexts["Font size"]
    XCTAssertGreaterThan(size.frame.width, 0)
    let initialSize = size.value as? String
    tap("Increase font size")
    let updatedSize = size.value as? String
    XCTAssertNotNil(updatedSize)
    XCTAssertNotEqual(initialSize, updatedSize)
    tap("Strikethrough")
    // The underlying card form also has a Highlight button on iPad. Target
    // the palette beside the size controls and tap its visible center, since
    // XCTest can try to scroll the nested SwiftUI menu button instead.
    func openPalette(_ label: String) {
      let matches = app.buttons.matching(NSPredicate(format: "label == %@", label))
      let row = size.frame.midY
      guard let menu = matches.allElementsBoundByIndex.first(where: {
        $0.frame.minY <= row && $0.frame.maxY >= row
      }) else { return XCTFail("Missing formatting menu " + label) }
      XCTAssertTrue(app.frame.contains(menu.frame))
      menu.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
    openPalette("Highlight")
    tap("Yellow")
    openPalette("Text color")
    tap("Blue")
    tap("Apply")
    tap("Save")
    chooseStudyMode("Outline", in: app)
    tap("This is the key idea")
    openSelectedEditor(app)
    tapCardEditorButton("Formatted notes", in: app)
    XCTAssertTrue(note.waitForExistence(timeout: 5))
    XCTAssertEqual(note.value as? String, "Remember this")
    tap("note.selectAll")
    revealStyles()
    XCTAssertEqual(size.value as? String, updatedSize)
    for name in ["note.format.bold", "note.format.italic", "note.format.underline", "Strikethrough"] {
      XCTAssertEqual(app.buttons[name].firstMatch.value as? String, "On", name + app.debugDescription)
    }
    note.typeText("Discard this")
    app.navigationBars["Formatted notes"].buttons["Cancel"].tap()
    tapCardEditorButton("Formatted notes", in: app)
    XCTAssertTrue(note.waitForExistence(timeout: 5))
    XCTAssertEqual(note.value as? String, "Remember this")
  }
}

extension MobileTests {
  func testAutomaticHighlightBatchSkipsThenMerges() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let previous = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleDrop", "-markedBatch"]
    app.launch()
    XCTAssertTrue(app.buttons["book-Field notes"].waitForExistence(timeout: 15))
    let source = app.descendants(matching: .any)["drop-source"].firstMatch
    let start = source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let target = app.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.48))
    start.press(forDuration: 1.0, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.7)
    let alert = app.alerts.firstMatch
    func choose(_ name: String) {
      let button = alert.buttons[name]
      XCTAssertTrue(button.waitForExistence(timeout: 10), app.debugDescription)
      XCTAssertTrue(app.frame.contains(alert.frame))
      XCTAssertTrue(app.frame.contains(button.frame))
      button.tap()
    }
    func offer(_ title: String) {
      let label = alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS '2 highlighted notes'", title)).firstMatch
      XCTAssertTrue(label.waitForExistence(timeout: 10), app.debugDescription)
      XCTAssertTrue(alert.staticTexts["Import PDF Highlights as Cards?"].exists)
    }
    choose("OK") // The third inbound document duplicates the first.
    offer("Coast")
    choose("Skip")
    offer("Shoreline")
    let question = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    question.name = "Automatic highlight offer"
    question.lifetime = .keepAlways
    add(question)
    choose("Turn into Cards")
    choose("Merge Consecutive Notes")
    choose("One Native Note")
    XCTAssertTrue(app.buttons["Document tab Shoreline"].waitForExistence(timeout: 10), app.debugDescription)
    let result = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    result.name = "Automatic highlight study"
    result.lifetime = .keepAlways
    add(result)
    notebookDocumentAction("Import PDF highlights", in: app)
    XCTAssertTrue(app.staticTexts["No new annotations"].waitForExistence(timeout: 6))
    app.navigationBars["PDF annotations"].buttons["Cancel"].tap()
    app.buttons["Back"].tap()
    app.buttons["library-Document"].tap()
    openShelfMenu("Actions for Coast", in: app)
    app.buttons["Import PDF Highlights…"].firstMatch.tap()
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'First comment'")).firstMatch.waitForExistence(timeout: 5))
    app.navigationBars["PDF annotations"].buttons["Cancel"].tap()
  }

  func testAutomaticHighlightImportFromOpenNotebook() { checkReaderOffer(skipScan: false) }
  func testSkipSlowPDFScanKeepsBookAndAnnotations() { checkReaderOffer(skipScan: true) }

  private func checkReaderOffer(skipScan: Bool) {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-pickAnnotatedPDF"]
    if skipScan { app.launchArguments.append("-slowPDFScan") }
    app.launch()
    XCTAssertTrue(app.buttons["book-Field notes"].waitForExistence(timeout: 12))
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    let manage = app.buttons["Manage Notebook Documents"]
    XCTAssertTrue(manage.waitForExistence(timeout: 8))
    tapVisibleCenter(manage, in: app)
    let importer = app.buttons["Import Document…"]
    XCTAssertTrue(importer.waitForExistence(timeout: 5))
    tapVisibleCenter(importer, in: app)
    if skipScan {
      let skip = app.buttons["Skip scan"]
      XCTAssertTrue(skip.waitForExistence(timeout: 10), app.debugDescription)
      XCTAssertTrue(app.frame.contains(skip.frame))
      XCTAssertGreaterThanOrEqual(skip.frame.height, 43.5)
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = "Skip pending scan"
      shot.lifetime = .keepAlways
      add(shot)
      skip.tap()
      XCTAssertTrue(skip.waitForNonExistence(timeout: 4))
      XCTAssertTrue(app.buttons["Document tab Annotated sample"].waitForExistence(timeout: 6))
      notebookDocumentAction("Import PDF highlights", in: app)
      XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Second comment'")).firstMatch.waitForExistence(timeout: 5))
      app.navigationBars["PDF annotations"].buttons["Cancel"].tap()
      return
    }
    let offer = app.alerts["Import PDF Highlights as Cards?"]
    XCTAssertTrue(offer.waitForExistence(timeout: 10), app.debugDescription)
    XCTAssertTrue(app.frame.contains(offer.frame))
    offer.buttons["Turn into Cards"].tap()
    XCTAssertTrue(offer.waitForNonExistence(timeout: 6))
    XCTAssertTrue(app.buttons["Document tab Annotated sample"].waitForExistence(timeout: 10))
    notebookDocumentAction("Import PDF highlights", in: app)
    XCTAssertTrue(app.staticTexts["No new annotations"].waitForExistence(timeout: 6))
    app.navigationBars["PDF annotations"].buttons["Cancel"].tap()
    chooseStudyMode("Outline", in: app)
    XCTAssertTrue(app.buttons["Active recall"].waitForExistence(timeout: 5))
  }

  func testMergeConsecutiveHighlightsFromShelfAndReader() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let previous = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleAnnotations", "-consecutiveHighlights"]
    let bar = app.navigationBars["PDF annotations"]
    let first = app.buttons.matching(NSPredicate(format: "label CONTAINS 'First comment'")).firstMatch
    let second = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Second comment'")).firstMatch
    func choose(_ name: String, shot: String? = nil) {
      let alert = app.alerts.firstMatch
      let button = alert.buttons[name]
      XCTAssertTrue(button.waitForExistence(timeout: 6), app.debugDescription)
      XCTAssertTrue(app.frame.contains(alert.frame))
      XCTAssertTrue(app.frame.contains(button.frame))
      if let shot {
        let frame = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        frame.name = shot
        frame.lifetime = .keepAlways
        add(frame)
      }
      button.tap()
    }
    for mode in ["One Native Note", "Several Highlighted Areas", "Keep Separate Cards"] {
      app.launch()
      let cover = app.buttons["book-Annotated sample"]
      XCTAssertTrue(cover.waitForExistence(timeout: 12))
      if mode == "Several Highlighted Areas" {
        cover.tap()
        notebookDocumentAction("Import PDF highlights", in: app)
      } else {
        openShelfMenu("Actions for Annotated sample", in: app)
        app.buttons["Import PDF Highlights…"].firstMatch.tap()
      }
      XCTAssertTrue(second.waitForExistence(timeout: 6))
      if mode == "One Native Note" {
        bar.buttons["Import"].tap()
        choose("Cancel", shot: "Merge consecutive")
        XCTAssertEqual(second.value as? String, "Selected")
        bar.buttons["Import"].tap()
        choose("Merge Consecutive Notes")
        choose("Cancel", shot: "One native note")
        XCTAssertEqual(first.value as? String, "Selected")
      }
      bar.buttons["Import"].tap()
      if mode != "Keep Separate Cards" { choose("Merge Consecutive Notes") }
      choose(mode)
      XCTAssertTrue(bar.waitForNonExistence(timeout: 8))
      XCTAssertTrue(app.buttons["Document tab Annotated sample"].waitForExistence(timeout: 10))
      notebookDocumentAction("Import PDF highlights", in: app)
      XCTAssertTrue(app.staticTexts["No new annotations"].waitForExistence(timeout: 6))
      bar.buttons["Cancel"].tap()
      app.terminate()
    }
  }

  func testShelfHighlightImportFromMenuAndCover() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let previous = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleAnnotations"]
    app.launch()
    let cover = app.buttons["book-Annotated sample"]
    let preview = app.navigationBars["PDF annotations"]
    let first = app.buttons.matching(NSPredicate(format: "label CONTAINS 'First comment'")).firstMatch
    let second = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Second comment'")).firstMatch
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func scan(context: Bool, shot: String? = nil) {
      XCTAssertTrue(cover.waitForExistence(timeout: 12))
      if context { cover.press(forDuration: 1.0) }
      else { openShelfMenu("Actions for Annotated sample", in: app) }
      let action = app.buttons["Import PDF Highlights…"].firstMatch
      XCTAssertTrue(action.waitForExistence(timeout: 6), app.debugDescription)
      XCTAssertTrue(app.frame.insetBy(dx: -1, dy: -1).contains(action.frame))
      if let shot {
        let earlier = app.buttons[context ? "Open" : "Rename…"].firstMatch
        XCTAssertLessThan(earlier.frame.midY, action.frame.minY)
        capture(shot)
      }
      action.tap()
      XCTAssertTrue(preview.waitForExistence(timeout: 6))
    }
    func finish() {
      preview.buttons["Import"].tap()
      let tab = app.buttons["Document tab Annotated sample"]
      XCTAssertTrue(tab.waitForExistence(timeout: 10), app.debugDescription)
      XCTAssertTrue(tab.isSelected)
      XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 6))
      app.buttons["Back"].tap()
    }
    scan(context: false, shot: "Shelf highlight menu")
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    XCTAssertTrue(first.exists)
    capture("Shelf highlight preview")
    preview.buttons["Cancel"].tap()
    scan(context: true, shot: "Cover highlight menu")
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    XCTAssertTrue(first.exists)
    second.tap()
    XCTAssertEqual(second.value as? String, "Not selected")
    finish()
    scan(context: false)
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    XCTAssertFalse(first.exists)
    finish()
    scan(context: false)
    XCTAssertTrue(app.staticTexts["No new annotations"].waitForExistence(timeout: 5))
    XCTAssertFalse(preview.buttons["Import"].isEnabled)
    preview.buttons["Cancel"].tap()
    XCTAssertTrue(cover.waitForExistence(timeout: 5))
  }

  func testShelfOmitsHighlightImportForMedia() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMedia"]
    app.launch()
    XCTAssertTrue(app.buttons["book-Field recording"].waitForExistence(timeout: 12))
    openShelfMenu("Actions for Field recording", in: app)
    XCTAssertTrue(app.buttons["Rename…"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Import PDF Highlights…"].exists)
  }

  func testMergedHighlightsAcrossDrawingVersions() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleAnnotations", "-consecutiveHighlights", "-roundedReplacement"]
    app.launch()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame))
      if label == "Document Options" { tapVisibleCenter(button, in: app) }
      else { button.tap() }
    }
    let bar = app.navigationBars["PDF annotations"]
    func verify(_ stage: String) {
      XCTAssertTrue(app.buttons["Document tab Annotated sample"].waitForExistence(timeout: 10))
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = "Imported highlight " + stage
      shot.lifetime = .keepAlways
      add(shot)
      notebookDocumentAction("Import PDF highlights", in: app)
      XCTAssertTrue(app.staticTexts["No new annotations"].waitForExistence(timeout: 6), app.debugDescription)
      bar.buttons["Cancel"].tap()
      XCTAssertTrue(bar.waitForNonExistence(timeout: 5))
    }
    openShelfMenu("Actions for Annotated sample", in: app)
    tap("Import PDF Highlights…")
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Second comment'")).firstMatch
      .waitForExistence(timeout: 6))
    bar.buttons["Import"].tap()
    tap("Merge Consecutive Notes")
    tap("One Native Note")
    XCTAssertTrue(bar.waitForNonExistence(timeout: 8))
    verify("before drawing")
    tap("Pen and marker")
    let canvas = app.otherElements["Drawing surface"].firstMatch
    XCTAssertTrue(canvas.waitForExistence(timeout: 8))
    let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.56))
    start.press(forDuration: 0.1, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.62)))
    tap("Save")
    tap("Save version")
    XCTAssertTrue(canvas.waitForNonExistence(timeout: 10))
    verify("with ink")
    notebookDocumentAction("Replace PDF or restore version", in: app)
    tap("Preview annotated sample")
    tap("Use this PDF")
    XCTAssertTrue(app.navigationBars["PDF versions"].waitForNonExistence(timeout: 8))
    verify("replacement")
    for (action, stage) in [("Restore Previous PDF", "restored"), ("Redo PDF Replacement", "redone")] {
      tap("Document Options")
      tap(action)
      tap("Use this PDF")
      XCTAssertTrue(app.navigationBars["PDF versions"].waitForNonExistence(timeout: 8))
      verify(stage)
    }
  }

  func testSelectivePDFImport() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleAnnotations"]
    app.launch()
    openStudy(app)
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), name + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame))
      button.tap()
    }
    let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Annotated sample'"))
      .firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 12), app.debugDescription)
    book.tap()
    func preview() {
      notebookDocumentAction("Import PDF highlights", in: app)
      XCTAssertTrue(app.navigationBars["PDF annotations"].waitForExistence(timeout: 5))
    }
    preview()
    tap("Cancel")
    preview()
    tap("Deselect all")
    XCTAssertFalse(app.navigationBars["PDF annotations"].buttons["Import"].isEnabled)
    let first = app.buttons.matching(NSPredicate(format: "label CONTAINS 'First comment'"))
      .firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 5), app.debugDescription)
    first.tap()
    XCTAssertTrue(
      app.navigationBars["PDF annotations"].buttons["Import"].isEnabled, app.debugDescription)
    app.navigationBars["PDF annotations"].buttons["Import"].tap()
    preview()
    let second = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Second comment'"))
      .firstMatch
    XCTAssertTrue(second.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertFalse(first.exists)
    app.navigationBars["PDF annotations"].buttons["Import"].tap()
    preview()
    XCTAssertTrue(app.staticTexts["No new annotations"].waitForExistence(timeout: 5))
    tap("Cancel")
    chooseStudyMode("Outline", in: app)
    tap("Active recall")
    openSelectedEditor(app)
    XCTAssertTrue(
      app.navigationBars["Edit Card"].waitForExistence(timeout: 5), app.debugDescription)
    tap("Cancel")
    tap("Field notes")
    openSelectedEditor(app)
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 5))
  }
}

extension MobileTests {
  func testCardLinks() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    openStudy(app)
    func tap(_ title: String) {
      let button = app.buttons[title].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), title + app.debugDescription)
      if !button.isHittable { app.swipeUp() }
      XCTAssertTrue(app.frame.contains(button.frame), title)
      button.tap()
    }
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'"))
      .firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12))
    notebook.tap()
    func create(_ name: String) {
      openNotebookActions(app)
      tap("New card")
      let title = app.textViews["Title"]
      title.tap()
      title.typeText(name)
    }
    create("Evidence supports the main idea")
    tap("Save")
    create("Our conclusion follows from evidence")
    tapCardEditorButton("Card links", in: app)
    tap("Add link")
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("Evid")
    tapPresentedCard("Evidence supports the main idea", in: app)
    let label = app.textFields["Link label"]
    XCTAssertTrue(label.waitForExistence(timeout: 5), app.debugDescription)
    label.tap()
    label.typeText(" evidence")
    // The insertion point depends on the field width. Compare the saved
    // value with the actual edit after the editor trims outer whitespace.
    let edited = (label.value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(edited?.contains("evidence") == true)
    tap("Both ways")
    tap("Save and open card")
    XCTAssertTrue(
      app.navigationBars["Edit Card"].waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertEqual(app.textViews["Title"].value as? String, "Evidence supports the main idea")
    tapCardEditorButton("Card links", in: app)
    XCTAssertEqual(label.value as? String, edited)
    tap("Remove link")
    XCTAssertTrue(app.staticTexts["No linked cards"].exists)
    tap("Done")
    tap("Cancel")
    chooseStudyMode("Outline", in: app)
    tap("Our conclusion follows from evidence")
    openSelectedEditor(app)
    tapCardEditorButton("Card links", in: app)
    XCTAssertEqual(label.value as? String, edited)
    tap("Remove link")
    tap("Done")
    tap("Save")
    tap("Evidence supports the main idea")
    openSelectedEditor(app)
    tapCardEditorButton("Card links", in: app)
    XCTAssertTrue(app.staticTexts["No linked cards"].waitForExistence(timeout: 5))
  }
}


extension MobileTests {
  func testMindMapSearchPanelsFollowTheSplit() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText", "-stackNotebookPanes", "NO",
                           "-documentRight", "YES", "-freeformMap", "NO"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(grip.waitForExistence(timeout: 6))
    grip.doubleTap()
    let originalWidth = grip.frame.midX
    let query = app.textFields["map.find.query"]
    let count = app.staticTexts["map.find.count"]
    let list = app.buttons["Matching Notes List"].firstMatch
    let results = app.descendants(matching: .any)["map.find.results"].firstMatch
    let scope = app.buttons["Search Scope"].firstMatch
    let choices = app.descendants(matching: .any)["map.find.scope"].firstMatch
    let close = app.buttons["Close Search"].firstMatch
    let bar = app.descendants(matching: .any)["map.find.bar"].firstMatch
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func checkBar(rows: Int) {
      XCTAssertTrue(bar.waitForExistence(timeout: 4))
      XCTAssertEqual(bar.frame.height, CGFloat(rows) * 44, accuracy: 1)
      XCTAssertEqual(query.value as? String, "review")
      XCTAssertEqual(count.label, "1 of 3")
      let buttons = [scope, app.buttons["Previous Match"], app.buttons["Next Match"], list, close]
      for item in buttons {
        XCTAssertGreaterThanOrEqual(item.frame.width, 43.9)
        XCTAssertGreaterThanOrEqual(item.frame.height, 43.9)
        XCTAssertTrue(bar.frame.insetBy(dx: -1, dy: -1).contains(item.frame))
      }
      XCTAssertEqual(list.frame.midY - scope.frame.midY, rows == 1 ? 0 : 44, accuracy: 1)
      XCTAssertLessThanOrEqual(query.frame.maxX, scope.frame.minX + 1)
    }
    func checkPanel(_ panel: XCUIElement, button: XCUIElement, width: CGFloat) {
      XCTAssertTrue(panel.waitForExistence(timeout: 5))
      let frame = panel.frame
      let left = app.buttons["Back"].firstMatch.frame.minX - 6
      let right = app.buttons["Notebook Settings"].firstMatch.frame.maxX + 6
      XCTAssertTrue(app.frame.contains(frame))
      XCTAssertGreaterThanOrEqual(frame.minX, left + 10)
      XCTAssertLessThanOrEqual(frame.maxX, right - 10)
      XCTAssertEqual(frame.width, min(right - left - 24, width), accuracy: 2)
      XCTAssertGreaterThanOrEqual(frame.minY, button.frame.maxY)
      XCTAssertTrue((frame.minX...frame.maxX).contains(button.frame.midX))
    }
    func checkActions(_ name: String) {
      let layer = app.buttons["Mind maps"].firstMatch
      let edit = app.buttons["Edit selected card"].firstMatch
      let comment = app.buttons["Card row Add Comment"].firstMatch
      let canvas = app.scrollViews["Mind map canvas"].firstMatch
      XCTAssertTrue(edit.waitForExistence(timeout: 4))
      capture(name)
      for item in [layer, edit] {
        XCTAssertTrue(item.isHittable, item.label)
        XCTAssertTrue(canvas.frame.insetBy(dx: -1, dy: -1).contains(item.frame), item.label)
      }
      XCTAssertTrue(comment.isHittable)
      XCTAssertLessThanOrEqual(layer.frame.maxY, edit.frame.minY)
      XCTAssertFalse(edit.frame.intersects(comment.frame))
      XCTAssertLessThanOrEqual(edit.frame.maxY, app.buttons["Review branch"].firstMatch.frame.minY)
      let zoom = app.buttons["Zoom in"].firstMatch.frame
      // Six 28 pt targets fit in the 192 pt strip from 87.5% up.
      let percentage = app.buttons["Map zoom percentage"].firstMatch.label
      guard let scale = Int(percentage.filter(\.isNumber)) else { return XCTFail(percentage) }
      if scale < 88 {
        XCTAssertEqual(comment.frame.minY, canvas.frame.maxY, accuracy: 1)
        XCTAssertGreaterThanOrEqual(comment.frame.minY, zoom.maxY)
        XCTAssertEqual(comment.frame.width, 44, accuracy: 1)
        XCTAssertTrue(app.frame.contains(comment.frame))
        XCTAssertLessThanOrEqual(comment.frame.maxX, grip.frame.midX)
      } else {
        XCTAssertTrue(canvas.frame.insetBy(dx: -1, dy: -1).contains(comment.frame))
        XCTAssertLessThanOrEqual(comment.frame.maxY, zoom.minY + 1)
      }
    }
    app.buttons["Search MindMap"].tap()
    XCTAssertTrue(query.waitForExistence(timeout: 5))
    query.tap()
    query.typeText("review")
    XCTAssertTrue(list.waitForExistence(timeout: 5))
    checkBar(rows: 1)
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    if canvas.frame.height < 150 {
      XCTAssertFalse(app.buttons["Mind maps"].exists)
      XCTAssertFalse(app.buttons["Card row Add Comment"].exists)
      XCTAssertFalse(app.buttons["Zoom in"].exists)
      XCTAssertTrue(app.buttons["Review branch"].firstMatch.isHittable)
      capture("Search keyboard preview")
    }
    tapVisibleCenter(list, in: app)
    checkPanel(results, button: list, width: 320)
    capture("Search matching cards")
    let labels = results.buttons.allElementsBoundByIndex.map(\.label).joined(separator: " ")
    XCTAssertTrue(labels.contains("Continue study"))
    XCTAssertFalse(labels.contains("://note/"))
    let first = results.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'map.result.'")).firstMatch
    XCTAssertTrue(first.isSelected)
    XCTAssertGreaterThanOrEqual(first.frame.height, 43.9)
    tapVisibleCenter(first, in: app)
    XCTAssertTrue(results.waitForNonExistence(timeout: 4))
    checkActions("Search selected card")
    let center = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    center.press(forDuration: 0.18, thenDragTo: center.withOffset(CGVector(dx: -240, dy: 0)))
    XCTAssertLessThan(grip.frame.midX, originalWidth - 20)
    checkBar(rows: 2)
    checkActions("Narrow selected card")
    tapVisibleCenter(list, in: app)
    checkPanel(results, button: list, width: 320)
    capture("Narrow matching cards")
    tapVisibleCenter(first, in: app)
    grip.doubleTap()
    XCTAssertEqual(grip.frame.midX, originalWidth, accuracy: 2)
    checkBar(rows: 1)
    tapVisibleCenter(scope, in: app)
    checkPanel(choices, button: scope, width: 180)
    capture("Search scope")
    tapVisibleCenter(app.buttons["Title Only"], in: app)
    XCTAssertTrue(choices.waitForNonExistence(timeout: 4))
    XCTAssertEqual(scope.value as? String, "Title")
    XCTAssertEqual(count.label, "1 of 2")
    tapVisibleCenter(app.buttons["Mind maps"].firstMatch, in: app)
    let layers = app.descendants(matching: .any)["Map layer choices"].firstMatch
    XCTAssertTrue(layers.waitForExistence(timeout: 4))
    XCTAssertTrue(app.scrollViews["Mind map canvas"].firstMatch.frame.contains(layers.frame))
    capture("Layer choices during search")
    tapVisibleCenter(app.buttons["Mind maps"].firstMatch, in: app)
    XCTAssertTrue(layers.waitForNonExistence(timeout: 4))
    XCTAssertEqual(query.value as? String, "review")
    tapVisibleCenter(app.buttons["Edit selected card"].firstMatch, in: app)
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textViews["Title"].value as? String, "Review branch")
    app.buttons["Cancel"].firstMatch.tap()
    XCTAssertEqual(count.label, "1 of 2")
    tapVisibleCenter(close, in: app)
    XCTAssertTrue(query.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Edit selected card"].firstMatch.isHittable)
  }

  func testMapSearchTypingAcrossRotation() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapSearch", "-stackNotebookPanes", "NO"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    app.buttons["Search MindMap"].firstMatch.tap()
    let bar = app.descendants(matching: .any)["map.find.bar"].firstMatch
    let field = app.textFields["map.find.query"].firstMatch
    let scope = app.buttons["Search Scope"].firstMatch
    let count = app.staticTexts["map.find.count"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.typeText("re")
    XCTAssertTrue(count.waitForExistence(timeout: 5))
    func checkMatch() {
      let card = app.buttons["Practice"].firstMatch
      let layer = app.buttons["Mind maps"].firstMatch
      let edit = app.buttons["Edit selected card"].firstMatch
      let comment = app.buttons["Card row Add Comment"].firstMatch
      let canvas = app.scrollViews["Mind map canvas"].firstMatch
      XCTAssertTrue(card.waitForExistence(timeout: 5))
      XCTAssertTrue(canvas.frame.intersects(card.frame))
      if layer.exists { XCTAssertFalse(layer.frame.intersects(card.frame), "Layer picker covers the match") }
      if edit.exists {
        XCTAssertTrue(edit.isHittable && comment.isHittable)
        XCTAssertFalse(edit.frame.intersects(comment.frame), "Toolbar covers the card row")
        XCTAssertFalse(edit.frame.intersects(card.frame), "Toolbar covers the match")
      } else {
        XCTAssertFalse(layer.exists || comment.exists)
      }
    }
    func changeScope(_ name: String, thenRotateTo orientation: UIDeviceOrientation) {
      tapVisibleCenter(scope, in: app)
      let choice = app.buttons[name].firstMatch
      XCTAssertTrue(choice.waitForExistence(timeout: 5))
      tapVisibleCenter(choice, in: app)
      XCTAssertTrue(choice.waitForNonExistence(timeout: 4))
      rotate(app, to: orientation, showing: field)
      XCTAssertEqual(count.label, "1 of 1")
      XCTAssertEqual(scope.value as? String, name == "Content Only" ? "Content" : "Title")
    }
    changeScope("Content Only", thenRotateTo: .landscapeLeft)
    field.tap()
    field.typeText("c")
    XCTAssertEqual(field.value as? String, "rec")
    rotate(app, to: .portrait, showing: field)
    field.typeText("a")
    XCTAssertEqual(field.value as? String, "reca")
    captureNotebookShelf("Map search typing after rotation")
    checkMatch()

    changeScope("Title Only", thenRotateTo: .landscapeLeft)
    let top = CGPoint(x: field.frame.midX, y: bar.frame.minY + 4)
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: top.x - app.frame.minX, dy: top.y - app.frame.minY)).tap()
    field.typeText("l")
    XCTAssertEqual(field.value as? String, "recal")
    changeScope("Content Only", thenRotateTo: .portrait)
    bar.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 20, dy: 22)).tap()
    field.typeText("l")
    XCTAssertEqual(field.value as? String, "recall")
    rotate(app, to: .landscapeLeft, showing: field)
    field.typeText("x")
    XCTAssertTrue(app.staticTexts["No matches"].waitForExistence(timeout: 5))
    field.typeText(XCUIKeyboardKey.delete.rawValue)
    XCTAssertTrue(count.waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "recall")
    captureNotebookShelf("Map search active in landscape")
    checkMatch()
    tapVisibleCenter(app.buttons["Next Match"].firstMatch, in: app)
    XCTAssertTrue(app.buttons["Edit selected card"].firstMatch.waitForExistence(timeout: 5))
    captureNotebookShelf("Map search controls restored")
    checkMatch()
    tapVisibleCenter(app.buttons["Close Search"].firstMatch, in: app)
    XCTAssertTrue(field.waitForNonExistence(timeout: 4))
    XCTAssertTrue(app.buttons["Mind maps"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Zoom in"].firstMatch.isHittable)
  }

  func testFindInMindMap() {
    continueAfterFailure = false
    // Check centering in portrait, then rotate with the search still open.
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapSearch"]
    app.launch()
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), name)
      XCTAssertTrue(app.frame.contains(button.frame), name)
      button.tap()
    }
    func count(_ value: String) {
      let label = app.staticTexts["map.find.count"]
      let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", value), object: label)
      XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 6), .completed, app.debugDescription)
    }
    tap("book-Field notes")
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: true, in: app)
    tap("Zoom in")
    XCTAssertFalse(app.buttons["Practice"].exists)
    tap("Search MindMap")
    let field = app.textFields["map.find.query"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("recall")
    count("1 of 2")
    tap("Previous Match")
    count("2 of 2")
    XCTAssertTrue(app.buttons["Practice"].firstMatch.isHittable, app.debugDescription)
    tap("Next Match")
    count("1 of 2")
    tap("Matching Notes List")
    let list = app.staticTexts["Matching Cards (2)"]
    XCTAssertTrue(list.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(list.frame))
    let result = app.buttons.matching(NSPredicate(
      format: "identifier BEGINSWITH 'map.result.' AND label CONTAINS 'Practice'")).firstMatch
    XCTAssertTrue(result.isHittable && app.frame.contains(result.frame), app.debugDescription)
    let results = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    results.name = "MindMap search results"
    results.lifetime = .keepAlways
    add(results)
    tapVisibleCenter(result, in: app)
    count("2 of 2")
    XCTAssertFalse(list.exists)
    // Repeat the fold/unfold transition with the dock moving between matches.
    for _ in 0..<2 {
      tap("Search Scope")
      tap("Title Only")
      count("1 of 1")
      XCTAssertTrue(app.buttons["Recall plan"].firstMatch.isHittable)
      XCTAssertFalse(app.buttons["Practice"].exists)
      tap("Search Scope")
      tap("Content Only")
      count("1 of 1")
      let practice = app.buttons["Practice"].firstMatch
      XCTAssertTrue(practice.isHittable, practice.debugDescription)
      let canvas = app.scrollViews["Mind map canvas"].firstMatch
      XCTAssertEqual(practice.frame.midX, canvas.frame.midX, accuracy: 3)
      let dock = app.buttons["Card row Add Comment"].firstMatch
      XCTAssertTrue(dock.isHittable)
      let selected = practice.frame.union(dock.frame)
      // Search centers the rendered card and action row together. Tree
      // spacing for connectors and tags is outside the visible selection.
      XCTAssertEqual(selected.midY, canvas.frame.midY, accuracy: 3)
      XCTAssertTrue(canvas.frame.contains(selected))
    }
    let centered = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    centered.name = "MindMap content match"
    centered.lifetime = .keepAlways
    add(centered)
    rotate(app, to: .landscapeLeft, showing: field)
    count("1 of 1")
    XCTAssertEqual(field.value as? String, "recall")
    field.tap()
    field.typeText("missing")
    XCTAssertTrue(app.staticTexts["No matches"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Edit selected card"].exists)
    tap("Close Search")
    XCTAssertFalse(field.exists)
    XCTAssertFalse(app.buttons["Practice"].exists)
    tap("Search MindMap")
    XCTAssertFalse(app.staticTexts["map.find.count"].exists)
    tap("Close Search")
  }

  func testMapPointerPan() throws {
    continueAfterFailure = false
    try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "XCTest supports pointer events on iPad.")
    #if !targetEnvironment(simulator) && compiler(<6.1)
    if #available(iOS 26, *) {
      try XCTSkipIf(GCMouse.mice().isEmpty, "The Xcode 16.1 runner cannot scroll a native UIKit view on this iPad without a pointer.")
    }
    #endif
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleOverview"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    if app.buttons["Collapse document"].isHittable { app.buttons["Collapse document"].tap() }
    let percentage = app.buttons["Map zoom percentage"]
    percentage.tap()
    XCTAssertEqual(percentage.label, "100%", "After reset")
    setMapLayout(freeform: true, in: app)
    XCTAssertEqual(percentage.label, "100%", "After changing layout")
    let overview = app.descendants(matching: .any).matching(identifier: "Map overview").element
    overview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    let card = app.buttons["Middle"]
    XCTAssertTrue(card.isHittable)
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let pointer = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.35))
    // Move the pointer onto blank paper after the touch-based menu and overview taps.
    pointer.hover()
    let before = card.frame
    XCTAssertEqual(before.width, 220, accuracy: 2)
    XCTAssertEqual(percentage.label, "100%", "Before pointer scrolling")
    pointer.scroll(byDeltaX: 0, deltaY: 80)
    let moved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      abs(card.frame.midY - before.midY) > 4
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 4), .completed,
                   "Before: \(before), after: \(card.frame)")
    XCTAssertEqual(percentage.label, "100%")
  }

  func testMapActualSizeSurvivesPaneCollapse() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleOverview", "-freeformMap", "YES",
                           "-stackNotebookPanes", "NO", "-notebookWidthFraction", "0.5", "-documentRight", "YES"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    let divider = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(divider.waitForExistence(timeout: 5))
    let percent = app.buttons["Map zoom percentage"]
    XCTAssertEqual(percent.label, "60%")
    // Reset immediately, while the expanded map is still being laid out.
    app.buttons["Collapse document"].tap()
    percent.tap()
    XCTAssertTrue(divider.waitForNonExistence(timeout: 5))
    let overview = app.descendants(matching: .any)["Map overview"].firstMatch
    XCTAssertTrue(overview.waitForExistence(timeout: 5))
    overview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    let card = app.buttons["Middle"]
    XCTAssertTrue(card.isHittable)
    XCTAssertEqual(percent.label, "100%")
    XCTAssertEqual(card.frame.width, 220, accuracy: 2)
    captureNotebookShelf("Actual size after expanding the map")
    openNotebookActions(app)
    app.buttons["Show document"].tap()
    XCTAssertTrue(divider.waitForExistence(timeout: 5))
    XCTAssertEqual(percent.label, "100%")
    tapVisibleCenter(app.buttons["Fit map"], in: app)
    XCTAssertNotEqual(percent.label, "100%")
  }

  func testOpeningMindMapClearsLandscapeControls() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText", "-stackNotebookPanes", "NO",
                           "-notebookWidthFraction", "0.5", "-documentRight", "YES", "-freeformMap", "NO"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    let first = app.buttons["Review branch"].firstMatch
    let last = app.buttons["Active recall"].firstMatch
    XCTAssertTrue(last.waitForExistence(timeout: 6))
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Opening MindMap"
    shot.lifetime = .keepAlways
    add(shot)
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let overview = app.descendants(matching: .any)["Map overview"].firstMatch
    let zoom = app.buttons["Map zoom percentage"]
    let title = app.buttons["Mind maps"].firstMatch
    let controls = [app.buttons["map.mode.drag"], app.buttons["map.mode.select"], zoom,
                    app.buttons["Fit map"], app.buttons["Zoom in"], app.buttons["Zoom out"]]
    let corner = overview.exists ? overview : app.buttons["Show Overview Window"]
    for item in controls + [title, corner] { XCTAssertTrue(item.exists) }
    for card in [first, last] {
      XCTAssertTrue(card.isHittable && canvas.frame.insetBy(dx: -1, dy: -1).contains(card.frame))
      for item in controls + [title, corner] {
        XCTAssertFalse(card.frame.intersects(item.frame), "\(card.frame) behind \(item.label) \(item.frame)")
      }
    }
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertEqual(zoom.label, "150%")
      XCTAssertEqual(first.frame.width, 330, accuracy: 2)
    }
    let initial = last.frame
    let scale = zoom.label
    app.buttons["Back"].firstMatch.tap()
    app.buttons["book-Field notes"].tap()
    XCTAssertTrue(last.waitForExistence(timeout: 6))
    XCTAssertEqual(zoom.label, scale)
    XCTAssertEqual(last.frame.midX, initial.midX, accuracy: 2)
    XCTAssertEqual(last.frame.midY, initial.midY, accuracy: 2)
  }

  func testFitMapUsesVisibleCardsAndCurrentPane() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let previous = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch"]
    app.launch()
    openStudy(app)
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes,'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12))
    notebook.tap()
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(grip.waitForExistence(timeout: 6))
    if grip.identifier == "divider.stacked" {
      openNotebookActions(app)
      app.buttons["Place panes side by side"].tap()
    }
    grip.doubleTap()
    setMapLayout(freeform: false, in: app)
    // The toolbar accessibility frame can extend under the sensor housing.
    // Its actual edge buttons have six points of padding on either side.
    var pane: CGRect {
      app.buttons["Back"].firstMatch.frame.union(app.buttons["Notebook Settings"].firstMatch.frame)
        .insetBy(dx: -6, dy: 0)
    }
    let percentage = app.buttons["Map zoom percentage"]
    let parent = app.buttons["Observation"]
    let child = app.buttons["Evidence"]
    func fit(_ name: String, folded: Bool = false) {
      tapVisibleCenter(app.buttons["Fit map"], in: app)
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
      // The Mac map has two 220-point cards separated by 80 points.
      let span: CGFloat = folded ? 220 : 520
      let expected = min(1.5, max(0.6, (pane.width - 96) / span))
      XCTAssertEqual(parent.frame.width, 220 * expected, accuracy: 2, name)
      let fitted = folded ? parent.frame : parent.frame.union(child.frame)
      XCTAssertEqual(fitted.midX, pane.midX, accuracy: 2, name)
      XCTAssertEqual(fitted.width, span * expected, accuracy: 3, name)
      XCTAssertTrue(parent.isHittable)
      if !folded { XCTAssertTrue(child.isHittable) }
    }
    fit("Fit in split view")
    tapVisibleCenter(app.buttons["Collapse document"], in: app)
    XCTAssertTrue(grip.waitForNonExistence(timeout: 4))
    fit("Fit in full map")
    tapVisibleCenter(app.buttons["Collapse"], in: app)
    XCTAssertFalse(child.exists)
    fit("Fit folded branch", folded: true)
    tapVisibleCenter(percentage, in: app)
    XCTAssertEqual(percentage.label, "100%")
    XCTAssertEqual(parent.frame.midX, pane.midX, accuracy: 2)
  }

  func testNotebookViewShortcuts() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    let document = app.buttons["Document Options"].firstMatch
    let study = app.buttons["Notebook Settings"].firstMatch
    let toggle = app.buttons["Toggle Outline"].firstMatch
    let filter = app.textFields["Search notes or #tag"].firstMatch
    func capture(_ label: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = label
      shot.lifetime = .keepAlways
      add(shot)
    }
    let initial = pad ? document : app.otherElements["document.reading"].firstMatch
    XCTAssertTrue(initial.waitForExistence(timeout: 8))
    app.typeKey(.command, modifierFlags: [])
    app.typeKey("1", modifierFlags: .command)
    XCTAssertTrue(study.waitForNonExistence(timeout: 5))
    revealDocumentControlsIfNeeded(app)
    XCTAssertTrue(app.buttons["Restore study pane"].waitForExistence(timeout: 5))
    notebookDocumentAction("Next page", in: app)
    let second = pdfTab(at: "2 / 2", in: app)
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    app.typeKey("4", modifierFlags: .command)
    XCTAssertTrue(study.waitForExistence(timeout: 5))
    XCTAssertTrue(document.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Search MindMap"].exists)
    app.typeKey("2", modifierFlags: .command)
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    XCTAssertTrue(study.exists && document.exists)
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(grip.waitForExistence(timeout: 5))
    capture("Keyboard split view")
    app.typeKey("3", modifierFlags: .command)
    if pad {
      XCTAssertTrue(filter.waitForExistence(timeout: 5))
      XCTAssertTrue(second.exists && study.exists)
      XCTAssertTrue(app.frame.contains(filter.frame))
      capture("Keyboard three view")
    } else {
      XCTAssertTrue(document.waitForNonExistence(timeout: 5))
      XCTAssertTrue(study.exists && !filter.exists)
    }
    app.typeKey("o", modifierFlags: [.command, .option])
    if pad {
      XCTAssertTrue(filter.waitForNonExistence(timeout: 5))
      XCTAssertTrue(second.exists)
    } else {
      XCTAssertTrue(filter.waitForExistence(timeout: 5))
      capture("Keyboard compact outline")
    }
    app.typeKey("o", modifierFlags: [.command, .option])
    if pad { XCTAssertTrue(filter.waitForExistence(timeout: 5)) }
    else { XCTAssertTrue(filter.waitForNonExistence(timeout: 5)) }
    XCTAssertEqual(toggle.isSelected, pad)
    app.typeKey("1", modifierFlags: .command)
    XCTAssertTrue(study.waitForNonExistence(timeout: 5))
    revealDocumentControlsIfNeeded(app)
    XCTAssertTrue(second.waitForExistence(timeout: 5))
  }

  func testNotebookZoomShortcuts() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    let percentage = app.buttons["Map zoom percentage"]
    XCTAssertTrue(percentage.waitForExistence(timeout: 6))
    percentage.tap()
    func expectZoom(_ expected: String) {
      let change = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", expected), object: percentage)
      XCTAssertEqual(XCTWaiter.wait(for: [change], timeout: 4), .completed, "Actual zoom: \(percentage.label)")
    }
    expectZoom("100%")
    // Attach the simulated hardware keyboard before sending a modified printable key.
    app.typeKey(.command, modifierFlags: [])
    func press(_ key: String, expect expected: String) {
      app.typeKey(key, modifierFlags: .command)
      expectZoom(expected)
    }
    press("-", expect: "83%")
    press("-", expect: "69%")
    press("0", expect: "100%")
    press("=", expect: "120%")
    press("0", expect: "100%")
    app.buttons["Observation"].tap()
    press("+", expect: "120%")
    press("+", expect: "144%")
    press("-", expect: "120%")
    let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    picture.name = "Map zoom 120 percent"
    picture.lifetime = .keepAlways
    add(picture)
  }

  func testTitleUndoStaysInEditor() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    app.buttons["Active recall"].firstMatch.tap()
    app.buttons["New child"].firstMatch.tap()
    let field = app.descendants(matching: .any)["Card title"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    // Attach the simulated hardware keyboard before the first shortcut.
    app.typeKey(.command, modifierFlags: [])
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(field.exists)
    // One hardware key gives the text field one unambiguous undo step.
    app.typeKey("7", modifierFlags: [])
    XCTAssertEqual(field.value as? String, "7")
    app.typeKey("l", modifierFlags: [.command, .shift])
    XCTAssertFalse(app.staticTexts["Manage Libraries"].exists)
    app.typeKey("1", modifierFlags: .command)
    XCTAssertTrue(field.exists, "Changing view must not dismiss a title draft")
    XCTAssertEqual(field.value as? String, "7")
    // iPad also exposes the keyboard's Undo button when the field has focus.
    let undo = app.buttons.matching(NSPredicate(format: "label == 'Undo' AND value == 'Undo Create Note'")).firstMatch
    XCTAssertTrue(undo.waitForExistence(timeout: 4))
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(field.exists, "Command-Z removed the card while typing")
    let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == ''"), object: field)
    XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 3), .completed)
    XCTAssertTrue(undo.exists)
    app.typeKey("z", modifierFlags: [.command, .shift])
    XCTAssertEqual(field.value as? String, "7")
    app.buttons["Save card title"].tap()
    XCTAssertTrue(field.exists)
    field.typeText(" ideas make this clearer")
    app.buttons["Save card title"].tap()
    XCTAssertTrue(app.buttons["7 ideas make this clearer"].waitForExistence(timeout: 5))
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(app.buttons["7 ideas make this clearer"].waitForNonExistence(timeout: 5))
    app.typeKey("z", modifierFlags: [.command, .shift])
    XCTAssertTrue(app.buttons["7 ideas make this clearer"].waitForExistence(timeout: 5))
  }

  func testDeleteFromCardEditor() {
    checkDeleteFromCardEditor(in: .portrait)
  }

  func testDeleteFromCardEditorInLandscape() {
    checkDeleteFromCardEditor(in: .landscapeLeft)
  }

  private func checkDeleteFromCardEditor(in orientation: UIDeviceOrientation) {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = orientation
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    let card = app.buttons["Active recall"].firstMatch
    card.tap()
    openSelectedEditor(app)
    let title = app.textViews["Title"]
    // This excerpt's visible heading comes from the highlight, not the title.
    XCTAssertEqual(title.value as? String, "")
    title.tap()
    title.typeText(" unsaved")
    XCTAssertTrue((title.value as? String)?.contains("unsaved") == true)
    tapCardEditorButton("Delete card", in: app)
    app.buttons.matching(NSPredicate(format: "label == 'Delete card'")).firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(card.waitForNonExistence(timeout: 5))
    XCTAssertEqual(app.buttons["Undo"].firstMatch.value as? String, "Undo Delete Note")
    app.typeKey(.command, modifierFlags: [])
    app.typeKey("z", modifierFlags: .command)
    XCTAssertTrue(card.waitForExistence(timeout: 5))
    openSelectedEditor(app)
    XCTAssertEqual(title.value as? String, "")
    XCTAssertEqual(app.textViews["Comments & Notes"].value as? String, "Recall the idea before checking your notes.")
    let restored = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    restored.name = "Restored editor card"
    restored.lifetime = .keepAlways
    add(restored)
    app.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForNonExistence(timeout: 5))
    app.typeKey("z", modifierFlags: [.command, .shift])
    XCTAssertTrue(card.waitForNonExistence(timeout: 5))
  }

  func testMapHardwareKeyboard() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: false, in: app)
    app.buttons["Fit map"].tap()
    let parent = app.buttons["Observation"]
    func key(_ key: XCUIKeyboardKey) { app.typeKey(key, modifierFlags: []) }
    parent.tap()
    XCTAssertTrue(app.buttons["New child"].waitForExistence(timeout: 4))
    key(.tab)
    let title = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Card title'")).firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
    title.typeText("A child created by keyboard")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Keyboard branch title"
    shot.lifetime = .keepAlways
    add(shot)
    app.buttons["Save card title"].tap()
    let created = app.buttons["A child created by keyboard"]
    XCTAssertTrue(created.waitForExistence(timeout: 5), app.debugDescription)
    // A second keyboard action must work without reselecting the new card.
    key(.tab)
    XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
    title.typeText("A grandchild created by keyboard")
    app.buttons["Save card title"].tap()
    XCTAssertTrue(app.buttons["A grandchild created by keyboard"].waitForExistence(timeout: 5))
    key(.space)
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 5))
    let modalTitle = app.textViews["Title"]
    XCTAssertEqual(modalTitle.value as? String, "A grandchild created by keyboard")
    modalTitle.tap()
    modalTitle.typeText(" edited")
    let edited = modalTitle.value as? String
    XCTAssertTrue(edited?.contains(" edited") == true)
    XCTAssertEqual(edited?.replacingOccurrences(of: " edited", with: ""), "A grandchild created by keyboard")
    app.buttons["Cancel"].tap()
  }

  func testMindMapBranchAppearance() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch"]
    app.launch()
    func capture(_ name: String) {
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: false, in: app)
    app.buttons["Fit map"].tap()
    let parent = app.buttons["Observation"], child = app.buttons["Evidence"]
    XCTAssertTrue(parent.isHittable && child.isHittable)
    XCTAssertGreaterThan(child.frame.minX, parent.frame.maxX)
    capture("Expanded hierarchy")
    app.buttons["Zoom out"].tap()
    let collapse = app.buttons["Collapse"]
    let branchOffset = collapse.frame.midY - parent.frame.midY
    collapse.tap()
    XCTAssertFalse(child.exists)
    let expand = app.buttons["Expand"]
    XCTAssertTrue(expand.isHittable)
    // The branch attaches to the layout frame, which includes the card's
    // bottom clearance. Keep the same attachment point through the fold.
    XCTAssertEqual(expand.frame.midY - parent.frame.midY, branchOffset, accuracy: 1)
    capture("Folded hierarchy")
    expand.tap()
    XCTAssertTrue(child.waitForExistence(timeout: 4))
  }

  func testDirectedMapReferences() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapArrows"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: false, in: app)
    app.buttons["Fit map"].tap()
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let a = app.buttons["Observation"], b = app.buttons["Evidence"]
    XCTAssertTrue(canvas.frame.contains(a.frame) && canvas.frame.contains(b.frame))
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    capture("Map reference arrows")
    app.buttons["Zoom out"].tap()
    XCTAssertTrue(a.isHittable && b.isHittable)
    setMapLayout(freeform: true, in: app)
    app.buttons["Fit map"].tap()
    startMovingCards(in: app)
    let handle = app.descendants(matching: .any)["Move Evidence"].firstMatch
    let point = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    point.press(forDuration: 0.3, thenDragTo: point.withOffset(CGVector(dx: 50, dy: 44)))
    XCTAssertTrue(app.buttons["Reset position"].waitForExistence(timeout: 5))
    app.buttons["Done"].tap()
    app.buttons["Fit map"].tap()
    XCTAssertTrue(canvas.frame.contains(a.frame) && canvas.frame.contains(b.frame))
    XCTAssertGreaterThan(b.frame.midX - a.frame.midX, 15)
    capture("Map reference arrows after moving")
  }

  func testSavedMapViewport() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleOverview"]
    app.launch()
    let book = app.buttons["book-Field notes"]
    func openMap() {
      XCTAssertTrue(book.waitForExistence(timeout: 6))
      book.tap()
      chooseStudyMode("Map", in: app)
    }
    openMap()
    setMapLayout(freeform: true, in: app)
    let percent = app.buttons["Map zoom percentage"]
    percent.tap()
    app.buttons["Zoom in"].tap()
    let overview = app.descendants(matching: .any).matching(identifier: "Map overview").element
    overview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    let middle = app.buttons["Middle"]
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let point = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
    point.press(forDuration: 0.1, thenDragTo: point.withOffset(CGVector(dx: 35, dy: 49)),
                withVelocity: .slow, thenHoldForDuration: 0.3)
    func offset() -> CGPoint {
      CGPoint(x: middle.frame.midX - canvas.frame.minX, y: middle.frame.midY - canvas.frame.minY)
    }
    XCTAssertTrue(middle.isHittable)
    let before = offset()
    XCTAssertEqual(percent.label, "120%")
    app.buttons["Back"].firstMatch.tap()
    openMap()
    XCTAssertEqual(percent.label, "120%")
    XCTAssertTrue(middle.isHittable)
    XCTAssertEqual(offset().x, before.x, accuracy: 3)
    XCTAssertEqual(offset().y, before.y, accuracy: 3)
    let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    picture.name = "Restored MindMap viewport"
    picture.lifetime = .keepAlways
    add(picture)
  }

  func testSwapPreservesBlankMapViewport() throws {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleOverview"]
    app.launch()
    let book = app.buttons["book-Field notes"].firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 10))
    book.tap()
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: true, in: app)
    let divider = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(divider.waitForExistence(timeout: 5))
    if divider.identifier == "divider.stacked" {
      notebookSetting("Place panes side by side", in: app)
    }
    divider.doubleTap()
    let overview = app.descendants(matching: .any)["Map overview"].firstMatch
    XCTAssertTrue(overview.waitForExistence(timeout: 5))
    let zoom = app.buttons["Map zoom percentage"]
    tapVisibleCenter(zoom, in: app)
    tapVisibleCenter(app.buttons["Zoom in"], in: app)
    XCTAssertEqual(zoom.label, "120%")
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func center() throws -> [Int] {
      let value = try XCTUnwrap(overview.value as? String)
      let numbers = value.components(separatedBy: ", ").compactMap { Int($0.filter(\.isNumber)) }
      XCTAssertEqual(numbers.count, 2)
      return numbers
    }
    // The cards are 1,200 points apart. This point is deliberately between them.
    overview.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.26)).tap()
    let originalCenter = try center()
    capture("Blank paper before swap")
    for name in ["Blank paper after swap", "Blank paper after return"] {
      let wasLeft = canvas.frame.midX < divider.frame.midX
      openNotebookActions(app)
      app.buttons["Swap panes"].firstMatch.tap()
      let moved = NSPredicate { _, _ in (canvas.frame.midX < divider.frame.midX) != wasLeft }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: moved, object: app)], timeout: 5),
                     .completed)
      capture(name)
      XCTAssertEqual(zoom.label, "120%")
      for (before, after) in zip(originalCenter, try center()) {
        XCTAssertEqual(before, after, accuracy: 2)
      }
    }
    overview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(app.buttons["Middle"].isHittable)
  }

  func testResizeKeepsPannedMapInPlace() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let previous = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleOverview"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    notebookSetting("Split View (2-View)", in: app)
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(grip.waitForExistence(timeout: 5), app.debugDescription)
    grip.doubleTap()
    setMapLayout(freeform: true, in: app)
    let percent = app.buttons["Map zoom percentage"]
    tapVisibleCenter(percent, in: app)
    tapVisibleCenter(app.buttons["Zoom in"], in: app)
    let overview = app.descendants(matching: .any).matching(identifier: "Map overview").element
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let middle = app.buttons["Middle"]
    overview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    let paper = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
    paper.press(forDuration: 0.1, thenDragTo: paper.withOffset(CGVector(dx: -24, dy: -35)),
                withVelocity: .slow, thenHoldForDuration: 0.3)
    let back = app.buttons["Back"].firstMatch
    func offset() -> CGPoint {
      // In landscape the scroll accessibility frame extends under the sensor
      // housing. Back stays inset from the actual leading edge of the map.
      CGPoint(x: middle.frame.midX - back.frame.minX, y: middle.frame.midY - canvas.frame.minY)
    }
    XCTAssertTrue(middle.isHittable)
    let before = offset()
    func check(_ action: String) {
      let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        let actual = offset()
        return abs(actual.x - before.x) <= 3 && abs(actual.y - before.y) <= 3
      }, object: nil)
      let outcome = XCTWaiter.wait(for: [settled], timeout: 4)
      if outcome != .completed {
        let snapshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        snapshot.name = action
        snapshot.lifetime = .keepAlways
        add(snapshot)
      }
      XCTAssertEqual(outcome, .completed,
                     "\(action): expected \(before), measured \(offset()); canvas \(canvas.frame), card \(middle.frame), settings \(app.buttons["Notebook Settings"].frame)")
      XCTAssertEqual(percent.label, "120%", action)
    }
    let start = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let formerSize = canvas.frame.size
    start.press(forDuration: 0.15, thenDragTo: start.withOffset(CGVector(dx: pad ? 65 : 0, dy: pad ? 0 : 55)))
    XCTAssertGreaterThan(abs(canvas.frame.width - formerSize.width) + abs(canvas.frame.height - formerSize.height), 35)
    check("Resized split")
    device.orientation = pad ? .portrait : .landscapeLeft
    check("Rotated")
    device.orientation = pad ? .landscapeLeft : .portrait
    check("Rotated back")
    let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    picture.name = "MindMap after resizing and rotating"
    picture.lifetime = .keepAlways
    add(picture)
  }

  func testLandscapeOverviewKeepsMapCenterClear() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleOverview"]
    app.launch()
    openStudy(app)
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes,'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12))
    notebook.tap()
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(grip.waitForExistence(timeout: 6))
    if grip.identifier == "divider.stacked" {
      openNotebookActions(app)
      app.buttons["Place panes side by side"].tap()
    }
    grip.doubleTap()
    setMapLayout(freeform: true, in: app)
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let overview = app.descendants(matching: .any)["Map overview"].firstMatch
    let show = app.buttons["Show Overview Window"]
    let zoom = app.buttons["Zoom out"]
    let mode = app.buttons["map.mode.select"]
    let middle = app.buttons["Middle"]
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func checkControls(_ control: XCUIElement) {
      let frame = control.frame
      XCTAssertTrue(canvas.frame.insetBy(dx: -1, dy: -1).contains(frame))
      for (button, width) in [(mode, 44.0), (app.buttons["map.mode.drag"], 44), (zoom, 28),
                              (app.buttons["Map zoom percentage"], 36), (app.buttons["Zoom in"], 28),
                              (app.buttons["Fit map"], 28)] {
        XCTAssertTrue(button.isHittable && app.frame.contains(button.frame))
        XCTAssertFalse(button.frame.intersects(frame), button.label)
        XCTAssertEqual(button.frame.width, width, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(button.frame.height, 43.5)
      }
    }
    func centerCard(_ name: String) {
      XCTAssertTrue(overview.waitForExistence(timeout: 5))
      XCTAssertEqual(overview.frame.width, 150, accuracy: 1)
      XCTAssertEqual(overview.frame.height, 100, accuracy: 1)
      overview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
      capture(name)
      XCTAssertTrue(middle.isHittable)
      XCTAssertFalse(overview.frame.intersects(middle.frame), "Overview \(overview.frame), card \(middle.frame)")
      checkControls(overview)
    }
    centerCard("Landscape split overview")
    let handle = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let direction: CGFloat = canvas.frame.midX < grip.frame.midX ? -1 : 1
    handle.press(forDuration: 0.2, thenDragTo: handle.withOffset(
      CGVector(dx: direction * (app.frame.width / 2 - 280), dy: 0)))
    capture("Minimum width overview")
    if show.exists {
      checkControls(show)
      tapVisibleCenter(show, in: app)
      XCTAssertTrue(overview.waitForExistence(timeout: 5))
      checkControls(overview)
    } else {
      centerCard("Narrow split overview")
    }
    grip.doubleTap()
    tapVisibleCenter(app.buttons["Collapse document"], in: app)
    XCTAssertTrue(grip.waitForNonExistence(timeout: 5))
    centerCard("Full width overview")
    XCTAssertEqual(zoom.frame.midY - mode.frame.midY, 5, accuracy: 1)
    // The landscape scroll view extends under the sensor housing. The
    // Back icon is centered 23 points from the usable study pane edge.
    let leading = app.buttons["Back"].firstMatch.frame.midX - 23
    XCTAssertEqual(zoom.frame.minX - leading, 62, accuracy: 1)
    XCTAssertEqual(mode.frame.midX - leading, 34, accuracy: 1)
    XCTAssertEqual(canvas.frame.maxY - mode.frame.midY, 38, accuracy: 1)
    XCTAssertEqual(mode.frame.midY - app.buttons["map.mode.drag"].frame.midY, 44, accuracy: 1)
    tapVisibleCenter(app.buttons["Hide Overview Window"], in: app)
    XCTAssertTrue(show.waitForExistence(timeout: 4))
    checkControls(show)
    tapVisibleCenter(show, in: app)
    XCTAssertTrue(overview.waitForExistence(timeout: 4))
  }

  func testMapScrollbars() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let previous = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleOverview"]
    app.launch()
    let book = app.buttons["book-Field notes"].firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 10))
    book.tap()
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: true, in: app)
    let divider = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(divider.waitForExistence(timeout: 4))
    if divider.identifier == "divider.stacked" {
      openNotebookActions(app)
      app.buttons["Place panes side by side"].tap()
    }
    divider.doubleTap()
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let overview = app.descendants(matching: .any)["Map overview"].firstMatch
    let vertical = app.descendants(matching: .any)["Vertical map scrollbar"].firstMatch
    let horizontal = app.descendants(matching: .any)["Horizontal map scrollbar"].firstMatch
    let middle = app.buttons["Middle"].firstMatch
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func center() {
      overview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
      XCTAssertTrue(middle.isHittable)
    }
    func checkBars() {
      for bar in [horizontal, vertical] {
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        XCTAssertTrue(canvas.frame.insetBy(dx: -1, dy: -1).contains(bar.frame), bar.debugDescription)
        XCTAssertTrue(app.frame.contains(bar.frame))
        XCTAssertGreaterThanOrEqual(min(bar.frame.width, bar.frame.height), 44)
      }
      XCTAssertFalse(vertical.frame.intersects(overview.frame))
    }
    func checkDrags() {
      let before = middle.frame
      func drag(_ bar: XCUIElement, _ dx: CGFloat, _ dy: CGFloat) {
        // Touch the six-point painted track, including beside the pane divider.
        let edge: CGFloat = 1 - 10.0 / 44
        let start = bar.coordinate(withNormalizedOffset: CGVector(dx: dx == 0 ? edge : 0.5, dy: dy == 0 ? edge : 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
      }
      drag(horizontal, 22, 0)
      XCTAssertLessThan(middle.frame.midX, before.midX - 30)
      XCTAssertEqual(middle.frame.midY, before.midY, accuracy: 2)
      center()
      drag(vertical, 0, 18)
      XCTAssertLessThan(middle.frame.midY, before.midY - 25)
      XCTAssertEqual(middle.frame.midX, before.midX, accuracy: 2)
    }
    center()
    checkBars()
    capture("Scrollbars split")
    XCTAssertFalse(vertical.frame.intersects(divider.frame))
    // The canvas accessibility frame extends under the phone's sensor
    // housing. The last toolbar icon sits 23 points from the usable edge.
    let trailing = app.buttons["Notebook Settings"].firstMatch.frame.midX + 23
    XCTAssertEqual(vertical.frame.maxX, trailing, accuracy: 2)
    if canvas.frame.midX < divider.frame.midX {
      XCTAssertLessThanOrEqual(vertical.frame.maxY, divider.frame.minY)
    }
    checkDrags()
    if app.frame.height >= 600 {
      func layout(_ name: String) {
        openNotebookActions(app)
        let choice = app.buttons[name].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 4))
        choice.tap()
      }
      layout("Stack panes")
      if canvas.frame.midY > divider.frame.midY { layout("Swap panes") }
      let above = NSPredicate { _, _ in canvas.frame.midY < divider.frame.midY }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: above, object: app)], timeout: 5),
                     .completed, app.debugDescription)
      center()
      checkBars()
      XCTAssertFalse(horizontal.frame.intersects(divider.frame))
      XCTAssertFalse(horizontal.frame.intersects(app.buttons["Zoom in"].frame))
      capture("Scrollbars stacked")
      checkDrags()
      layout("Swap panes")
      layout("Place panes side by side")
    }
    tapVisibleCenter(app.buttons["Collapse document"], in: app)
    XCTAssertTrue(divider.waitForNonExistence(timeout: 5))
    center()
    checkBars()
    capture("Scrollbars full")
    checkDrags()
    func jumpToEnd(_ bar: XCUIElement, _ x: CGFloat, _ y: CGFloat) {
      bar.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
      let end = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "100%"), object: bar)
      XCTAssertEqual(XCTWaiter.wait(for: [end], timeout: 5), .completed, bar.debugDescription)
    }
    jumpToEnd(horizontal, 0.98, 0.5)
    jumpToEnd(vertical, 0.5, 0.98)
    XCTAssertTrue(app.buttons["Finish"].isHittable)
    capture("Scrollbars finish")
    center()
    tapVisibleCenter(app.buttons["Fit map"], in: app)
    capture("Scrollbars fit")
    for name in ["Start", "Middle", "Finish"] {
      let card = app.buttons[name]
      XCTAssertFalse(overview.frame.intersects(card.frame), "\(name) \(card.frame), overview \(overview.frame)")
      XCTAssertTrue(card.isHittable)
    }
    tapVisibleCenter(app.buttons["Hide Overview Window"], in: app)
    capture("Scrollbars fit hidden")
    XCTAssertTrue(app.buttons["Start"].isHittable)
    XCTAssertTrue(app.buttons["Finish"].isHittable)
  }

  func testMapSelectionKeyboard() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = tablet ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: false, in: app)
    app.buttons["Map zoom percentage"].tap()
    app.buttons["map.mode.select"].tap()
    let count = app.staticTexts["map.selection.count"]
    XCTAssertTrue(count.waitForExistence(timeout: 5))
    func selectAll() {
      app.typeKey("a", modifierFlags: .command)
      let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '2 selected'"), object: count)
      XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 4), .completed, count.label)
    }
    app.typeKey(.command, modifierFlags: [])
    app.typeKey("c", modifierFlags: .command)
    XCTAssertEqual(count.label, "0 selected")
    selectAll()
    XCTAssertTrue(app.buttons["Copy selected cards"].isEnabled)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Keyboard selection"
    shot.lifetime = .keepAlways
    add(shot)
    app.buttons["Clear selection"].tap()
    if tablet {
      app.buttons["Document tab Field notes"].tap()
      app.typeKey("a", modifierFlags: .command)
      XCTAssertEqual(count.label, "0 selected")
    }
    tapVisibleCenter(app.buttons["Active recall"].firstMatch, in: app)
    XCTAssertEqual(count.label, "1 selected")
    selectAll()
    // XCTest drops Escape on iOS 18.1. The hosted test dispatches that
    // command through UIKit, including the focus handoff to a text field.
    app.buttons["Finish selecting"].tap()
    XCTAssertTrue(count.waitForNonExistence(timeout: 3))
    XCTAssertTrue(app.buttons["map.mode.drag"].isSelected)
  }

  func testMapFocusAndBatch() {
    continueAfterFailure = false
    let app = XCUIApplication()
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), name + app.debugDescription)
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), name + app.debugDescription)
      button.tap()
    }
    func pair() {
      tap("map.mode.select")
      tap("Select all cards")
      XCTAssertEqual(app.staticTexts["map.selection.count"].label, "2 selected")
      tap("Selection actions")
    }
    for appearance in ["light", "dark"] {
      XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
      app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-TestAppearance", appearance]
      app.launch()
      tap("book-Field notes")
      chooseStudyMode("Map", in: app)
      let root = app.buttons["Observation"].firstMatch
      let child = app.buttons["Evidence"].firstMatch
      XCTAssertTrue(child.waitForExistence(timeout: 6))
      let starting = root.frame
      child.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.45)).press(forDuration: 0.8)
      tap("Focus Branch")
      XCTAssertTrue(app.buttons["map.focus.parent"].waitForExistence(timeout: 5), app.debugDescription)
      XCTAssertLessThan(app.buttons["map.focus.parent"].frame.maxY, child.frame.minY)
      captureNotebookShelf("Map focus " + appearance)
      tap("map.focus.parent")
      XCTAssertTrue(child.waitForExistence(timeout: 4))
      tap("map.focus.return")
      XCTAssertTrue(app.buttons["Mind maps"].waitForExistence(timeout: 5))
      XCTAssertEqual(root.frame.width, starting.width, accuracy: 2)
      XCTAssertEqual(root.frame.midX, starting.midX, accuracy: 4)
      pair()
      XCTAssertTrue(app.buttons["Cross-Link"].waitForExistence(timeout: 6), app.debugDescription)
      captureNotebookShelf("Map batch " + appearance)
      tap("Cross-Link")
      tap("Both ways")
      let label = app.textFields["Link label"].firstMatch
      label.tap()
      label.typeText("Supports")
      let save = app.buttons["Save Cross-Link"].firstMatch
      if !save.isHittable { app.staticTexts["Cross-Link"].firstMatch.swipeUp() }
      tap("Save Cross-Link")
      XCTAssertTrue(app.buttons["Mind maps"].waitForExistence(timeout: 6), app.debugDescription)
      captureNotebookShelf("Map link " + appearance)
      tap("Undo")
      tap("Redo")
      pair()
      tap("Cross-Link")
      XCTAssertEqual(label.value as? String, "Supports")
      tap("Back")
      tap("Change Color")
      tap("Green")
      tap("Undo")
      tap("Redo")
      app.terminate()
    }
  }

  func testMapMultiSelection() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = tablet ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    setMapLayout(freeform: true, in: app)
    let choices = openMapLayoutMenu(in: app)
    XCTAssertTrue(choices.buttons["Move cards"].isHittable)
    capture("Freeform layout choices")
    choices.buttons["Use tree layout"].tap()
    let zoom = app.buttons["Map zoom percentage"]
    zoom.tap()
    let drag = app.buttons["map.mode.drag"], select = app.buttons["map.mode.select"]
    XCTAssertTrue(drag.isSelected)
    XCTAssertFalse(select.isSelected)
    let first = app.buttons["Review branch"].firstMatch
    let second = app.buttons["Active recall"].firstMatch
    let a = first.frame, b = second.frame
    let source = pdfTab(at: "1 / 2", in: app)
    if tablet { XCTAssertTrue(source.exists) }
    capture("Drag mode")
    select.tap()
    XCTAssertTrue(select.isSelected)
    let count = app.staticTexts["map.selection.count"]
    let copy = app.buttons["Copy selected cards"]
    XCTAssertTrue(count.waitForExistence(timeout: 5))
    XCTAssertEqual(count.label, "0 selected")
    XCTAssertFalse(copy.isEnabled)
    for item in [count, copy, app.buttons["Select all cards"], app.buttons["Clear selection"], app.buttons["Finish selecting"]] {
      XCTAssertTrue(app.frame.contains(item.frame) && item.isHittable, item.debugDescription)
      if tablet { XCTAssertLessThanOrEqual(item.frame.maxX, app.buttons["Notebook Settings"].frame.maxX + 6) }
    }
    func point(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
      app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x - app.frame.minX, dy: y - app.frame.minY))
    }
    point(a.midX, a.midY).tap()
    XCTAssertEqual(count.label, "1 selected")
    XCTAssertTrue(first.isSelected)
    point(b.midX, b.midY).tap()
    XCTAssertEqual(count.label, "2 selected")
    XCTAssertTrue(copy.isEnabled)
    point(a.midX, a.midY).tap()
    XCTAssertEqual(count.label, "1 selected")
    app.buttons["Clear selection"].tap()
    XCTAssertEqual(count.label, "0 selected")
    let area = a.union(b)
    point(area.maxX + 6, area.maxY + 6).press(forDuration: 0.1,
      thenDragTo: point(area.minX - 6, area.minY - 6))
    XCTAssertEqual(count.label, "2 selected")
    XCTAssertTrue(first.isSelected && second.isSelected)
    capture("Select mode")
    if tablet { XCTAssertTrue(source.exists) }
    app.buttons["Zoom in"].tap()
    XCTAssertEqual(count.label, "2 selected")
    XCTAssertTrue(first.isSelected)
    XCTAssertGreaterThan(first.frame.width, a.width)
    app.buttons["Clear selection"].tap()
    XCTAssertTrue(first.frame.midX.isFinite && first.frame.midY.isFinite, first.debugDescription)
    tapVisibleCenter(first, in: app)
    XCTAssertEqual(count.label, "1 selected")
    app.buttons["Select all cards"].tap()
    XCTAssertEqual(count.label, "2 selected", "Folded children must remain excluded")
    drag.tap()
    XCTAssertTrue(count.waitForNonExistence(timeout: 4))
    XCTAssertTrue(drag.isSelected)
    select.tap()
    XCTAssertEqual(count.label, "0 selected")
    app.buttons["Finish selecting"].tap()
    XCTAssertTrue(app.buttons["Mind maps"].waitForExistence(timeout: 4))
    zoom.tap()
    XCTAssertEqual(first.frame.midX, a.midX, accuracy: 2)
    XCTAssertEqual(first.frame.midY, a.midY, accuracy: 2)
  }

  func testMapZoomBeyondVisibleCapsule() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: true, in: app)
    let percent = app.buttons["Map zoom percentage"]
    XCTAssertTrue(percent.waitForExistence(timeout: 5))
    percent.tap()
    func tapEdge(_ name: String, _ dy: CGFloat, expected: String) {
      let frame = app.buttons[name].firstMatch.frame
      XCTAssertTrue(app.frame.contains(frame))
      // Exercise the unpainted part of the 44-point button above or
      // below the 26-point capsule, in screen coordinates.
      app.coordinate(withNormalizedOffset: .zero).withOffset(
        CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY + dy)).tap()
      XCTAssertEqual(percent.label, expected)
    }
    tapEdge("Zoom in", -18, expected: "120%")
    tapEdge("Map zoom percentage", 18, expected: "100%")
    tapEdge("Zoom out", 18, expected: "83%")
    tapEdge("Map zoom percentage", -18, expected: "100%")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Field notes map controls"
    shot.lifetime = .keepAlways
    add(shot)
  }

  func testMapZoomWithAccessibilityText() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleOverview",
                           "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    let percentage = app.buttons["Map zoom percentage"]
    XCTAssertTrue(percentage.waitForExistence(timeout: 5))
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let overview = app.descendants(matching: .any)["Map overview"].firstMatch
    for name in ["Zoom out", "Map zoom percentage", "Zoom in", "Fit map"] {
      let item = app.buttons[name].firstMatch
      XCTAssertEqual(item.frame.width, 44, accuracy: 0.01, name)
      XCTAssertEqual(item.frame.height, 44, accuracy: 0.01, name)
      XCTAssertTrue(canvas.frame.contains(item.frame), name)
      if overview.exists { XCTAssertFalse(overview.frame.intersects(item.frame), name) }
    }
    percentage.tap()
    app.buttons["Zoom in"].tap()
    XCTAssertEqual(percentage.label, "120%")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Accessible map controls"
    shot.lifetime = .keepAlways
    add(shot)
    percentage.tap()
    XCTAssertEqual(percentage.label, "100%")
  }

  func testMapOverview() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleOverview"]
    app.launch()
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), name + app.debugDescription)
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), name)
      button.tap()
    }
    tap("book-Field notes")
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: true, in: app)
    var overview: XCUIElement { app.descendants(matching: .any).matching(identifier: "Map overview").element }
    XCTAssertTrue(overview.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertEqual(overview.frame.width, 150, accuracy: 1)
    XCTAssertEqual(overview.frame.height, 100, accuracy: 1)
    XCTAssertTrue(app.frame.contains(overview.frame))
    let middle = app.buttons["Middle"]
    let center = overview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    center.tap()
    XCTAssertTrue(middle.isHittable, app.debugDescription)
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    for (name, width) in [("Zoom out", 28.0), ("Map zoom percentage", 36), ("Zoom in", 28),
                          ("Fit map", 28), ("map.mode.select", 44)] {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(canvas.frame.contains(button.frame), "Floating control outside map: " + name)
      XCTAssertFalse(button.frame.intersects(overview.frame), name)
      XCTAssertGreaterThanOrEqual(button.frame.height, 43.5, name)
      XCTAssertEqual(button.frame.width, width, accuracy: 0.5, name)
    }
    XCTAssertEqual(app.buttons["Fit map"].frame.maxX - app.buttons["Zoom out"].frame.minX, 120.5, accuracy: 1)
    XCTAssertEqual(canvas.frame.maxY - app.buttons["Zoom in"].frame.midY, 33, accuracy: 2)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Floating map controls"
    shot.lifetime = .keepAlways
    add(shot)
    let originalCenter = overview.value as? String
    XCTAssertNotNil(originalCenter)
    let pan = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3))
    pan.press(forDuration: 0.1, thenDragTo: pan.withOffset(CGVector(dx: 0, dy: 95)))
    XCTAssertNotEqual(overview.value as? String, originalCenter)
    center.tap()
    let initialWidth = middle.frame.width
    canvas.pinch(withScale: 1.4, velocity: 1)
    XCTAssertGreaterThan(middle.frame.width, initialWidth)
    XCTAssertTrue(middle.isHittable)
    let before = middle.frame
    tap("Zoom in")
    XCTAssertTrue(middle.isHittable)
    XCTAssertEqual(middle.frame.midX, before.midX, accuracy: 32)
    XCTAssertEqual(middle.frame.midY, before.midY, accuracy: 32)
    let last = overview.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.95))
    center.press(forDuration: 0.15, thenDragTo: last)
    XCTAssertTrue(app.buttons["Finish"].isHittable, app.debugDescription)
    overview.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.06)).tap()
    XCTAssertTrue(app.buttons["Start"].isHittable, app.debugDescription)
    tap("Fit map")
    tap("Hide Overview Window")
    for title in ["Start", "Middle", "Finish"] {
      XCTAssertTrue(app.frame.contains(app.buttons[title].frame), title)
    }
    chooseStudyMode("Outline", in: app)
    chooseStudyMode("Map", in: app)
    XCTAssertFalse(overview.exists)
    tap("Show Overview Window")
    XCTAssertTrue(overview.waitForExistence(timeout: 4), app.debugDescription)
    XCTAssertTrue(app.frame.contains(overview.frame))
    setMapLayout(freeform: false, in: app)
  }

  func testCreateNoteOnMapPaper() {
    checkCreateNoteOnMapPaper(in: .portrait)
  }

  func testCreateNoteOnMapPaperInLandscape() {
    checkCreateNoteOnMapPaper(in: .landscapeLeft)
  }

  private func checkCreateNoteOnMapPaper(in orientation: UIDeviceOrientation) {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = orientation
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label)
      button.tap()
    }
    tap("book-Field notes")
    chooseStudyMode("Map", in: app)
    let canvas = app.scrollViews["Mind map canvas"]
    XCTAssertTrue(canvas.waitForExistence(timeout: 6))
    let spot = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    spot.doubleTap()
    XCTAssertTrue(app.staticTexts["New Note"].waitForExistence(timeout: 6))
    XCTAssertFalse(app.buttons["Save"].isEnabled)
    tap("Cancel")
    XCTAssertTrue(canvas.waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["No cards yet"].exists)
    XCTAssertEqual(canvas.value as? String, "No cards yet")
    setMapLayout(freeform: true, in: app)
    tap("Zoom in")
    let target = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.30))
    let point = CGPoint(x: canvas.frame.minX + 0.12 * canvas.frame.width,
                        y: canvas.frame.minY + 0.30 * canvas.frame.height)
    target.doubleTap()
    let title = app.textViews["Title"]
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    title.tap()
    app.typeText("Field notes capture new observations")
    assertWritingFieldVisible(title, in: app, lineOffset: 16, below: app.buttons["Save"])
    capture("New note before saving")
    tap("Save")
    let saved = app.buttons["Field notes capture new observations"]
    XCTAssertTrue(saved.waitForExistence(timeout: 6))
    XCTAssertTrue(saved.isSelected)
    capture("New note at tap point")
    XCTAssertEqual(saved.frame.minX, point.x, accuracy: 3)
    XCTAssertEqual(saved.frame.minY, point.y, accuracy: 3)
    tap("Undo")
    XCTAssertFalse(saved.exists)
    tap("Redo")
    XCTAssertTrue(saved.waitForExistence(timeout: 5))
    XCTAssertEqual(saved.frame.minX, point.x, accuracy: 3)
    XCTAssertEqual(saved.frame.minY, point.y, accuracy: 3)
    tap("Field notes capture new observations")
    tap("Edit selected card")
    XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Save and read page'")).firstMatch.exists)
    tap("Cancel")
    setMapLayout(freeform: false, in: app)
    XCTAssertTrue(saved.exists)
  }

  func testNotePlacementAfterPanning() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleOverview"]
    app.launch()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), label)
      button.tap()
    }
    tap("book-Field notes")
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: true, in: app)
    let overview = app.descendants(matching: .any)["Map overview"].firstMatch
    if !overview.exists { tap("Show Overview Window") }
    overview.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    tap("Zoom in")
    let middle = app.buttons["Middle"]
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    // Leave room for the entire new card above Middle, including its selected toolbar.
    let spot = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.15))
    // Use app coordinates on both sides of the comparison, including in landscape.
    let delta = CGVector(dx: canvas.frame.minX + canvas.frame.width * 0.16 - middle.frame.minX,
                         dy: canvas.frame.minY + canvas.frame.height * 0.15 - middle.frame.minY)
    let menu = app.buttons["New Note"]
    // Stay inside the paper, clear of the 44-point scrollbar and split grip.
    // The 160-point menu still has to shift left to fit.
    let edge = canvas.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.15))
      .withOffset(CGVector(dx: -72, dy: 0))
    spot.press(forDuration: 0.8)
    XCTAssertTrue(menu.waitForExistence(timeout: 4), "First press on paper")
    canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.7)).tap()
    XCTAssertFalse(menu.exists)
    if UIDevice.current.userInterfaceIdiom == .pad { edge.rightClick() }
    else { edge.press(forDuration: 0.8) }
    XCTAssertTrue(menu.waitForExistence(timeout: 5))
    XCTAssertTrue(canvas.frame.contains(menu.frame))
    XCTAssertLessThan(canvas.frame.maxX - menu.frame.maxX, 24)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Map paper context menu"
    shot.lifetime = .keepAlways
    add(shot)
    canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.68)).tap()
    XCTAssertFalse(menu.exists)
    XCTAssertFalse(app.textViews["Comments & Notes"].exists)
    spot.press(forDuration: 0.8)
    XCTAssertTrue(menu.waitForExistence(timeout: 5))
    XCTAssertTrue(canvas.frame.contains(menu.frame))
    menu.tap()
    let notes = app.textViews["Comments & Notes"]
    XCTAssertTrue(notes.waitForExistence(timeout: 5))
    let draft = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    draft.name = "New Note editor"
    draft.lifetime = .keepAlways
    add(draft)
    notes.tap()
    app.typeText("Panned note")
    assertWritingFieldVisible(notes, in: app, lineOffset: 16, below: app.buttons["Save"])
    tap("Save")
    let saved = app.buttons["Panned note"]
    XCTAssertTrue(saved.waitForExistence(timeout: 5))
    // Selecting the new note may recenter the viewport. The distance to
    // the existing pinned card must survive both scrolling and zoom.
    XCTAssertEqual(saved.frame.minX - middle.frame.minX, delta.dx, accuracy: 3)
    XCTAssertEqual(saved.frame.minY - middle.frame.minY, delta.dy, accuracy: 3)
    setMapLayout(freeform: false, in: app)
  }

  func testFreeformMap() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    app.launch()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label)
      button.tap()
    }
    tap("book-Field notes")
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: true, in: app)
    tapVisibleCenter(app.buttons["Map zoom percentage"], in: app)
    tap("Zoom out")
    func capture(_ name: String) {
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    assertMapCardCentered("Active recall", in: app)
    capture("Freeform card at rest")
    let original = app.buttons["Active recall"].frame
    startMovingCards(in: app)
    let handle = app.descendants(matching: .any)["Move Active recall"].firstMatch
    XCTAssertTrue(handle.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertEqual(handle.frame.width, original.width, accuracy: 1)
    XCTAssertEqual(handle.frame.height, original.height, accuracy: 1)
    XCTAssertTrue(handle.label.contains("Recall the idea"), handle.label)
    XCTAssertTrue(handle.label.contains("practice"), handle.label)
    let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 24, dy: 90)))
    XCTAssertTrue(app.buttons["Reset position"].waitForExistence(timeout: 5), app.debugDescription)
    capture("Freeform card after moving")
    tap("Done")
    let moved = app.buttons["Active recall"].frame
    XCTAssertEqual(moved.midY - original.midY, 90, accuracy: 10)
    XCTAssertEqual(moved.midX - original.midX, 24, accuracy: 10)
    XCTAssertTrue(app.buttons["Undo"].isEnabled)
    tap("Undo")
    XCTAssertFalse(app.buttons["Undo"].isEnabled)
    XCTAssertEqual(app.buttons["Active recall"].frame.midX, original.midX, accuracy: 3)
    XCTAssertEqual(app.buttons["Active recall"].frame.midY, original.midY, accuracy: 3)
    capture("Freeform move undone")
    tap("Redo")
    XCTAssertFalse(app.buttons["Redo"].isEnabled)
    XCTAssertEqual(app.buttons["Active recall"].frame.midX, moved.midX, accuracy: 3)
    XCTAssertEqual(app.buttons["Active recall"].frame.midY, moved.midY, accuracy: 3)
    capture("Freeform move redone")
    chooseStudyMode("Outline", in: app)
    chooseStudyMode("Map", in: app)
    XCTAssertTrue(app.buttons["83%"].waitForExistence(timeout: 4))
    startMovingCards(in: app)
    handle.tap()
    XCTAssertTrue(app.frame.contains(app.buttons["Reset position"].frame))
    // Reopening the map centers the selected card. Measure the reset in this viewport.
    let beforeReset = handle.frame
    tap("Reset position")
    XCTAssertFalse(app.buttons["Reset position"].exists)
    XCTAssertEqual(beforeReset.midY - handle.frame.midY, moved.midY - original.midY, accuracy: 4)
    XCTAssertEqual(beforeReset.midX - handle.frame.midX, moved.midX - original.midX, accuracy: 4)
    let reset = handle.frame
    tap("Undo")
    XCTAssertTrue(app.buttons["Reset position"].isHittable)
    XCTAssertEqual(handle.frame.midY, beforeReset.midY, accuracy: 3)
    XCTAssertEqual(handle.frame.midX, beforeReset.midX, accuracy: 3)
    capture("Freeform reset undone")
    tap("Redo")
    XCTAssertFalse(app.buttons["Reset position"].exists)
    XCTAssertEqual(handle.frame.midY, reset.midY, accuracy: 3)
    XCTAssertEqual(handle.frame.midX, reset.midX, accuracy: 3)
    tap("Done")
    setMapLayout(freeform: false, in: app)
    tap("Active recall")
    openSelectedEditor(app)
    tap("Cancel")
  }

  func testResetOnlySelectedFreeformCard() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapDrag"]
    app.launch()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), label)
      button.tap()
    }
    tap("book-Field notes")
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: true, in: app)
    tap("Fit map")
    startMovingCards(in: app)
    func handle(_ title: String) -> XCUIElement {
      app.descendants(matching: .any)["Move " + title].firstMatch
    }
    func moveRight(_ card: XCUIElement, velocity: XCUIGestureVelocity) {
      let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 32, dy: 0)),
                  withVelocity: velocity, thenHoldForDuration: 0.25)
    }
    let first = handle("Observe"), second = handle("Practice")
    let origin = first.frame.minX
    moveRight(first, velocity: 500)
    XCTAssertTrue(app.buttons["Reset position"].waitForExistence(timeout: 3), app.debugDescription)
    XCTAssertEqual(first.frame.minX, origin + 32, accuracy: 4)
    moveRight(second, velocity: .slow)
    let otherPosition = second.frame.origin
    first.tap()
    tap("Reset position")
    XCTAssertEqual(first.frame.minX, origin, accuracy: 4)
    XCTAssertEqual(second.frame.minX, otherPosition.x, accuracy: 1)
    XCTAssertEqual(second.frame.minY, otherPosition.y, accuracy: 1)
    XCTAssertFalse(app.buttons["Reset position"].exists)
    second.tap()
    XCTAssertTrue(app.buttons["Reset position"].isHittable)
    tap("Undo")
    XCTAssertEqual(first.frame.minX, origin + 32, accuracy: 4)
    XCTAssertEqual(second.frame.minX, otherPosition.x, accuracy: 1)
    XCTAssertEqual(second.frame.minY, otherPosition.y, accuracy: 1)
    tap("Redo")
    XCTAssertEqual(first.frame.minX, origin, accuracy: 4)
    XCTAssertFalse(app.buttons["Reset position"].exists)
    XCTAssertEqual(second.frame.minX, otherPosition.x, accuracy: 1)
    XCTAssertEqual(second.frame.minY, otherPosition.y, accuracy: 1)
    tap("Done")
    setMapLayout(freeform: false, in: app)
  }
}

extension MobileTests {
  func testPDFVersions() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + " " + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      // After the version sheet closes, AX can report (-1, -1) for the
      // visible toolbar. Exercise its real hit region, as in openDocumentActions.
      if label == "Document Options" { tapVisibleCenter(button, in: app) }
      else { button.tap() }
    }
    func versions() {
      notebookDocumentAction("Replace PDF or restore version", in: app)
      XCTAssertTrue(app.buttons["Choose replacement PDF"].waitForExistence(timeout: 5))
    }
    let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'")).firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    book.tap()
    notebookDocumentAction("Next page", in: app)
    versions()
    tap("Preview annotated sample")
    XCTAssertTrue(app.buttons["Enlarge Proposed"].waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertTrue(app.frame.contains(app.buttons["Enlarge Proposed"].frame))
    tap("Enlarge Proposed")
    XCTAssertTrue(app.navigationBars["Proposed"].waitForExistence(timeout: 5))
    tap("Done")
    tap("Cancel")
    versions()
    XCTAssertFalse(app.buttons["Restore previous PDF"].exists)
    tap("Preview annotated sample")
    tap("Use this PDF")
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5))
    tap("Document Options")
    XCTAssertFalse(app.buttons["Redo PDF Replacement"].exists)
    tap("Restore Previous PDF")
    tap("Use this PDF")
    tap("Document Options")
    tap("Redo PDF Replacement")
    tap("Use this PDF")
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5))
    tap("Document Options")
    tap("Import PDF Highlights…")
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Second comment'")).firstMatch.waitForExistence(timeout: 5))
  }
}

extension MobileTests {
  func testSelectShortLastLineAndBlankBottomMargin() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }

    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTextbookBottomLine"]
    app.launch()
    let book = app.buttons["book-Game theory"].firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 8), app.debugDescription)
    book.tap()
    let collapse = app.buttons["Collapse study pane"].firstMatch
    if collapse.waitForExistence(timeout: 4) { tapVisibleCenter(collapse, in: app) }
    revealDocumentControlsIfNeeded(app)

    // Activate Text Excerpt tool
    let tool = app.buttons["Text Excerpt"].firstMatch
    if tool.waitForExistence(timeout: 3) && tool.isHittable { tool.tap() } else { notebookDocumentAction("Text Excerpt", in: app) }

    // Find the whole paragraph accessibility element and compute exact per-line Y centers (11 lines).
    let para = app.otherElements.matching(NSPredicate(format: "label CONTAINS 'While game theory'")).firstMatch
    XCTAssertTrue(para.waitForExistence(timeout: 8), app.debugDescription)
    let f = para.frame
    let lineH = f.height / 11.0
    func lineCenterY(_ idx: Int) -> CGFloat { f.minY + (CGFloat(idx) + 0.5) * lineH }
    func pt(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
      app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }
    print("GEOM para=\(f) lineH=\(lineH) y0=\(lineCenterY(0)) y9=\(lineCenterY(9)) y10=\(lineCenterY(10))")

    func readExcerpt() -> String {
      tapSelectionAction("Excerpt", in: app)
      let cancel = app.buttons["Cancel"].firstMatch
      guard cancel.waitForExistence(timeout: 3) else { return "<no sheet>" }
      let texts = app.textViews.allElementsBoundByIndex
        .compactMap { $0.value as? String }
        .filter { !$0.contains("Next page starts here") }
      let fields = app.textFields.allElementsBoundByIndex
        .compactMap { $0.value as? String }
        .filter { !$0.contains("Next page starts here") }
      let val = (texts + fields).max(by: { $0.count < $1.count }) ?? ""
      cancel.tap()
      _ = cancel.waitForNonExistence(timeout: 5)
      RunLoop.current.run(until: Date().addingTimeInterval(0.35))
      return val.replacingOccurrences(of: "\n", with: "\\n")
    }

    func snap(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }

    // 1. Drag from start of line 0 ("While") to right edge of line 9 ("...case")
    pt(f.minX + 8, lineCenterY(0)).press(
      forDuration: 0.08, thenDragTo: pt(f.maxX - 4, lineCenterY(9)),
      withVelocity: .slow, thenHoldForDuration: 0.05
    )
    let endKnob = app.descendants(matching: .any)["End of selection"].firstMatch
    XCTAssertTrue(endKnob.waitForExistence(timeout: 5), "Selection missing after drag to case")
    let yAfterCase = endKnob.frame.midY
    print("STEP1 afterCaseDrag endKnob=\(endKnob.frame) expectedLine9Y=\(lineCenterY(9))")
    snap("1-after-case-drag")

    // 2. Drag End knob straight DOWN on the RIGHT side to line 10's vertical center (far right of "studies.")
    let k1 = endKnob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    k1.press(forDuration: 0.1, thenDragTo: pt(f.maxX - 8, lineCenterY(10)), withVelocity: .slow, thenHoldForDuration: 0.1)
    XCTAssertTrue(endKnob.waitForExistence(timeout: 3), "STEP2 disappeared after dragging right of studies.")
    let yAfterStudiesRight = endKnob.frame.midY
    let ex2 = readExcerpt()
    print("STEP2 afterDragRightOfStudies endKnob=\(endKnob.frame) yDelta=\(yAfterStudiesRight - yAfterCase) excerpt='\(ex2.suffix(40))'")
    snap("2-after-drag-right-of-studies")
    XCTAssertGreaterThan(yAfterStudiesRight, yAfterCase + lineH * 0.5, "STEP2 endKnob did not move to studies. line! knob=\(endKnob.frame) prevY=\(yAfterCase)")
    XCTAssertTrue(ex2.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("studies."), "STEP2 excerpt did not end with studies.: '\(ex2.suffix(60))'")

    // 3. Verify dragging End knob straight down 10pt below studies. (small bottom margin) keeps selection & ends with studies.
    XCTAssertTrue(endKnob.waitForExistence(timeout: 5))
    let k2 = endKnob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    k2.press(forDuration: 0.1, thenDragTo: pt(f.midX, f.maxY + 10), withVelocity: .slow, thenHoldForDuration: 0.1)
    XCTAssertTrue(endKnob.waitForExistence(timeout: 3), "STEP3 disappeared 10pt below studies.")
    let ex3 = readExcerpt()
    print("STEP3 after10ptBelow endKnob=\(endKnob.frame) excerpt=\(ex3.suffix(40))")
    snap("3-after-10pt-below")

    // 4. Verify dragging End knob 55pt below studies. (deep bottom blank margin) keeps selection on studies.
    let k3 = endKnob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    k3.press(forDuration: 0.1, thenDragTo: pt(f.midX, f.maxY + 55), withVelocity: .slow, thenHoldForDuration: 0.1)
    XCTAssertTrue(endKnob.waitForExistence(timeout: 3), "STEP4 disappeared deep in bottom blank margin")
    let ex4 = readExcerpt()
    print("STEP4 after55ptBelow endKnob=\(endKnob.frame) excerpt='\(ex4.suffix(40))'")
    snap("4-after-55pt-below")
    XCTAssertTrue(ex4.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("studies."), "STEP4 excerpt did not end with studies.: '\(ex4.suffix(60))'")

    // 5. Clear selection, then verify fresh Text Excerpt drag from line 0 down to right of line 10 ("studies."), holding 1.2s at end
    let blankAboveY = max(120, f.minY - 70)
    pt(f.minX + 20, blankAboveY).tap()
    XCTAssertTrue(endKnob.waitForNonExistence(timeout: 3), "STEP5 blank tap did not clear selection")
    pt(f.minX + 8, lineCenterY(0)).press(
      forDuration: 0.08, thenDragTo: pt(f.maxX - 8, lineCenterY(10)),
      withVelocity: .slow, thenHoldForDuration: 1.2
    )
    XCTAssertTrue(endKnob.waitForExistence(timeout: 5), "STEP5 disappeared on fresh drag with 1.2s hold")
    let ex5 = readExcerpt()
    print("STEP5 freshDragRightOfStudies1200ms endKnob=\(endKnob.frame) excerpt='\(ex5.suffix(40))'")
    snap("5-fresh-drag-right-1200ms")
    XCTAssertTrue(ex5.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("studies."), "STEP5 excerpt did not end with studies.: '\(ex5.suffix(60))'")
    XCTAssertTrue(ex5.contains("game theory"), "STEP5 lost start of paragraph! Got '\(ex5.prefix(40))'")

    // 6. Clear selection, then verify fresh Text Excerpt drag starting on line 9 ("and replaced...case") down to blank bottom margin (f.maxY + 45)
    pt(f.minX + 20, blankAboveY).tap()
    XCTAssertTrue(endKnob.waitForNonExistence(timeout: 3), "STEP6 blank tap did not clear selection")
    pt(f.minX + 8, lineCenterY(9)).press(
      forDuration: 0.08, thenDragTo: pt(f.midX, f.maxY + 45),
      withVelocity: .slow, thenHoldForDuration: 0.1
    )
    XCTAssertTrue(endKnob.waitForExistence(timeout: 5), "STEP6 disappeared dragging from line 9 to bottom blank")
    let ex6 = readExcerpt()
    print("STEP6 line9ToBottomBlank endKnob=\(endKnob.frame) excerpt='\(ex6.suffix(40))'")
    snap("6-line9-to-bottom-blank")
    XCTAssertTrue(ex6.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("studies."), "STEP6 excerpt did not end with studies.: '\(ex6.suffix(60))'")

    // 7. Also test Hand / Drag mode: blank tap clears, then re-entering Text Excerpt selects immediately
    app.buttons["Hand / Drag"].firstMatch.tap()
    pt(f.minX + 20, blankAboveY).tap() // clear selection
    XCTAssertTrue(endKnob.waitForNonExistence(timeout: 3), "STEP7 blank tap did not clear selection")
    app.buttons["Text Excerpt"].firstMatch.tap()
    pt(f.minX + 8, lineCenterY(9)).press(
      forDuration: 0.08, thenDragTo: pt(f.maxX - 8, lineCenterY(10)),
      withVelocity: .slow, thenHoldForDuration: 0.05
    )
    XCTAssertTrue(endKnob.waitForExistence(timeout: 5), "STEP7 could not re-select after blank tap!")
    let ex7 = readExcerpt()
    print("STEP7 reSelectOK endKnob=\(endKnob.frame) excerpt='\(ex7.suffix(40))'")
    snap("7-reselect-ok")

    // 8. Verify highlighting a passage, selecting text, tapping "As title", and tapping blank area deselects in Document Only mode.
    app.buttons["Yellow highlight"].firstMatch.tap() // creates yellow highlight card & selects it
    let editBtn = app.buttons["Edit Note"].firstMatch
    XCTAssertTrue(editBtn.waitForExistence(timeout: 5), "STEP8 highlight card not selected")
    app.buttons["Text Excerpt"].firstMatch.tap()
    pt(f.minX + 8, lineCenterY(0)).press(
      forDuration: 0.08, thenDragTo: pt(f.minX + 120, lineCenterY(0)),
      withVelocity: .slow, thenHoldForDuration: 0.05
    )
    let asTitle = app.buttons["As title"].firstMatch
    if !asTitle.waitForExistence(timeout: 5) {
      let bar = app.scrollViews["PDF selection actions"].firstMatch
      if bar.exists { bar.swipeRight() }
    }
    XCTAssertTrue(asTitle.waitForExistence(timeout: 5), "STEP8 As title button not shown")
    asTitle.tap()
    // After "As title", the saved highlight remains selected with handles visible;
    // tapping blank area must deselect it cleanly.
    let savedEnd = app.descendants(matching: .any)["End of highlight"].firstMatch
    let hadSavedHandles = savedEnd.waitForExistence(timeout: 3)
    pt(f.minX + 20, blankAboveY).tap()
    XCTAssertTrue(savedEnd.waitForNonExistence(timeout: 3), "STEP8 blank tap did not deselect highlight after As title!")
    print("STEP8 asTitleBlankTapOK hadSavedHandles=\(hadSavedHandles)")
    snap("8-after-astitle-blank-tap")
  }

  func testHandModeNativeSelectionAndBottomMarginDrag() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }

    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleIndentedBottomParagraph", "-TestAppearance", "light"]
    app.launch()
    let book = app.buttons["book-Buddy movies"].firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 10), app.debugDescription)
    book.tap()
    let collapse = app.buttons["Collapse study pane"].firstMatch
    if collapse.waitForExistence(timeout: 5) { tapVisibleCenter(collapse, in: app) }
    revealDocumentControlsIfNeeded(app)

    // Stay in default Hand / Drag mode (do NOT activate Text Excerpt or Select Area!).
    let hand = app.buttons["Hand / Drag"].firstMatch
    if hand.waitForExistence(timeout: 4) && !hand.isSelected {
      hand.tap()
    }

    let para = app.otherElements.matching(NSPredicate(format: "label CONTAINS 'Furthermore, most'")).firstMatch
    XCTAssertTrue(para.waitForExistence(timeout: 8), app.debugDescription)
    let f = para.frame
    let mergedPreceding = para.label.contains("comedic")
    let lineCount: CGFloat = mergedPreceding ? 13.0 : 10.0
    let firstTargetLine = mergedPreceding ? 3 : 0
    let lastTargetLine = mergedPreceding ? 12 : 9
    let lineH = f.height / lineCount
    func lineCenterY(_ idx: Int) -> CGFloat { f.minY + (CGFloat(idx) + 0.5) * lineH }
    func pt(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
      app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }
    print("HAND_GEOM merged=\(mergedPreceding) para=\(f) lineH=\(lineH) yFirst=\(lineCenterY(firstTargetLine)) yLast=\(lineCenterY(lastTargetLine))")

    func saveScreen(_ name: String) {
      let image = XCUIScreen.main.screenshot()
      let shot = XCTAttachment(screenshot: image)
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }

    func readExcerpt() -> String {
      tapSelectionAction("Excerpt", in: app)
      let cancel = app.buttons["Cancel"].firstMatch
      guard cancel.waitForExistence(timeout: 4) else { return "<no sheet>" }
      let texts = app.textViews.allElementsBoundByIndex
        .compactMap { $0.value as? String }
        .filter { !$0.contains("Next chapter begins here") }
      let fields = app.textFields.allElementsBoundByIndex
        .compactMap { $0.value as? String }
        .filter { !$0.contains("Next chapter begins here") }
      let val = (texts + fields).max(by: { $0.count < $1.count }) ?? ""
      cancel.tap()
      _ = cancel.waitForNonExistence(timeout: 5)
      RunLoop.current.run(until: Date().addingTimeInterval(0.3))
      return val.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // 1. Verify 1.0s stationary long-press on indented "Furthermore" opens direct Dictionary Lookup without selection bar.
    let furthermoreX = f.minX + f.width * 0.12
    let furthermorePt = pt(furthermoreX, lineCenterY(firstTargetLine))
    furthermorePt.press(forDuration: 1.25)
    let closeLookup = app.buttons["Close lookup popover"].firstMatch
    XCTAssertTrue(closeLookup.waitForExistence(timeout: 4),
                  "1s long-press did not open dictionary lookup: \(app.debugDescription)")
    XCTAssertFalse(app.scrollViews["PDF selection actions"].exists, "Selection bar should stay suppressed on 1s lookup")
    saveScreen("hand-1-dictionary-lookup")
    closeLookup.tap()
    XCTAssertTrue(closeLookup.waitForNonExistence(timeout: 3))

    // 2. Exact IMG_8734.MOV workflow: Touch-and-hold (< 1.0s) "Furthermore" in Hand / Drag mode and lift finger.
    // Must promote to MarginGraph's HighlightHandles (Start of selection / End of selection) with no duplicate native handles.
    furthermorePt.press(forDuration: 0.65)
    let startKnob = app.descendants(matching: .any)["Start of selection"].firstMatch
    let endKnob = app.descendants(matching: .any)["End of selection"].firstMatch
    let bar = app.scrollViews["PDF selection actions"].firstMatch
    XCTAssertTrue(bar.waitForExistence(timeout: 5), "Selection toolbar missing after Hand mode word hold")
    XCTAssertTrue(startKnob.waitForExistence(timeout: 3), "Start of selection handle missing in Hand mode")
    XCTAssertTrue(endKnob.waitForExistence(timeout: 3), "End of selection handle missing in Hand mode")
    saveScreen("hand-2-promoted-word-handles")

    // 3. Drag End of selection handle down to the blank space to the RIGHT of the short last line ("...buddy-bonding.")
    let k1 = endKnob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    k1.press(forDuration: 0.1, thenDragTo: pt(f.maxX - 6, lineCenterY(lastTargetLine)), withVelocity: .slow, thenHoldForDuration: 0.15)
    XCTAssertTrue(endKnob.waitForExistence(timeout: 4), "Selection vanished after dragging handle right of short last line")
    XCTAssertTrue(bar.waitForExistence(timeout: 4), "Toolbar vanished after dragging handle right of short last line")
    saveScreen("hand-3-handle-right-of-short-last-line")
    let ex3 = readExcerpt()
    print("HAND_STEP3 excerpt='\(ex3.prefix(40)) ... \(ex3.suffix(50))'")
    XCTAssertTrue(ex3.hasPrefix("Furthermore, most"), "Indented start lost or pulled preceding line: '\(ex3.prefix(45))'")
    XCTAssertFalse(ex3.contains("stayed grounded"), "Must not pull preceding paragraph: '\(ex3.prefix(45))'")
    XCTAssertTrue(ex3.hasSuffix("buddy-bonding."), "Must include full short last line + period: '\(ex3.suffix(60))'")

    // 4. Drag End of selection handle deep into the white bottom blank margin (65pt below the paragraph) and release.
    // Selection must NEVER disappear mid-drag or on release!
    let k2 = endKnob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    k2.press(forDuration: 0.1, thenDragTo: pt(f.midX + 40, f.maxY + 65), withVelocity: .slow, thenHoldForDuration: 0.2)
    XCTAssertTrue(endKnob.waitForExistence(timeout: 4), "Selection vanished after dragging handle into white bottom blank margin!")
    XCTAssertTrue(bar.waitForExistence(timeout: 4), "Toolbar vanished after dragging handle into white bottom blank margin!")
    saveScreen("hand-4-handle-deep-bottom-margin")
    let ex4 = readExcerpt()
    print("HAND_STEP4 excerpt='\(ex4.prefix(40)) ... \(ex4.suffix(50))'")
    XCTAssertTrue(ex4.hasPrefix("Furthermore"), "STEP4 lost start of paragraph: '\(ex4.prefix(45))'")
    XCTAssertTrue(ex4.hasSuffix("buddy-bonding."), "STEP4 lost short last line or trailing period: '\(ex4.suffix(60))'")

    // 5. Tap blank area above paragraph to deselect cleanly.
    let blankAboveY = max(120, f.minY - 70)
    pt(f.minX + 24, blankAboveY).tap()
    XCTAssertTrue(endKnob.waitForNonExistence(timeout: 3), "Blank tap did not clear selection in Hand mode")
    XCTAssertFalse(bar.exists, "Toolbar remained visible after blank tap")

    // 6. Single-gesture continuous hold-and-drag in Hand / Drag mode:
    // Hold "Furthermore" (~0.65s) and WITHOUT lifting, drag all the way down into the white bottom blank margin!
    furthermorePt.press(
      forDuration: 0.65,
      thenDragTo: pt(f.maxX - 10, f.maxY + 65),
      withVelocity: .slow,
      thenHoldForDuration: 0.25
    )
    XCTAssertTrue(endKnob.waitForExistence(timeout: 5), "Single-gesture hold-and-drag into bottom blank margin dropped selection!")
    XCTAssertTrue(bar.waitForExistence(timeout: 5), "Toolbar missing after single-gesture hold-and-drag into bottom margin!")
    saveScreen("hand-5-continuous-hold-drag-bottom-margin")
    let ex6 = readExcerpt()
    print("HAND_STEP6 excerpt='\(ex6.prefix(40)) ... \(ex6.suffix(50))'")
    XCTAssertTrue(ex6.hasPrefix("Furthermore"), "STEP6 continuous drag lost start: '\(ex6.prefix(45))'")
    XCTAssertTrue(ex6.hasSuffix("buddy-bonding."), "STEP6 continuous drag missed last line or period: '\(ex6.suffix(60))'")
  }

  func testAdjustDraftPDFSelection() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    app.buttons["Text Excerpt"].tap()
    let heading = app.otherElements["Field notes"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 5))
    let start = heading.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5))
    let end = heading.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
    let first = app.descendants(matching: .any)["Start of selection"].firstMatch
    let last = app.descendants(matching: .any)["End of selection"].firstMatch
    XCTAssertTrue(last.waitForExistence(timeout: 5), app.debugDescription)
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    for wide in [!tablet, tablet] {
      device.orientation = wide ? .landscapeLeft : .portrait
      let aligned = NSPredicate { _, _ in
        guard (app.frame.width > app.frame.height) == wide, first.exists, last.exists else { return false }
        let line = heading.frame
        return abs(first.frame.midX - line.minX) < 8 && abs(last.frame.midX - line.maxX) < line.width * 0.15
      }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: aligned, object: app)], timeout: 6),
                     .completed, app.debugDescription)
    }
    XCTAssertTrue(first.isHittable && last.isHittable)
    let initialStart = first.frame.midX
    let span = last.frame.midX - initialStart
    XCTAssertGreaterThan(span, 80)
    func move(_ handle: XCUIElement, by fraction: CGFloat) {
      XCTAssertTrue(app.frame.contains(handle.frame))
      let point = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      point.press(forDuration: 0.1, thenDragTo: point.withOffset(CGVector(dx: span * fraction, dy: 0)),
                  withVelocity: .slow, thenHoldForDuration: 0.1)
    }
    move(last, by: -0.51)
    let newEnd = last.frame.midX
    XCTAssertLessThan(newEnd - initialStart, span * 0.65)
    XCTAssertEqual(first.frame.midX, initialStart, accuracy: 3)
    move(first, by: 0.18)
    XCTAssertGreaterThan(first.frame.midX, initialStart + 8)
    XCTAssertEqual(last.frame.midX, newEnd, accuracy: 3)
    let bar = app.scrollViews["PDF selection actions"].firstMatch
    XCTAssertTrue(bar.isHittable && app.frame.contains(bar.frame))
    XCTAssertFalse(app.buttons["Undo"].firstMatch.isEnabled)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Adjusted draft selection"
    shot.lifetime = .keepAlways
    add(shot)
    tapSelectionAction("Excerpt", in: app)
    let excerpt = app.textFields.matching(NSPredicate(format: "value MATCHES 'i?eld ?'")).firstMatch
    XCTAssertTrue(excerpt.waitForExistence(timeout: 5), app.debugDescription)
    app.buttons["Cancel"].firstMatch.tap()
    app.buttons["Capture area"].tap()
    XCTAssertTrue(last.waitForNonExistence(timeout: 5))
    XCTAssertFalse(first.exists || bar.exists)
  }

  func testSelectAreaInReader() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, original = device.orientation
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = tablet ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    let strip = app.scrollViews["PDF annotation tools"].firstMatch
    XCTAssertTrue(strip.waitForExistence(timeout: 6))
    let area = strip.buttons["Select Area"].firstMatch
    let contents = app.buttons["Table of contents"].firstMatch
    let initial = contents.frame
    func checkSelected() {
      let ready = NSPredicate { _, _ in
        area.exists && area.isSelected && strip.frame.insetBy(dx: -1, dy: -1).contains(area.frame)
      }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: app)], timeout: 6),
                     .completed, app.debugDescription)
      XCTAssertEqual(contents.frame, initial)
      XCTAssertFalse(app.otherElements["Page crop"].firstMatch.exists)
    }
    if tablet { area.tap() } else { notebookDocumentAction("Select Area", in: app) }
    checkSelected()
    let heading = app.otherElements["Field notes"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 5))
    // Begin inside the first word. The Mac selection includes its leading letters.
    let start = heading.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.5))
    let end = heading.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
    let bar = app.scrollViews["PDF selection actions"].firstMatch
    XCTAssertTrue(bar.waitForExistence(timeout: 5) && app.frame.contains(bar.frame))
    for label in ["Start of selection", "End of selection"] {
      let grip = app.descendants(matching: .any)[label].firstMatch
      XCTAssertTrue(grip.exists && app.frame.contains(grip.frame), label)
    }
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Select Area passage"
    shot.lifetime = .keepAlways
    add(shot)
    tapSelectionAction("Excerpt", in: app)
    let excerpt = app.textFields.matching(NSPredicate(format: "value BEGINSWITH 'Field note'")).firstMatch
    XCTAssertTrue(excerpt.waitForExistence(timeout: 5), app.debugDescription)
    app.buttons["Cancel"].firstMatch.tap()
    checkSelected()
    // Tap the displayed coordinates so XCTest cannot auto-scroll for us.
    tapVisibleCenter(strip.buttons["Text Box"].firstMatch, in: app)
    let box = app.otherElements["Text box surface"].firstMatch
    XCTAssertTrue(box.waitForExistence(timeout: 5))
    tapVisibleCenter(app.buttons["Select Area"].firstMatch, in: app)
    XCTAssertTrue(box.waitForNonExistence(timeout: 5))
    checkSelected()
    notebookDocumentAction("Hand / Drag", in: app)
    let hand = strip.buttons["Hand / Drag"].firstMatch
    XCTAssertTrue(hand.waitForExistence(timeout: 5) && hand.isSelected && strip.frame.insetBy(dx: -1, dy: -1).contains(hand.frame))
    XCTAssertFalse(area.isSelected)
    if !strip.frame.insetBy(dx: -1, dy: -1).contains(area.frame) {
      let swipe = app.coordinate(withNormalizedOffset: .zero).withOffset(
        CGVector(dx: strip.frame.maxX - app.frame.minX - 10, dy: contents.frame.midY - app.frame.minY))
      swipe.press(forDuration: 0.05, thenDragTo: swipe.withOffset(CGVector(dx: -strip.frame.width, dy: 0)))
    }
    XCTAssertTrue(strip.frame.insetBy(dx: -1, dy: -1).contains(area.frame))
    tapVisibleCenter(area, in: app)
    checkSelected()
  }

  func testPDFTextDragAndHand() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    let hand = app.buttons["Hand / Drag"].firstMatch
    let text = app.buttons["Text Excerpt"].firstMatch
    XCTAssertTrue(hand.waitForExistence(timeout: 6) && hand.isSelected)
    app.buttons["Capture area"].tap()
    XCTAssertTrue(app.otherElements["Page crop"].firstMatch.waitForExistence(timeout: 5))
    text.tap()
    XCTAssertTrue(text.isSelected && !hand.isSelected)
    XCTAssertFalse(app.otherElements["Page crop"].firstMatch.exists)
    XCTAssertTrue(app.buttons["Crop Excerpt"].firstMatch.isHittable)
    let heading = app.otherElements["Field notes"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
    let start = heading.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5))
    let end = heading.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0)
    let bar = app.scrollViews["PDF selection actions"].firstMatch
    XCTAssertTrue(bar.waitForExistence(timeout: 5) && app.frame.contains(bar.frame))
    let copy = bar.buttons["pdf-selection-Copy"].firstMatch
    let reuse = bar.buttons["pdf-selection-Use selection in card"].firstMatch
    let yellow = bar.buttons["pdf-selection-color-0"].firstMatch
    XCTAssertEqual(bar.frame.height, 44, accuracy: 1)
    XCTAssertGreaterThanOrEqual(yellow.frame.height, 44)
    XCTAssertGreaterThanOrEqual(yellow.frame.width, 28)
    XCTAssertTrue(copy.isHittable && bar.frame.contains(copy.frame))
    if app.frame.width >= 393 && yellow.frame.width < 44 {
      XCTAssertTrue(reuse.isHittable && bar.frame.contains(reuse.frame), app.debugDescription)
    }
    let knob = app.descendants(matching: .any)["End of selection"].firstMatch
    XCTAssertLessThanOrEqual(knob.frame.maxY, bar.frame.minY + 1)
    capture("Text tool selection")
    tapSelectionAction("Excerpt", in: app)
    let excerpt = app.textFields.matching(NSPredicate(format: "value CONTAINS 'ield note'")).firstMatch
    XCTAssertTrue(excerpt.waitForExistence(timeout: 5), app.debugDescription)
    app.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(bar.waitForExistence(timeout: 5))
    // Tap blank paper below the selected line to deselect the text, matching macOS.
    let blank = app.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(dx: heading.frame.minX + 16, dy: min(app.frame.maxY - 60, bar.frame.maxY + 60)))
    blank.tap()
    XCTAssertTrue(bar.waitForNonExistence(timeout: 5), app.debugDescription)
    XCTAssertFalse(knob.exists)
    XCTAssertTrue(text.isHittable)
    hand.tap()
    XCTAssertTrue(hand.isSelected && !text.isSelected)
    // Also verify native long-press text selection deselects on a blank-area tap.
    heading.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).press(forDuration: 1)
    XCTAssertTrue(bar.waitForExistence(timeout: 5), app.debugDescription)
    blank.tap()
    XCTAssertTrue(bar.waitForNonExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(hand.isHittable)
    let before = heading.frame
    let pan = heading.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
    pan.press(forDuration: 0.05, thenDragTo: pan.withOffset(CGVector(dx: 0, dy: -45)),
              withVelocity: .slow, thenHoldForDuration: 0.3)
    XCTAssertLessThan(heading.frame.minY, before.minY - 12)
    capture("Hand tool")
  }

  func testPDFSelectionActionsAtPassage() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleEndpointPassage"]
    app.launch()
    func tap(_ name: String) {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), name)
      XCTAssertTrue(item.isEnabled, name)
      tapVisibleCenter(item, in: app)
    }
    tap("book-Field notes")
    revealDocumentControlsIfNeeded(app)
    tap("Find")
    let find = pdfFindField(in: app)
    find.typeText("Active\n")
    let bar = app.scrollViews["PDF selection actions"].firstMatch
    let title = app.buttons["pdf-selection-As title"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertTrue(bar.exists && app.frame.contains(bar.frame))
    XCTAssertTrue(bar.frame.contains(title.frame))
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "PDF selection actions"
    shot.lifetime = .keepAlways
    add(shot)
    title.tap()
    notebookDocumentAction("Cards on this page", in: app)
    tapPresentedCard("Active, Recall the idea before checking your notes.", in: app)
    XCTAssertEqual(app.textViews["Title"].value as? String, "Active")
    tap("Cancel")
    tap("Undo")

    // Select a word by touch as well as by Find. The native handles and
    // word menu must leave the adjacent app controls usable.
    let text = app.otherElements.matching(NSPredicate(format: "label BEGINSWITH 'Use Review to'")).firstMatch
    XCTAssertTrue(text.waitForExistence(timeout: 6))
    text.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).press(forDuration: 1)
    let color = app.buttons["pdf-selection-color-1"].firstMatch
    XCTAssertTrue(bar.waitForExistence(timeout: 6))
    for _ in 0..<4 {
      if color.exists && color.isHittable && bar.frame.contains(color.frame) { break }
      bar.swipeLeft()
    }
    XCTAssertTrue(color.isHittable && bar.frame.contains(color.frame))
    color.tap()
    XCTAssertTrue(bar.waitForNonExistence(timeout: 5))
    tap("Undo")
    tap("Redo")
  }

  func testPassageToolbarExpandsAfterScrolling() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleEndpointPassage"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    notebookDocumentAction("Adjust Highlight", in: app)
    let row = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Legacy passage'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 6))
    row.tap()
    let bar = app.scrollViews["Saved PDF highlight actions"].firstMatch
    XCTAssertTrue(bar.waitForExistence(timeout: 5))
    let copy = bar.buttons["pdf-selection-Copy"].firstMatch
    let edit = bar.buttons["pdf-selection-Edit Note"].firstMatch
    let splitView = bar.buttons["pdf-selection-Split View"].firstMatch
    let remove = bar.buttons["pdf-selection-Delete Note"].firstMatch
    func visible(_ button: XCUIElement) -> Bool {
      button.exists && button.isHittable && bar.frame.contains(button.frame)
    }
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    XCTAssertTrue(visible(edit) && visible(splitView) && visible(copy))
    XCTAssertLessThanOrEqual(edit.frame.maxX, splitView.frame.minX)
    XCTAssertLessThan(edit.frame.midX, splitView.frame.midX)
    XCTAssertLessThanOrEqual(splitView.frame.maxX, copy.frame.minX)
    XCTAssertLessThan(splitView.frame.midX, copy.frame.midX)
    capture("Saved highlight floating toolbar")
    for _ in 0..<4 {
      if visible(remove) { break }
      bar.swipeLeft()
    }
    XCTAssertTrue(visible(remove), app.debugDescription)
    XCTAssertTrue(app.frame.contains(bar.frame))
    capture("Scrolled passage toolbar")
    if UIDevice.current.userInterfaceIdiom == .phone { device.orientation = .landscapeLeft }
    let collapse = app.buttons["Collapse study pane"].firstMatch
    if collapse.waitForExistence(timeout: 4) { tapVisibleCenter(collapse, in: app) }
    XCTAssertTrue(app.otherElements["document.reading"].firstMatch.waitForExistence(timeout: 5))
    let ready = NSPredicate { _, _ in bar.exists && visible(copy) && visible(remove) }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: app)], timeout: 6),
                   .completed, app.debugDescription)
    XCTAssertTrue(app.frame.contains(bar.frame))
    capture("Expanded passage toolbar")
    tapVisibleCenter(edit, in: app)
    XCTAssertTrue(app.textViews["Title"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textViews["Title"].value as? String, "Legacy passage")
    app.buttons["Cancel"].firstMatch.tap()
  }

  func testSavedPDFHighlightActions() {
    checkSavedPDFHighlightActions("-sampleEndpointPassage")
  }

  private func chooseSavedPassage(_ text: String, in app: XCUIApplication) {
    notebookDocumentAction("Adjust Highlight", in: app)
    let row = app.collectionViews.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 6))
    row.tap()
    XCTAssertTrue(app.scrollViews["Saved PDF highlight actions"].firstMatch.waitForExistence(timeout: 6))
  }

  func testPDFNoteMenuOwnsNotebookInput() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    device.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview", "-twoPassageNote"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseSavedPassage("Active recall", in: app)
    let strip = app.scrollViews["Saved PDF highlight actions"].firstMatch
    let menu = app.scrollViews["PDF note menu"].firstMatch
    let document = app.buttons["Document Options"].firstMatch
    let study = app.buttons["Notebook Settings"].firstMatch
    let toolbar = UIDevice.current.userInterfaceIdiom == .pad ? study : document
    let button = toolbar.frame
    let divider = app.descendants(matching: .any)["Resize panes"].firstMatch
    let grip = divider.exists ? divider.frame : .null
    let outside = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: button.midX, dy: button.midY))
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func open() {
      tapSelectionAction("More Note Actions", in: app, toolbar: "Saved PDF highlight actions")
      XCTAssertTrue(menu.waitForExistence(timeout: 5))
      XCTAssertTrue(app.frame.contains(menu.frame))
      XCTAssertFalse(menu.frame.intersects(grip))
      XCTAssertGreaterThanOrEqual(menu.frame.minY, button.maxY)
    }
    open()
    // The dismissal tap must not also activate a button in either pane.
    outside.tap()
    XCTAssertTrue(menu.waitForNonExistence(timeout: 3))
    XCTAssertTrue(strip.waitForExistence(timeout: 4))
    XCTAssertFalse(toolbar.isSelected)
    capture("PDF note after outside tap")
    open()
    device.orientation = .landscapeLeft
    XCTAssertTrue(menu.waitForExistence(timeout: 4))
    XCTAssertTrue(app.frame.contains(menu.frame))
    let landscapeMenu = menu.frame
    capture("PDF note landscape")
    app.typeKey(.command, modifierFlags: [])
    app.typeKey("4", modifierFlags: .command)
    XCTAssertTrue(menu.exists)
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(menu.waitForNonExistence(timeout: 4))
    XCTAssertTrue(strip.waitForExistence(timeout: 4))
    XCTAssertTrue(document.exists)
    if divider.exists { XCTAssertFalse(landscapeMenu.intersects(divider.frame)) }
    XCTAssertGreaterThanOrEqual(landscapeMenu.minY, app.buttons["Document tab Field notes"].firstMatch.frame.maxY)
    XCTAssertLessThanOrEqual(landscapeMenu.maxX, document.frame.maxX + 4)
    app.typeKey("4", modifierFlags: .command)
    XCTAssertTrue(document.waitForNonExistence(timeout: 5))
    XCTAssertTrue(study.waitForExistence(timeout: 5))
  }

  func testSavedPDFNoteMenu() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview", "-twoPassageNote"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    let strip = app.scrollViews["Saved PDF highlight actions"].firstMatch
    let menu = app.scrollViews["PDF note menu"].firstMatch
    func open(single: Bool = false, pointer: Bool = false, clearSelection: Bool = false) {
      let divider = app.descendants(matching: .any)["Resize panes"].firstMatch
      let grip = divider.exists ? divider.frame : .null
      if pointer {
        let start = app.descendants(matching: .any)["Start of highlight"].firstMatch.frame
        let end = app.descendants(matching: .any)["End of highlight"].firstMatch.frame
        let point = app.coordinate(withNormalizedOffset: .zero).withOffset(
          CGVector(dx: (start.midX + end.midX) / 2, dy: (start.midY + end.midY) / 2))
        if clearSelection {
          point.withOffset(CGVector(dx: 0, dy: -90)).tap()
          XCTAssertTrue(strip.waitForNonExistence(timeout: 4))
        }
        point.rightClick()
      } else {
        tapSelectionAction("More Note Actions", in: app, toolbar: "Saved PDF highlight actions")
      }
      XCTAssertTrue(menu.waitForExistence(timeout: 6))
      XCTAssertFalse(strip.exists)
      XCTAssertTrue(app.frame.contains(menu.frame))
      XCTAssertFalse(menu.frame.intersects(grip))
      let actions = ["Copy Note Content", "Copy Note Title", "Edit Note"] +
        (single ? [] : ["Delete Excerpt Segment"]) + ["Delete Note"]
      XCTAssertEqual(menu.buttons.allElementsBoundByIndex.map(\.label), actions)
      for item in menu.buttons.allElementsBoundByIndex {
        // Accessibility can report a 44-point row as 43.99999999999994.
        XCTAssertGreaterThanOrEqual(item.frame.height, 44 - 0.001, item.label)
        XCTAssertTrue(menu.frame.insetBy(dx: -1, dy: -1).contains(item.frame), item.label)
      }
    }
    func action(_ name: String) {
      menu.buttons[name].tap()
      XCTAssertTrue(menu.waitForNonExistence(timeout: 4))
    }
    chooseSavedPassage("Active recall", in: app)
    open()
    let capture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    capture.name = "PDF saved note menu"
    capture.lifetime = .keepAlways
    add(capture)
    action("Copy Note Title")
    open(pointer: UIDevice.current.userInterfaceIdiom == .pad, clearSelection: true)
    action("Edit Note")
    let title = app.textViews["Title"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 6))
    XCTAssertEqual(title.value as? String, "Practice title")
    app.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    chooseSavedPassage("Active recall", in: app)
    open()
    action("Delete Note")
    XCTAssertTrue(app.alerts["Delete this card?"].waitForExistence(timeout: 5))
    app.alerts.buttons["Cancel"].tap()
    open(pointer: UIDevice.current.userInterfaceIdiom == .pad)
    action("Delete Excerpt Segment")
    XCTAssertTrue(app.alerts["Delete this passage?"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.alerts.staticTexts["Active recall"].exists)
    app.alerts.buttons["Delete passage"].tap()
    XCTAssertTrue(strip.waitForNonExistence(timeout: 5))
    chooseSavedPassage("Field notes", in: app)
    open(single: true)
    action("Copy Note Content")
    app.buttons["Undo"].firstMatch.tap()
    chooseSavedPassage("Active recall", in: app)
    open()
    // A tap on the PDF outside the menu should restore the passage controls.
    let frame = menu.frame
    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.minY - 24)).tap()
    XCTAssertTrue(menu.waitForNonExistence(timeout: 4))
    XCTAssertTrue(strip.waitForExistence(timeout: 4))
  }

  func testSavedPageQuoteActions() {
    checkSavedPDFHighlightActions("-samplePageQuote")
  }

  func testImportedImageQuoteActions() {
    checkSavedPDFHighlightActions("-sampleNativeRecovery")
  }

  func testPDFImageSelectionKeepsOverviewClear() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleNativeRecovery", "-freeformMap", "NO",
                           "-stackNotebookPanes", "NO", "-notebookHeightFraction", "0.5"]
    app.launch()
    let folder = app.buttons["folder-Notebook"]
    XCTAssertTrue(folder.waitForExistence(timeout: 12))
    folder.tap()
    let book = app.buttons["book-Field notes"]
    XCTAssertTrue(book.wait(for: \.isHittable, toEqual: true, timeout: 10))
    book.tap()
    chooseStudyMode("Map", in: app)
    if !app.buttons["Document Options"].exists { notebookSetting("Show document", in: app) }
    XCTAssertTrue(app.buttons["Document Options"].waitForExistence(timeout: 5))
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let overview = app.descendants(matching: .any)["Map overview"].firstMatch
    let show = app.buttons["Show Overview Window"].firstMatch
    XCTAssertTrue(overview.waitForExistence(timeout: 6))
    let expanded = overview.frame
    app.buttons["Map zoom percentage"].firstMatch.tap()
    notebookDocumentAction("Adjust Highlight", in: app)
    let row = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Archive card'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 6))
    row.tap()
    let card = canvas.buttons["Archive card"].firstMatch
    XCTAssertTrue(card.wait(for: \.isSelected, toEqual: true, timeout: 6))
    XCTAssertTrue(canvas.frame.insetBy(dx: -1, dy: -1).contains(card.frame),
                  "PDF selection \(card.frame) outside map \(canvas.frame)")
    XCTAssertFalse(app.buttons["Edit selected card"].exists)
    let link = app.buttons["Card row Link"].firstMatch
    XCTAssertTrue(link.waitForExistence(timeout: 4))
    XCTAssertTrue(app.scrollViews["Saved PDF highlight actions"].exists)
    func surface() -> CGRect { card.frame.union(link.frame) }
    let layer = app.buttons["Mind maps"].firstMatch.frame
    let paper = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: layer.minX - 32, dy: layer.midY))
    // The paper has half a viewport of scroll margin. In a tall pane
    // this short branch cannot reach the corner, even at the scroll limit.
    let stacked = app.descendants(matching: .any)["divider.stacked"].firstMatch.exists
    if stacked && !expanded.intersects(surface()) {
      XCTAssertTrue(overview.exists)
      let delta = CGVector(dx: max(0, expanded.minX + 32 - surface().maxX),
                           dy: expanded.minY + 22 - surface().maxY)
      paper.press(forDuration: 0.1, thenDragTo: paper.withOffset(delta),
                  withVelocity: .slow, thenHoldForDuration: 0.4)
    }
    let before = card.frame
    XCTAssertEqual(expanded.intersects(surface()), stacked, "Card \(surface()), overview \(expanded)")
    let panel = stacked ? show : overview
    XCTAssertTrue(panel.waitForExistence(timeout: 4))
    XCTAssertTrue(canvas.frame.contains(panel.frame))
    XCTAssertFalse(panel.frame.intersects(surface()))
    XCTAssertTrue(link.isHittable && canvas.frame.contains(link.frame))
    XCTAssertTrue(card.isSelected)
    captureNotebookShelf("Image selected from PDF")
    paper.tap()
    XCTAssertTrue(card.wait(for: \.isSelected, toEqual: false, timeout: 4))
    XCTAssertFalse(link.exists)
    XCTAssertTrue(overview.waitForExistence(timeout: 4))
    XCTAssertEqual(card.frame.midY, before.midY, accuracy: 2)
    XCTAssertEqual(card.frame.midX, before.midX, accuracy: 2)

    // The same image selected on the map also needs its floating toolbar.
    card.tap()
    checkLinkedCardActions(in: app, capture: "Image card actions in split")
    let controls = app.buttons["New sibling"].firstMatch.frame.union(app.buttons["Delete note"].firstMatch.frame)
    for name in ["Mind maps", "map.mode.select", "Zoom out", "Fit map"] {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.isHittable, name)
      XCTAssertFalse(controls.intersects(button.frame), "\(name) \(button.frame) under toolbar \(controls)")
    }
    let picker = app.buttons["Mind maps"].firstMatch
    picker.tap()
    let choices = app.descendants(matching: .any)["Map layer choices"].firstMatch
    XCTAssertTrue(choices.waitForExistence(timeout: 4))
    XCTAssertTrue(canvas.frame.insetBy(dx: -1, dy: -1).contains(choices.frame))
    captureNotebookShelf("Image card layer choices")
    picker.tap()
    XCTAssertTrue(choices.waitForNonExistence(timeout: 4))
  }

  private func checkSavedPDFHighlightActions(_ fixture: String) {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", fixture]
    app.launch()
    let image = fixture == "-sampleNativeRecovery"
    if image {
      let folder = app.buttons["folder-Notebook"]
      XCTAssertTrue(folder.waitForExistence(timeout: 12))
      folder.tap()
    }
    let book = app.buttons["book-Field notes"]
    XCTAssertTrue(book.wait(for: \.isHittable, toEqual: true, timeout: 15))
    book.tap()
    notebookDocumentAction("Adjust Highlight", in: app)
    let row = app.collectionViews.buttons.matching(
      NSPredicate(format: "label BEGINSWITH %@", image ? "Archive card" : "Legacy passage")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 6))
    row.tap()
    let bar = app.scrollViews["Saved PDF highlight actions"]
    XCTAssertTrue(bar.waitForExistence(timeout: 6))
    if fixture == "-samplePageQuote" || image {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = image ? "Recovered image passage" : "Recovered page quote"
      shot.lifetime = .keepAlways
      add(shot)
    }
    let start = app.descendants(matching: .any)["Start of highlight"].firstMatch.frame
    let end = app.descendants(matching: .any)["End of highlight"].firstMatch.frame
    let center = app.coordinate(withNormalizedOffset: .zero).withOffset(
      CGVector(dx: (start.midX + end.midX) / 2, dy: (start.midY + end.midY) / 2))
    center.tap()
    XCTAssertTrue(bar.exists)
    let color = bar.buttons["pdf-selection-color-2"]
    for _ in 0..<4 {
      if color.exists && bar.frame.contains(color.frame) { break }
      bar.swipeLeft()
    }
    XCTAssertTrue(color.isHittable)
    color.tap()
    XCTAssertTrue(color.isSelected)
    XCTAssertFalse(bar.buttons["pdf-selection-Add to comments"].exists)
    XCTAssertTrue(bar.buttons["pdf-selection-Add Comment"].exists)
    if image {
      let edit = bar.buttons["pdf-selection-Edit Note"]
      for _ in 0..<4 {
        if edit.exists && edit.isHittable && bar.frame.contains(edit.frame) { break }
        bar.swipeRight()
      }
      tapVisibleCenter(edit, in: app)
      let preview = app.collectionViews["cardEditor.form"].images["Image excerpt"].firstMatch
      XCTAssertTrue(preview.waitForExistence(timeout: 8))
      XCTAssertTrue(app.frame.contains(preview.frame))
      return
    }
    bar.buttons["pdf-selection-As title"].tap()
    notebookDocumentAction("Cards on this page", in: app)
    let edited = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Active recall'")).firstMatch
    XCTAssertTrue(edited.waitForExistence(timeout: 6))
    // The trailing area of a wide row must also open the card.
    edited.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    XCTAssertTrue(app.textViews["Title"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textViews["Title"].value as? String, "Active recall")
  }

  func testDragHighlightBoundary() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleEndpointPassage"]
    app.launch()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    func command(_ label: String) { notebookDocumentAction(label, in: app) }
    tap("book-Field notes")
    command("Adjust Highlight")
    let row = app.collectionViews.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Legacy passage'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 6))
    row.tap()
    let first = app.descendants(matching: .any)["Start of highlight"].firstMatch
    let last = app.descendants(matching: .any)["End of highlight"].firstMatch
    XCTAssertTrue(last.waitForExistence(timeout: 6))
    XCTAssertTrue(first.isHittable && last.isHittable)
    XCTAssertTrue(app.frame.contains(first.frame) && app.frame.contains(last.frame))
    let distance = last.frame.midX - first.frame.midX
    XCTAssertGreaterThan(distance, 40)
    let knob = last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    knob.press(forDuration: 0.25, thenDragTo: knob.withOffset(CGVector(dx: -distance * 0.49, dy: 0)))
    XCTAssertLessThan(last.frame.midX - first.frame.midX, distance * 0.85)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Adjusted PDF highlight"
    shot.lifetime = .keepAlways
    add(shot)
    command("Undo Update Highlight")
    XCTAssertEqual(last.frame.midX - first.frame.midX, distance, accuracy: 3)
    command("Redo Update Highlight")
    // After Redo, AX can report a hit point of (-1, -1) for the visible
    // toolbar. Exercise the same measured touch path as Undo and Redo.
    let back = app.buttons["Back"].firstMatch
    XCTAssertTrue(back.waitForExistence(timeout: 5) && back.isEnabled)
    tapVisibleCenter(back, in: app)
    tap("book-Field notes")
    command("Adjust Highlight")
    XCTAssertTrue(row.waitForExistence(timeout: 6))
    XCTAssertTrue(row.label.contains("Active"), row.label)
    XCTAssertFalse(row.label.contains("Active recall"), row.label)
    row.tap()
    XCTAssertTrue(first.waitForExistence(timeout: 6))
    let shortRange = last.frame.midX - first.frame.midX
    let leading = first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    leading.press(forDuration: 0.25, thenDragTo: leading.withOffset(CGVector(dx: shortRange * 0.40, dy: 0)))
    XCTAssertLessThan(last.frame.midX - first.frame.midX, shortRange * 0.85)
    command("Undo Update Highlight")
    XCTAssertEqual(last.frame.midX - first.frame.midX, shortRange, accuracy: 3)
  }

  func testEndpointOnlyImportedPassage() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleEndpointPassage"]
    app.launch()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    tap("book-Field notes")
    revealDocumentControlsIfNeeded(app)
    tap("Find")
    let search = pdfFindField(in: app)
    search.typeText("Active\n")
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5))
    notebookDocumentAction("Emphasize", in: app)
    tap("Undo")
    tap("Redo")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Recovered endpoint highlight"
    shot.lifetime = .keepAlways
    add(shot)
    notebookDocumentAction("Cards on this page", in: app)
    tapPresentedCard("Legacy passage, Recall the idea before checking your notes.", in: app)
    XCTAssertTrue(app.textViews["Title"].waitForExistence(timeout: 6))
    tap("Cancel")
  }

  func testPDFPassageEmphasis() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let orientation = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = orientation.isValidInterfaceOrientation ? orientation : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'")).firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    book.tap()
    revealDocumentControlsIfNeeded(app)
    tap("Find")
    let search = pdfFindField(in: app)
    search.typeText("Field notes\n")
    tapSelectionAction("Excerpt", in: app)
    app.textViews["Title"].tap()
    app.textViews["Title"].typeText("Evidence supports the main idea")
    tap("Save")
    func findField() {
      // After undoing a deletion XCTest may try to scroll the stationary
      // Find field. Tap its visible center and verify the actual query.
      tapVisibleCenter(search, in: app)
      let value = search.value as? String ?? ""
      search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count) + "Field\n")
      XCTAssertEqual(search.value as? String, "Field")
    }
    func command(_ label: String) { notebookDocumentAction(label, in: app) }
    findField()
    command("Emphasize")
    command("Undo Emphasize")
    command("Redo Emphasize")
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "PDF passage emphasis"
    shot.lifetime = .keepAlways
    add(shot)
    let heading = app.otherElements.matching(NSPredicate(format: "label == 'Field notes'")).firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
    heading.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 1)).tap()
    let strip = app.scrollViews["PDF emphasis actions"]
    XCTAssertTrue(strip.waitForExistence(timeout: 4), app.debugDescription)
    let research = strip.buttons["Research"]
    XCTAssertEqual(research.value as? String, "Field")
    XCTAssertTrue(app.frame.contains(strip.frame) && strip.frame.contains(research.frame))
    let selected = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    selected.name = "Emphasis actions at dotted line"
    selected.lifetime = .keepAlways
    add(selected)
    strip.buttons["Delete Emphasis"].tap()
    XCTAssertTrue(strip.waitForNonExistence(timeout: 5))
    command("Undo Delete Emphasis")
    findField()
    command("Emphasize")
    tap("Delete Emphasis in Evidence")
    command("Undo Delete Emphasis")
    chooseStudyMode("Map", in: app)
    let card = app.buttons["Evidence supports the main idea"].firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 6))
    tapVisibleCenter(app.buttons["Map zoom percentage"], in: app)
    XCTAssertEqual(card.frame.width, 220, accuracy: 2)
    let map = XCTAttachment(screenshot: app.screenshot())
    map.name = "Emphasized MindMap card"
    map.lifetime = .keepAlways
    add(map)
  }

  func testLongExcerptInCardEditor() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    app.launchArguments = ["-isolatedStudyTest", "-sampleLongExcerpt"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    app.buttons["Tide readings"].firstMatch.tap()
    openSelectedEditor(app)
    let form = app.collectionViews["cardEditor.form"].firstMatch
    let preview = form.staticTexts["cardEditor.excerpt"].firstMatch
    let passages = form.buttons["Passages"].firstMatch
    XCTAssertTrue(passages.waitForExistence(timeout: 5))
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Long excerpt"
    shot.lifetime = .keepAlways
    add(shot)
    XCTAssertTrue(preview.exists)
    XCTAssertTrue(preview.label.hasPrefix("At low tide"))
    XCTAssertTrue(preview.label.hasSuffix("at sunset."))
    XCTAssertGreaterThan(preview.frame.height, 6 * 14)
    XCTAssertTrue(form.frame.contains(preview.frame))
    XCTAssertGreaterThanOrEqual(passages.frame.height, 44)
    XCTAssertTrue(form.frame.contains(passages.frame))
    XCTAssertLessThanOrEqual(passages.frame.maxY, preview.frame.minY)
    let saved = preview.label
    passages.tap()
    app.buttons["Move down"].firstMatch.tap()
    app.buttons["Done"].tap()
    XCTAssertTrue(preview.waitForExistence(timeout: 5))
    XCTAssertTrue(preview.label.hasPrefix("By noon"))
    XCTAssertTrue(preview.label.hasSuffix("offshore."))
    app.buttons["Cancel"].tap()
    openSelectedEditor(app)
    XCTAssertEqual(preview.label, saved)
  }

  func testPassages() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + app.debugDescription)
      if !button.isHittable { app.swipeUp() }
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'")).firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    book.tap()
    revealDocumentControlsIfNeeded(app)
    tap("Find")
    let search = pdfFindField(in: app)
    search.typeText("Field notes\n")
    tapSelectionAction("Excerpt", in: app)
    app.textViews["Title"].tap()
    app.textViews["Title"].typeText("Evidence supports the main idea")
    tap("Save")
    search.tap()
    let value = search.value as? String ?? ""
    search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count) + "Active recall\n")
    tapSelectionAction("Use selection in card", in: app)
    tapPresentedCard("Evidence supports the main idea", in: app)
    tapCardEditorButton("Passages", in: app)
    tap("Move down")
    tap("Save and read page 1")
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 6))
    chooseStudyMode("Outline", in: app)
    tap("Evidence supports the main idea")
    openSelectedEditor(app)
    tapCardEditorButton("Passages", in: app)
    tap("Remove passage")
    XCTAssertFalse(app.buttons["Save and read page 2"].exists)
    tap("Done")
    tap("Cancel")
    tap("Evidence supports the main idea")
    openSelectedEditor(app)
    tapCardEditorButton("Passages", in: app)
    tap("Save and read page 2")
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 6))
    notebookDocumentAction("Cards on this page", in: app)
    tapPresentedCard("Evidence supports the main idea", in: app)
    tapCardEditorButton("Passages", in: app)
    tap("Remove passage")
    tap("Done")
    tap("Save")
    chooseStudyMode("Outline", in: app)
    tap("Evidence supports the main idea")
    openSelectedEditor(app)
    tapCardEditorButton("Passages", in: app)
    XCTAssertTrue(app.buttons["Save and read page 1"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Save and read page 2"].exists)
  }
}

extension MobileTests {
  func testNotebookDividerAndEdgeRestore() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(grip.waitForExistence(timeout: 6))
    if grip.identifier == "divider.stacked" { notebookSetting("Place panes side by side", in: app) }
    let document = app.buttons["Collapse document"].firstMatch
    let study = app.buttons["Collapse study pane"].firstMatch
    let restore = app.buttons["Restore Split View"].firstMatch
    let tab = app.buttons["Document tab Field notes"]
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func checkTarget(_ item: XCUIElement) {
      XCTAssertTrue(item.isHittable && app.frame.contains(item.frame), item.debugDescription)
      XCTAssertGreaterThanOrEqual(item.frame.width, 43.9)
      XCTAssertGreaterThanOrEqual(item.frame.height, 43.9)
    }
    func checkSplit(_ x: CGFloat) {
      XCTAssertTrue(grip.waitForExistence(timeout: 4))
      XCTAssertEqual(grip.identifier, "divider.sideBySide")
      XCTAssertEqual(grip.frame.midX, x, accuracy: 2)
      for control in [grip, study, document] { checkTarget(control) }
      XCTAssertFalse(study.frame.intersects(document.frame))
      XCTAssertEqual(document.frame.midY, grip.frame.midY, accuracy: 1)
      XCTAssertEqual(study.frame.midY, grip.frame.midY, accuracy: 1)
      XCTAssertEqual(abs(study.frame.midX - grip.frame.midX), 28, accuracy: 1)
      XCTAssertEqual(abs(document.frame.midX - grip.frame.midX), 28, accuracy: 1)
      XCTAssertEqual(study.frame.midX < document.frame.midX, canvas.frame.midX < tab.frame.midX)
      if app.frame.height > 600 {
        let top = app.descendants(matching: .any)["document.toolbar"].firstMatch.frame.minY
        XCTAssertEqual(grip.frame.midY, top + (app.frame.maxY - top) * 0.74, accuracy: 22)
      }
    }
    func center(_ item: XCUIElement) -> XCUICoordinate {
      item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }
    grip.doubleTap()
    let originalX = grip.frame.midX
    checkSplit(originalX)
    XCTAssertEqual(tab.frame.height, 32, accuracy: 0.5)
    let pane = app.otherElements["document.pane"].firstMatch
    XCTAssertEqual(pane.frame.minY, app.frame.minY, accuracy: 1)
    XCTAssertEqual(pane.frame.maxY, app.frame.maxY, accuracy: 1)
    capture("Notebook divider")
    let arrow = center(grip).withOffset(CGVector(dx: 14, dy: 0))
    arrow.press(forDuration: 0.15, thenDragTo: arrow.withOffset(CGVector(dx: 35, dy: 0)))
    let moved = grip.frame.midX
    XCTAssertGreaterThan(moved, originalX + 18)
    checkSplit(moved)
    let direction: CGFloat = study.frame.midX < moved ? -1 : 1
    center(grip).withOffset(CGVector(dx: 14 * direction, dy: 0)).tap()
    XCTAssertTrue(tab.waitForNonExistence(timeout: 4))
    XCTAssertFalse(canvas.exists)
    // Document-only view hides the edge restore pill to avoid distraction.
    XCTAssertFalse(restore.exists)
    capture("Document edge restore")
    revealDocumentControlsIfNeeded(app)
    chooseStudyMode("Map", in: app)
    checkSplit(moved)
    center(grip).withOffset(CGVector(dx: -14 * direction, dy: 0)).tap()
    XCTAssertTrue(restore.waitForExistence(timeout: 4))
    XCTAssertTrue(canvas.exists && !tab.exists)
    checkTarget(restore)
    XCTAssertEqual(restore.frame.midX < moved, direction > 0)
    capture("Map edge restore")
    let edge = center(restore)
    edge.press(forDuration: 0.15, thenDragTo: edge.withOffset(CGVector(dx: 65 * direction, dy: 0)))
    checkSplit(moved)
    grip.doubleTap()
    checkSplit(originalX)
    notebookSetting("Swap panes", in: app)
    checkSplit(originalX)
    tapVisibleCenter(document, in: app)
    XCTAssertTrue(restore.waitForExistence(timeout: 4))
    XCTAssertTrue(canvas.exists && !tab.exists)
    XCTAssertEqual(restore.frame.midX < originalX, direction < 0)
    restore.tap()
    checkSplit(originalX)
    notebookSetting("Swap panes", in: app)
    checkSplit(originalX)
  }

  func testWorkspace() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    // Both destinations need room for two 230-point panes in this test.
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleAnnotations"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), label + app.debugDescription)
      let panel = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch
      let row = panel.buttons[label].firstMatch
      if row.exists {
        // Rows in a short, scrolled panel can be clipped inside the app frame.
        row.tap()
      } else {
        tapVisibleCenter(button, in: app)
      }
    }
    let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Annotated sample,'")).firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 10))
    book.tap()
    notebookDocumentAction("Import PDF highlights", in: app)
    tap("Import")
    chooseStudyMode("Map", in: app)
    notebookSetting("Split View (2-View)", in: app)
    let wide = app.frame.width >= 641
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(grip.waitForExistence(timeout: 5), app.debugDescription)
    let collapse = app.buttons["Collapse document"]
    if wide && grip.identifier == "divider.stacked" {
      openNotebookActions(app)
      tap("Place panes side by side")
      XCTAssertEqual(grip.identifier, "divider.sideBySide")
      XCTAssertEqual(collapse.frame.midY, grip.frame.midY, accuracy: 2)
    }
    grip.doubleTap()
    let initial = grip.frame
    XCTAssertTrue(app.frame.contains(initial))
    XCTAssertEqual(grip.identifier, wide ? "divider.sideBySide" : "divider.stacked")
    let start = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: wide ? 35 : 0, dy: wide ? 0 : 45)))
    func position(_ frame: CGRect) -> CGFloat { wide ? frame.midX : frame.midY }
    let resized = position(grip.frame)
    XCTAssertGreaterThan(resized, position(initial) + 20)
    let find = app.buttons["Find"]
    let map = app.buttons["Toggle Outline"]
    func captureLayout(_ name: String) {
      let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    let toolsOnLeft = find.frame.midX < map.frame.midX
    openNotebookActions(app)
    tap("Swap panes")
    let mirrored = 2 * position(initial) - resized
    let swapped = NSPredicate { _, _ in abs(position(grip.frame) - mirrored) <= 3 }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: swapped, object: app)], timeout: 4),
                   .completed, grip.debugDescription)
    captureLayout("After pane swap")
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in find.isHittable }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, find.debugDescription)
    tapVisibleCenter(find, in: app)
    XCTAssertTrue(app.textFields["Find in PDF"].waitForExistence(timeout: 4), app.debugDescription)
    tap("Close PDF Find")
    if wide {
      XCTAssertNotEqual(find.frame.midX < map.frame.midX, toolsOnLeft)
      tap("Document Options")
      let continuous = app.buttons["Continuous Scroll"]
      XCTAssertTrue(continuous.waitForExistence(timeout: 4))
      XCTAssertTrue(app.frame.contains(continuous.frame))
      let pane = app.descendants(matching: .any)["document.toolbar"].firstMatch.frame
      let panel = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch.frame
      XCTAssertGreaterThanOrEqual(panel.minX, pane.minX)
      XCTAssertLessThanOrEqual(panel.maxX, pane.maxX)
      captureLayout("Swapped document options")
      continuous.tap()
      XCTAssertTrue(continuous.waitForNonExistence(timeout: 3))
      captureLayout("Swapped panes")
    }
    openNotebookActions(app)
    captureLayout("Settings after swap")
    tap("Swap panes")
    let restored = NSPredicate { _, _ in abs(position(grip.frame) - resized) <= 3 }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restored, object: app)], timeout: 4),
                   .completed, grip.debugDescription)
    tap("Fit map")
    if !app.buttons["100%"].exists {
      app.buttons.matching(NSPredicate(format: "label ENDSWITH '%'")).firstMatch.tap()
    }
    tap("Zoom out")
    openNotebookActions(app)
    tap("Hide document")
    XCTAssertFalse(grip.exists)
    XCTAssertFalse(app.buttons["Find"].exists, app.debugDescription)
    chooseStudyMode("Read", in: app)
    XCTAssertTrue(app.buttons["Find"].waitForExistence(timeout: 4))
    XCTAssertFalse(app.buttons["Zoom in"].exists, app.debugDescription)
    chooseStudyMode("Map", in: app)
    XCTAssertTrue(app.buttons["83%"].waitForExistence(timeout: 4))
    if !grip.exists { notebookSetting("Show document", in: app) }
    XCTAssertEqual(position(grip.frame), resized, accuracy: 3)
    if wide {
      openNotebookActions(app)
      tap("Stack panes")
      let collapse = app.buttons["Collapse document"]
      XCTAssertTrue(collapse.waitForExistence(timeout: 4))
      XCTAssertEqual(collapse.frame.midY, grip.frame.midY, accuracy: 2)
      XCTAssertEqual(grip.identifier, "divider.stacked")
      XCTAssertEqual(abs(collapse.frame.midX - grip.frame.midX), 28, accuracy: 1)
      openNotebookActions(app)
      tap("Place panes side by side")
      XCTAssertEqual(position(grip.frame), resized, accuracy: 3)
    }
    notebookSetting("Outline", in: app)
    XCTAssertTrue(app.textFields["Search cards and tags"].waitForExistence(timeout: 5))
    XCTAssertEqual(position(grip.frame), resized, accuracy: 3)
    grip.doubleTap()
    let equalPanes = NSPredicate { _, _ in abs(position(grip.frame) - position(initial)) <= 3 }
    expectation(for: equalPanes, evaluatedWith: grip)
    waitForExpectations(timeout: 4)
    openNotebookActions(app)
    tap("Hide document")
    let field = app.textFields["Search cards and tags"]
    XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
    field.tap()
    field.typeText("recall\n")
    chooseStudyMode("Read", in: app)
    chooseStudyMode("Outline", in: app)
    XCTAssertEqual(field.value as? String, "recall")
    tap("Active recall")
    openSelectedEditor(app)
    tap("Cancel")
  }
}

extension MobileTests {
  func testImageRecognition() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + app.debugDescription)
      if !button.isHittable { app.swipeUp() }
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'"))
      .firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    book.tap()
    revealDocumentControlsIfNeeded(app)
    tap("Crop Excerpt")
    tap("Select whole page")
    tap("Recognize text")
    let again = app.buttons["Recognize again"]
    XCTAssertTrue(again.waitForExistence(timeout: 60), app.debugDescription)
    let field = app.descendants(matching: .any)["Recognized text"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(
      (field.value as? String ?? "").localizedCaseInsensitiveContains("notes"), app.debugDescription
    )
    field.tap()
    field.typeText(" proofreadscan ")
    tap("Recognize again")
    XCTAssertTrue(app.alerts["Replace your edits?"].waitForExistence(timeout: 5))
    tap("Keep edits")
    XCTAssertTrue((field.value as? String ?? "").contains("proofreadscan"))
    tap("Save")
    tap("Image · Page 1")
    openSelectedEditor(app)
    XCTAssertTrue(app.images["Image excerpt"].waitForExistence(timeout: 5))
    tap("Recognize Text (OCR)")
    XCTAssertTrue(again.waitForExistence(timeout: 60))
    tap("Replace")
    tap("Apply")
    tap("Cancel")
    let search = app.textFields["Search cards and tags"]
    search.tap()
    search.typeText("proofreadscan\n")
    tap("Image · Page 1")
    openSelectedEditor(app)
    // Scope the query to the sheet so the outline's thumbnail cannot pass it.
    let form = app.collectionViews["cardEditor.form"].firstMatch
    let previews = form.images.matching(NSPredicate(format: "label == 'Image excerpt'"))
    func editorImage() -> CGRect? {
      previews.allElementsBoundByIndex.map(\.frame).first { $0.height > 100 }
    }
    let loaded = NSPredicate { _, _ in editorImage() != nil }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: loaded, object: app)],
                                  timeout: 8), .completed)
    guard let initial = editorImage() else { return XCTFail("Missing editor preview") }
    let excerpt = form.descendants(matching: .any)["cardEditor.excerptInput"].firstMatch
    XCTAssertTrue(excerpt.waitForExistence(timeout: 4))
    XCTAssertTrue((excerpt.value as? String)?.contains("proofreadscan") == true)
    XCTAssertTrue(form.frame.contains(initial))
    XCTAssertTrue(form.frame.contains(excerpt.frame))
    XCTAssertLessThanOrEqual(initial.maxY, excerpt.frame.minY)
    func capturePreview(_ title: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = title
      shot.lifetime = .keepAlways
      add(shot)
    }
    capturePreview("Filtered scan on open")
    let deadline = Date().addingTimeInterval(3)
    repeat {
      XCTAssertFalse(app.staticTexts["Image unavailable"].exists)
      XCTAssertEqual(editorImage(), initial, "The image row collapsed or moved while idle")
    } while Date() < deadline
    capturePreview("Filtered scan after three seconds")
    let expand = form.buttons["Expand image"].firstMatch
    XCTAssertTrue(expand.isHittable && form.frame.contains(expand.frame))
    XCTAssertGreaterThanOrEqual(expand.frame.width, 44)
    XCTAssertGreaterThanOrEqual(expand.frame.height, 44)
    expand.tap()
    let collapse = form.buttons["Collapse image"].firstMatch
    XCTAssertTrue(collapse.waitForExistence(timeout: 4) && form.frame.contains(collapse.frame))
    XCTAssertGreaterThan(editorImage()?.height ?? 0, initial.height * 2)
    capturePreview("Expanded scan")
    collapse.tap()
    XCTAssertTrue(expand.waitForExistence(timeout: 4))
    XCTAssertEqual(editorImage(), initial)
    XCTAssertTrue((excerpt.value as? String)?.contains("proofreadscan") == true)
    let length = (excerpt.value as? String ?? "").count
    excerpt.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.94)).tap()
    excerpt.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: length))
    // The accessibility value can trail the last batch of deletions as
    // the multiline field shrinks around the caret on iPad.
    let cleared = NSPredicate { _, _ in excerpt.exists && (excerpt.value as? String ?? "").isEmpty }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: cleared, object: app)],
                                  timeout: 4), .completed)
    XCTAssertTrue(expand.exists)
    excerpt.typeText("Temporary correction")
    XCTAssertEqual(excerpt.value as? String, "Temporary correction")
    assertWritingFieldVisible(excerpt, in: app)
    tapCardEditorButton("Recognize Text (OCR)", in: app)
    XCTAssertTrue(again.waitForExistence(timeout: 60))
    tap("Replace")
    tap("Apply")
    tap("Save")
    XCTAssertFalse(app.buttons["Image · Page 1"].exists)
  }
}

extension MobileTests {
  func testTextLinksAcrossNotebooks() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), label + app.debugDescription)
      if !button.isHittable { app.swipeUp() }
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    openShelfMenu("Add", in: app)
    tap("New notebook")
    let name = app.textFields["Name"]
    name.tap()
    name.typeText("Research")
    tap("Create")
    openNotebookActions(app)
    tap("New card")
    let title = app.textViews["Title"]
    title.tap()
    title.typeText("What does this passage mean?")
    tapCardEditorButton("Text links", in: app)
    tap("Add link to notes")
    tap("Field notes")
    tap("Active recall")
    tap("Rename")
    let label = app.alerts.textFields.firstMatch
    label.tap()
    label.typeText(" source")
    tap("Apply")
    tap("Change destination")
    tap("Field notes")
    tap("Active recall")
    tap("Save and open linked card")
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 10), app.debugDescription)
    tap("Cancel")
    XCTAssertTrue(app.buttons["Back"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5), app.debugDescription)
    let passage = app.otherElements["Active recall"].firstMatch
    XCTAssertTrue(passage.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.intersects(passage.frame), "Linked passage must be on screen")
    app.buttons["Back"].firstMatch.tap()
    tap("What does this passage mean?")
    tapCardEditorButton("Text links", in: app)
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'source'"))
      .firstMatch.waitForExistence(timeout: 5))
    tap("Remove")
    tap("Done")
    tap("Cancel")
    tap("What does this passage mean?")
    tapCardEditorButton("Text links", in: app)
    XCTAssertTrue(app.buttons["Save and open linked card"].waitForExistence(timeout: 6))
  }
}

extension MobileTests {
  func testScrollableMapLayers() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .portrait
    defer { device.orientation = prior }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapLayers"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    let trigger = app.buttons["Mind maps"].firstMatch
    trigger.tap()
    let choices = app.descendants(matching: .any).matching(identifier: "Map layer choices").firstMatch
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    XCTAssertTrue(choices.waitForExistence(timeout: 5))
    XCTAssertTrue(canvas.frame.contains(choices.frame))
    let create = choices.buttons["New MindMap Layer…"]
    for _ in 0..<8 {
      if create.isHittable && choices.frame.contains(create.frame) { break }
      choices.swipeUp()
    }
    XCTAssertTrue(create.isHittable && choices.frame.contains(create.frame))
    let last = choices.buttons["Child Map 24"]
    XCTAssertTrue(last.isHittable)
    last.tap()
    XCTAssertTrue(app.buttons["Shared branch"].waitForExistence(timeout: 5))
    XCTAssertEqual(trigger.value as? String, "Child Map 24")
    device.orientation = .landscapeLeft
    XCTAssertTrue(trigger.waitForExistence(timeout: 5))
    XCTAssertEqual(trigger.value as? String, "Child Map 24")
    trigger.tap()
    XCTAssertTrue(choices.waitForExistence(timeout: 5))
    XCTAssertTrue(canvas.frame.contains(choices.frame))
    choices.buttons["Main MindMap"].tap()
    XCTAssertEqual(trigger.value as? String, "Main map")
    trigger.tap()
    XCTAssertTrue(choices.waitForExistence(timeout: 5))
    XCTAssertTrue(canvas.frame.contains(choices.frame))
    trigger.tap()
    XCTAssertFalse(choices.exists)
  }

  func testChildMaps() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + app.debugDescription)
      if !button.isHittable { app.swipeUp() }
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12))
    notebook.tap()
    chooseStudyMode("Map", in: app)
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    func choice(_ label: String) -> XCUIElement {
      app.descendants(matching: .any).matching(identifier: "Map layer choices").firstMatch.buttons[label].firstMatch
    }
    tap("Mind maps")
    let main = choice("Main MindMap")
    XCTAssertTrue(main.waitForExistence(timeout: 5))
    XCTAssertTrue(main.isSelected)
    XCTAssertTrue(canvas.frame.contains(main.frame))
    let create = choice("New MindMap Layer…")
    XCTAssertTrue(canvas.frame.contains(create.frame))
    XCTAssertGreaterThanOrEqual(create.frame.height, 44)
    XCTAssertEqual(create.frame.midX, canvas.frame.midX, accuracy: 2)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Map layer chooser"
    shot.lifetime = .keepAlways
    add(shot)
    canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.6)).tap()
    XCTAssertFalse(main.exists)
    tap("Mind maps")
    create.tap()
    let field = app.textFields["Map name"]
    XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
    field.tap()
    field.typeText("Learning\n")
    tap("Include Active recall")
    tap("Save map")
    XCTAssertTrue(app.buttons["Active recall"].waitForExistence(timeout: 6), app.debugDescription)
    let fittedWidth = min(330, canvas.frame.width - 96)
    XCTAssertEqual(app.buttons["Active recall"].frame.width, fittedWidth, accuracy: 3)
    openNotebookActions(app)
    tap("New card")
    let editor = app.navigationBars["New card"]
    XCTAssertTrue(editor.waitForExistence(timeout: 6), app.debugDescription)
    let form = app.collectionViews["cardEditor.form"].firstMatch
    XCTAssertTrue(form.waitForExistence(timeout: 6))
    let title = form.textViews["Title"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 6), app.debugDescription)
    title.tap()
    let cardTitle = "Practice helps us remember ideas"
    title.typeText(cardTitle)
    let done = app.buttons["cardEditor.finishTyping"].firstMatch
    if done.exists && done.isHittable { done.tap() }
    let inclusion = form.switches["Include in Child Map Learning"].firstMatch
    // A short landscape sheet creates the Organize rows only after scrolling.
    for _ in 0..<3 where !inclusion.exists { form.swipeUp() }
    XCTAssertTrue(inclusion.waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertEqual(inclusion.value as? String, "1")
    XCTAssertTrue(editor.buttons["Save"].isEnabled)
    editor.buttons["Save"].tap()
    let card = canvas.buttons[cardTitle].firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 6))
    tap("Main map")
    XCTAssertTrue(app.buttons["Child Map Learning"].waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertFalse(card.exists)
    tap("Mind maps")
    let child = choice("Child Map Learning")
    XCTAssertTrue(canvas.frame.contains(child.frame))
    child.tap()
    XCTAssertTrue(app.buttons["Main map"].waitForExistence(timeout: 5))
    XCTAssertTrue(card.waitForExistence(timeout: 5))

    // The outline belongs to the active layer. Select its row while the
    // child map is open, even when a wide layout also shows the canvas.
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    let studyToolbar = app.descendants(matching: .any)["study.toolbar"].firstMatch
    let outline = app.descendants(matching: .any)["notebook.outline"].firstMatch
    let outlineField = outline.textFields["Search notes or #tag"].firstMatch
    notebookSetting("Three View (3-View)", in: app)
    if !tablet {
      let toggle = studyToolbar.buttons["Toggle Outline"].firstMatch
      XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
      tapVisibleCenter(toggle, in: app)
    }
    XCTAssertTrue(outlineField.waitForExistence(timeout: 5), app.debugDescription)
    let rowMatches = outline.descendants(matching: .any)
      .matching(NSPredicate(format: "label == %@", cardTitle))
    XCTAssertTrue(rowMatches.firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    guard let row = rowMatches.allElementsBoundByIndex
      .first(where: { $0.isHittable && $0.frame.midX < outlineField.frame.maxX })
    else {
      XCTFail("Missing outline row for \(cardTitle)\n" + app.debugDescription)
      return
    }
    tapVisibleCenter(row, in: app)
    XCTAssertTrue(canvas.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
    let selected = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "selected == true"), object: card)
    XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed, card.debugDescription)
    let editCard = studyToolbar.buttons["Edit Card"].firstMatch
    XCTAssertTrue(editCard.waitForExistence(timeout: 5) && editCard.isEnabled, app.debugDescription)
    tapVisibleCenter(editCard, in: app)
    let editNav = app.navigationBars["Edit Card"]
    XCTAssertTrue(editNav.waitForExistence(timeout: 6), app.debugDescription)
    let editTitle = app.collectionViews["cardEditor.form"].firstMatch.textViews["Title"].firstMatch
    XCTAssertTrue(editTitle.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertEqual(editTitle.value as? String, cardTitle)
    editNav.buttons["Cancel"].tap()
    XCTAssertTrue(editNav.waitForNonExistence(timeout: 5), app.debugDescription)
    notebookSetting("MindMap Only", in: app)
    XCTAssertTrue(canvas.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
    tap("Mind maps")
    let editLayer = choice("Edit Child Map Learning")
    XCTAssertTrue(editLayer.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(canvas.frame.contains(editLayer.frame))
    editLayer.tap()
    tap("Dissolve map")
    let dissolveAlert = app.alerts["Dissolve this map?"]
    XCTAssertTrue(dissolveAlert.waitForExistence(timeout: 5), app.debugDescription)
    dissolveAlert.buttons["Dissolve"].tap()
    XCTAssertTrue(card.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(canvas.buttons["Active recall"].exists)
    XCTAssertTrue(canvas.buttons["Child Map Learning"].exists)
    XCTAssertFalse(app.buttons["Main map"].exists)
  }
}


extension MobileTests {
  func testNotebookDocumentManagerRotationAndImport() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTabs"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    let manage = app.buttons["Manage Notebook Documents"]
    XCTAssertTrue(manage.waitForExistence(timeout: 8))
    tapVisibleCenter(manage, in: app)
    let addDocument = app.buttons["Add Document…"]
    XCTAssertTrue(addDocument.waitForExistence(timeout: 5))
    tapVisibleCenter(addDocument, in: app)
    let search = app.textFields["Search library documents…"]
    search.tap()
    search.typeText("no match\n")
    let back = app.buttons["notebook.manageBack"]
    let header = app.staticTexts["Add Existing Document"]
    let oldCenter = header.frame.midX
    device.orientation = pad ? .portrait : .landscapeLeft
    // The system sheet can still report its old location after the window rotates.
    let repositioned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      abs(header.frame.midX - oldCenter) > 50 && abs(header.frame.midX - app.frame.midX) < 25
        && back.isHittable && app.frame.contains(back.frame)
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [repositioned], timeout: 8), .completed)
    XCTAssertEqual(search.value as? String, "no match")
    tapVisibleCenter(back, in: app)
    let importer = app.buttons["Import Document…"]
    XCTAssertTrue(importer.waitForExistence(timeout: 5))
    tapVisibleCenter(importer, in: app)
    // Files can expose its landscape Cancel control as an accessibility group.
    let cancel = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Cancel'")).firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 10), app.debugDescription)
    tapVisibleCenter(cancel, in: app)
    XCTAssertTrue(manage.waitForExistence(timeout: 6))
    XCTAssertFalse(app.staticTexts["Manage Study Documents"].exists)
  }

  func testEmptyMediaNotebookCreatesFirstCardFromOutline() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMedia"]
    app.launch()
    let book = app.buttons["book-Field recording"]
    XCTAssertTrue(book.waitForExistence(timeout: 15))
    book.tap()
    XCTAssertTrue(app.staticTexts["00:00 / 00:36"].waitForExistence(timeout: 8))
    app.buttons["Forward 5 seconds"].tap()
    XCTAssertTrue(app.staticTexts["00:05 / 00:36"].waitForExistence(timeout: 5))
    chooseStudyMode("Map", in: app)
    let paper = app.scrollViews["Mind map canvas"].firstMatch
    XCTAssertTrue(paper.waitForExistence(timeout: 6))
    XCTAssertFalse(app.staticTexts["No cards yet"].exists)
    let pdfHint = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'PDF text'")).firstMatch
    XCTAssertFalse(pdfHint.exists)
    let blank = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    blank.name = "Empty recording map"
    blank.lifetime = .keepAlways
    add(blank)
    notebookSetting("Outline", in: app)
    let create = app.buttons["New card"].firstMatch
    XCTAssertTrue(create.waitForExistence(timeout: 6))
    XCTAssertTrue(create.isHittable && app.frame.contains(create.frame))
    XCTAssertGreaterThanOrEqual(create.frame.height, 44)
    XCTAssertFalse(pdfHint.exists)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Empty recording outline"
    shot.lifetime = .keepAlways
    add(shot)
    create.tap()
    let editor = app.navigationBars["New card"]
    XCTAssertTrue(editor.waitForExistence(timeout: 6))
    XCTAssertTrue(editor.buttons["Save"].isEnabled, "A timestamp is enough to save a media card")
    editor.buttons["Save"].tap()
    XCTAssertTrue(app.textFields["Search cards and tags"].waitForExistence(timeout: 6))
    XCTAssertFalse(app.staticTexts["No cards yet"].exists)
    XCTAssertFalse(create.exists)
    app.buttons["Edit Card"].firstMatch.tap()
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 6))
    let replay = app.buttons["Save and open at 5 seconds"].firstMatch
    let form = app.collectionViews["cardEditor.form"].firstMatch
    for _ in 0..<4 where !replay.isHittable { form.swipeUp() }
    XCTAssertTrue(replay.isHittable)
    app.navigationBars["Edit Card"].buttons["Cancel"].tap()
  }

  func testMediaDocumentSwitcher() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    let switcher = app.buttons["Switch media document"].firstMatch
    let picker = app.descendants(matching: .any)["media.picker"].firstMatch
    let manage = app.buttons["Manage Documents…"].firstMatch
    let active = app.buttons["Field recording"].firstMatch
    let survey = app.buttons["Tide survey"].firstMatch
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func start(_ tabs: String) {
      app.launchArguments = ["-isolatedStudyTest", "-sampleMedia", tabs, "-documentRight", "YES",
                             "-stackNotebookPanes", "NO", "-notebookWidthFraction", "0.5"]
      app.launch()
      openStudy(app)
      let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field recording,'")).firstMatch
      XCTAssertTrue(book.waitForExistence(timeout: 12))
      book.tap()
      XCTAssertTrue(switcher.waitForExistence(timeout: 8))
    }
    func openPicker() {
      let toolbar = app.descendants(matching: .any)["document.toolbar"].firstMatch.frame
      XCTAssertTrue(switcher.isHittable && toolbar.contains(switcher.frame))
      tapVisibleCenter(switcher, in: app)
      XCTAssertTrue(picker.waitForExistence(timeout: 5))
      XCTAssertTrue(app.frame.contains(picker.frame))
      XCTAssertGreaterThanOrEqual(picker.frame.minX, toolbar.minX)
      XCTAssertLessThanOrEqual(picker.frame.maxX, toolbar.maxX)
      XCTAssertGreaterThanOrEqual(picker.frame.minY, toolbar.maxY - 1)
      XCTAssertTrue(active.isHittable && active.isSelected)
      XCTAssertFalse(survey.isSelected)
      XCTAssertLessThan(active.frame.maxY, survey.frame.midY)
      XCTAssertTrue(picker.frame.insetBy(dx: -1, dy: -1).contains(active.frame))
    }
    start("-sampleTabs")
    let mark = app.buttons["Mark Excerpt"]
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "enabled == true"), object: mark)], timeout: 8), .completed)
    mark.tap()
    openPicker()
    XCTAssertTrue(manage.isHittable)
    XCTAssertTrue(picker.frame.insetBy(dx: -1, dy: -1).contains(manage.frame), "\(picker.frame) and \(manage.frame)")
    XCTAssertEqual(picker.frame.height, manage.frame.maxY - active.frame.minY, accuracy: 1)
    XCTAssertLessThan(survey.frame.maxY, manage.frame.midY)
    capture("Media document switcher")
    active.tap()
    XCTAssertTrue(picker.waitForNonExistence(timeout: 4))
    XCTAssertTrue(app.buttons["Cancel marking"].isHittable)
    openPicker()
    manage.tap()
    XCTAssertTrue(app.staticTexts["Manage Study Documents"].waitForExistence(timeout: 5))
    app.buttons["Done"].tap()
    XCTAssertTrue(switcher.waitForExistence(timeout: 5))
    openPicker()
    survey.tap()
    XCTAssertTrue(app.buttons["Find"].waitForExistence(timeout: 6))
    XCTAssertFalse(switcher.exists)
    tapVisibleCenter(app.buttons["Document tab Field recording"], in: app)
    XCTAssertTrue(mark.waitForExistence(timeout: 6))
    openPicker()
    device.orientation = .portrait
    XCTAssertTrue(picker.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(picker.frame) && manage.isHittable)
    capture("Portrait media document switcher")
    device.orientation = .landscapeLeft
    XCTAssertTrue(picker.waitForExistence(timeout: 5))
    app.buttons["Dismiss"].firstMatch.tap()
    XCTAssertTrue(picker.waitForNonExistence(timeout: 4))

    start("-manyTabs")
    openPicker()
    capture("Scrollable media documents")
    for _ in 0..<6 where !manage.isHittable { picker.swipeUp() }
    XCTAssertTrue(manage.isHittable && picker.frame.insetBy(dx: -1, dy: -1).contains(manage.frame))
    let last = app.buttons["Coastal measurements and field observations — volume 12"].firstMatch
    XCTAssertTrue(last.isHittable)
    capture("Last media document")
    last.tap()
    XCTAssertTrue(app.buttons["Find"].waitForExistence(timeout: 6))
    XCTAssertFalse(switcher.exists)
  }

  func testMediaExcerptToolbar() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMedia"]
    app.launch()
    let book = app.buttons["book-Field recording"]
    XCTAssertTrue(book.waitForExistence(timeout: 15), app.debugDescription)
    book.tap()
    let excerpt = app.buttons["Excerpt 30s"]
    let bibliography = app.buttons["Bibliography"].firstMatch
    let switcher = app.buttons["Switch media document"]
    XCTAssertTrue(excerpt.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "enabled == true"), object: excerpt)], timeout: 10), .completed)
    let toolbar = app.descendants(matching: .any)["document.toolbar"].firstMatch.frame
    if toolbar.width >= 375 { XCTAssertGreaterThanOrEqual(switcher.frame.width, 95.5) }
    XCTAssertLessThanOrEqual(switcher.frame.width, 321)
    XCTAssertLessThan(switcher.frame.maxX, bibliography.frame.midX)
    XCTAssertLessThan(bibliography.frame.maxX, excerpt.frame.midX)
    for button in [switcher, bibliography, excerpt] {
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame))
    }
    tapVisibleCenter(bibliography, in: app)
    XCTAssertTrue(app.staticTexts["No Linked BibTeX Entry"].waitForExistence(timeout: 6), app.debugDescription)
    captureNotebookShelf("Empty document bibliography")
    app.buttons["Done"].firstMatch.tap()
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Media reader toolbar"
    shot.lifetime = .keepAlways
    add(shot)
    tapVisibleCenter(excerpt, in: app)
    playSavedExcerpt("00:00 - 00:30", in: app)
  }

  func testMediaControlsFollowPaneWidth() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMedia"]
    app.launch()
    let book = app.buttons["book-Field recording"]
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    book.tap()
    let clock = app.staticTexts["media.clock"]
    XCTAssertTrue(clock.waitForExistence(timeout: 8))
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(grip.waitForExistence(timeout: 5))
    let timeline = app.descendants(matching: .any)["Media timeline"].firstMatch
    let transport = ["Rewind 5 seconds", "Play", "Forward 5 seconds"].map { app.buttons[$0] }
    let speeds = ["0.5", "0.75", "1x", "1.25", "1.5x", "1.75", "2x"].map { app.buttons["Playback speed " + $0] }
    let mark = app.buttons["Mark Excerpt"]
    let finish = app.buttons["Finish Excerpt (00:05)"]
    let cancel = app.buttons["Cancel marking"]
    func check(_ name: String, single: Bool, marking: Bool) {
      let pane = timeline.frame
      let actions = marking ? [finish, cancel] : [mark]
      let top = transport[0].frame.midY
      let bottom = single ? top : top + 44
      let rows = single ? [transport + [clock] + speeds + actions] : [transport + actions, [clock] + speeds]
      for (index, row) in rows.enumerated() {
        var trailing = pane.minX
        for element in row {
          let frame = element.frame
          XCTAssertGreaterThanOrEqual(frame.minX, trailing - 1, element.label)
          XCTAssertLessThanOrEqual(frame.maxX, pane.maxX + 1, element.label)
          XCTAssertEqual(frame.midY, index == 0 ? top : bottom, accuracy: 1, element.label)
          XCTAssertTrue(app.frame.contains(frame), element.label)
          if element.elementType == .button {
            XCTAssertGreaterThanOrEqual(frame.height, 43.5, element.label)
            XCTAssertTrue(element.isHittable, element.label)
          }
          trailing = frame.maxX
        }
      }
      XCTAssertTrue(speeds[4].isSelected)
      XCTAssertEqual(clock.label, "00:05 / 00:36")
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    grip.doubleTap()
    speeds[4].tap()
    transport[2].tap()
    let wide = timeline.frame.width >= 560
    check("Equal playback", single: wide, marking: false)
    mark.tap()
    check("Equal marking", single: wide, marking: true)
    let center = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let direction: CGFloat = timeline.frame.midX > grip.frame.midX ? 1 : -1
    center.press(forDuration: 0.2, thenDragTo: center.withOffset(CGVector(dx: direction * (timeline.frame.width - 285), dy: 0)))
    XCTAssertEqual(timeline.frame.width, 320, accuracy: 2)
    check("Narrow marking", single: false, marking: true)
    grip.doubleTap()
    app.buttons["Collapse study pane"].tap()
    XCTAssertTrue(app.buttons["Restore study pane"].waitForExistence(timeout: 5))
    check("Expanded marking", single: true, marking: true)
    cancel.tap()
    check("Expanded playback", single: true, marking: false)
    transport[1].tap()
    XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5))
    app.buttons["Pause"].tap()
    XCTAssertTrue(transport[1].waitForExistence(timeout: 5))
  }

  func testMediaExcerptCardActions() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMedia", "-documentRight", "YES",
                           "-stackNotebookPanes", "NO", "-notebookWidthFraction", "0.5"]
    app.launch()
    let book = app.buttons["book-Field recording"]
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    book.tap()
    let excerpt = app.buttons["Excerpt 30s"]
    XCTAssertTrue(excerpt.waitForExistence(timeout: 8))
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "enabled == true"), object: excerpt)], timeout: 8), .completed)
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let timeline = app.descendants(matching: .any)["Media timeline"].firstMatch
    let comment = app.buttons["Card row Add Comment"].firstMatch
    let edit = app.buttons["Edit selected card"].firstMatch
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func check(_ button: XCUIElement) {
      XCTAssertTrue(button.waitForExistence(timeout: 5))
      XCTAssertTrue(button.isHittable && canvas.frame.insetBy(dx: -1, dy: -1).contains(button.frame), button.label)
      XCTAssertFalse(button.frame.intersects(timeline.frame))
    }
    tapVisibleCenter(excerpt, in: app)
    XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5))
    app.buttons["Pause"].tap()
    capture("Created media card")
    XCTAssertEqual(app.buttons["Map zoom percentage"].firstMatch.label, "100%")
    var trailing = canvas.frame.minX
    for name in ["Add Sibling Note (Return)", "Add Child Note (Tab)", "Add to Review Deck",
                 "Add Comment", "Link", "Branch Style"] {
      let button = app.buttons["Card row " + name].firstMatch
      check(button)
      XCTAssertEqual(button.frame.width, 26, accuracy: 1, name)
      XCTAssertEqual(button.frame.height, 27, accuracy: 1, name)
      XCTAssertGreaterThanOrEqual(button.frame.minX, trailing - 1, name)
      XCTAssertEqual(button.frame.midY, comment.frame.midY, accuracy: 1, name)
      trailing = button.frame.maxX
    }
    XCTAssertLessThan(canvas.frame.midX, timeline.frame.midX)
    XCTAssertFalse(edit.exists)
    app.buttons["Card row Add to Review Deck"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["Add to Review Deck"].waitForExistence(timeout: 5))
    app.buttons["Cancel"].firstMatch.tap()
    comment.tap()
    let editor = app.navigationBars["Edit Card"]
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    app.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    let paper = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5))
    paper.tap()
    XCTAssertTrue(comment.waitForNonExistence(timeout: 4))
    func replay() {
      timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.65)).tap()
      XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5))
      app.buttons["Pause"].tap()
      check(edit)
      check(comment)
    }
    replay()
    let centered = comment.frame.midX
    XCTAssertFalse(edit.frame.intersects(comment.frame))
    capture("Replayed media card")
    edit.tap()
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    app.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    paper.tap()
    XCTAssertTrue(edit.waitForNonExistence(timeout: 4))
    XCTAssertFalse(comment.exists)
    paper.press(forDuration: 0.1, thenDragTo: canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)))
    replay()
    XCTAssertEqual(comment.frame.midX, centered, accuracy: 2)
    app.buttons["Card row Add Child Note (Tab)"].firstMatch.tap()
    let title = app.descendants(matching: .any)["Card title"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    title.typeText("Listen again to this passage")
    app.buttons["Save card title"].tap()
    XCTAssertTrue(app.buttons["Listen again to this passage"].waitForExistence(timeout: 5))
  }

  func testScrubbingPausesInsideSavedExcerpt() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMedia"]
    app.launch()
    let book = app.buttons["book-Field recording"]
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    book.tap()
    let excerpt = app.buttons["Excerpt 30s"]
    XCTAssertTrue(excerpt.waitForExistence(timeout: 8))
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "enabled == true"), object: excerpt)], timeout: 8), .completed)
    tapVisibleCenter(excerpt, in: app)
    let timeline = app.descendants(matching: .any)["Media timeline"].firstMatch
    func point(_ fraction: CGFloat) -> XCUICoordinate {
      timeline.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.65))
    }
    let play = app.buttons["Play"], pause = app.buttons["Pause"]
    point(0.3).tap()
    XCTAssertTrue(pause.waitForExistence(timeout: 5))
    point(0.12).press(forDuration: 0.15, thenDragTo: point(0.5))
    XCTAssertTrue(play.waitForExistence(timeout: 3), "Dragging inside the excerpt must pause playback")
    XCTAssertEqual(timeline.value as? String, "00:18")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Paused inside excerpt"
    shot.lifetime = .keepAlways
    add(shot)
    let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != '00:18'"), object: timeline)
    moved.isInverted = true
    XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 1.2), .completed)
    app.buttons["Forward 5 seconds"].tap()
    XCTAssertEqual(timeline.value as? String, "00:23")
    play.tap()
    XCTAssertTrue(pause.waitForExistence(timeout: 4))
    app.buttons["Rewind 5 seconds"].tap()
    XCTAssertTrue(pause.exists, "A five-second skip should keep playing")
    pause.tap()
    point(0.5).tap()
    XCTAssertTrue(pause.waitForExistence(timeout: 5))
    XCTAssertTrue((timeline.value as? String)?.hasPrefix("00:0") == true)
  }

  func testCustomMediaTimelineExcerpt() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMedia"]
    app.launch()
    let book = app.buttons["book-Field recording"]
    XCTAssertTrue(book.waitForExistence(timeout: 15))
    book.tap()
    let mark = app.buttons["Mark Excerpt"]
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: mark)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
    let speed = app.buttons["Playback speed 1.5x"]
    speed.tap()
    XCTAssertTrue(speed.isSelected)
    mark.tap()
    app.buttons["Cancel marking"].tap()
    XCTAssertTrue(mark.isHittable)
    app.buttons["Forward 5 seconds"].tap()
    mark.tap()
    let finish = app.buttons["Finish Excerpt (00:05)"]
    XCTAssertTrue(finish.waitForExistence(timeout: 4), app.debugDescription)
    app.buttons["Rewind 5 seconds"].tap()
    for control in [speed, finish, app.buttons["Cancel marking"], app.buttons["Play"]] {
      XCTAssertTrue(control.isHittable && app.frame.contains(control.frame))
    }
    let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    picture.name = "Custom media timeline"
    picture.lifetime = .keepAlways
    add(picture)
    finish.tap()
    let timeline = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Media timeline")).firstMatch
    XCTAssertTrue(timeline.exists)
    let ruler = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.10))
    let startOfRuler = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.10))
    startOfRuler.press(forDuration: 0.15, thenDragTo: ruler)
    let middle = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH '00:1' OR value BEGINSWITH '00:2'"), object: timeline)
    XCTAssertEqual(XCTWaiter.wait(for: [middle], timeout: 3), .completed)
    timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.65)).tap()
    let replaying = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH '00:0'"), object: timeline)
    XCTAssertEqual(XCTWaiter.wait(for: [replaying], timeout: 3), .completed)
    playSavedExcerpt("00:00 - 00:05", in: app)
  }

  func testShelfVideoPosterAndSelection() throws {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = try launchVideoShelf()
    let book = app.buttons["book-Color bars"]
    func showsBars() -> Bool {
      // CGImage pixels may still be in portrait order on a landscape
      // device. Sample a central square to exclude badges in every rotation.
      guard let source = book.screenshot().image.cgImage else { return false }
      var pixels = [UInt8](repeating: 0, count: 32 * 32 * 4)
      return pixels.withUnsafeMutableBytes { raw in
        guard let context = CGContext(data: raw.baseAddress, width: 32, height: 32, bitsPerComponent: 8,
                                      bytesPerRow: 128, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(source, in: CGRect(x: 0, y: 0, width: 32, height: 32))
        var saturated = 0
        for y in 5..<27 {
          for x in 5..<27 {
            let i = (y * 32 + x) * 4
            let r = raw[i], g = raw[i + 1], b = raw[i + 2]
            if max(r, g, b) - min(r, g, b) > 80 { saturated += 1 }
          }
        }
        return saturated >= 100
      }
    }
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in showsBars() }, object: app)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed)
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    capture("Shelf video poster")
    let before = book.frame
    app.buttons["Select"].firstMatch.tap()
    book.tap()
    XCTAssertTrue(book.isSelected)
    XCTAssertEqual(book.frame.width, before.width, accuracy: 1)
    XCTAssertEqual(book.frame.height, before.height, accuracy: 1)
    XCTAssertTrue(showsBars())
    capture("Selected shelf video")
    device.orientation = pad ? .portrait : .landscapeLeft
    let cancel = app.buttons["Cancel selection"].firstMatch
    let settled = NSPredicate { _, _ in
      (app.frame.height > app.frame.width) == pad && cancel.exists && cancel.isHittable
        && app.frame.contains(cancel.frame)
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: app)],
                                  timeout: 6), .completed)
    XCTAssertTrue(book.isSelected)
    XCTAssertTrue(showsBars())
    capture("Rotated video selection")
    cancel.tap()
    XCTAssertFalse(book.isSelected)
    XCTAssertTrue(app.buttons["Actions for Color bars"].firstMatch.isHittable)
  }

  private func launchVideoShelf() throws -> XCUIApplication {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleVideo"]
    let fixture = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Color bars", withExtension: "mp4"))
    app.launchEnvironment["MG_TEST_VIDEO"] = try Data(contentsOf: fixture).base64EncodedString()
    app.launch()
    let book = app.buttons["book-Color bars"]
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    return app
  }

  private func openSampleVideo() throws -> XCUIApplication {
    let app = try launchVideoShelf()
    let book = app.buttons["book-Color bars"]
    book.tap()
    let excerpt = app.buttons["Excerpt 30s"]
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: excerpt)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
    return app
  }

  private func rotate(_ app: XCUIApplication, to orientation: UIDeviceOrientation, showing control: XCUIElement) {
    XCUIDevice.shared.orientation = orientation
    // XCUIDevice reports the new orientation before UIKit finishes moving
    // the controls. Wait for the new window and its target before tapping.
    let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      let window = app.frame
      return (window.width > window.height) == orientation.isLandscape
        && control.isHittable && window.contains(control.frame)
    }, object: app)
    XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
  }

  func testVideoPictureTogglesNotebookPlayback() throws {
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = try openSampleVideo()
    let timeline = app.descendants(matching: .any)["Media timeline"].firstMatch
    let play = app.buttons["Play"].firstMatch
    let pause = app.buttons["Pause"].firstMatch
    let slow = app.buttons["Playback speed 0.5"]
    slow.tap()
    XCTAssertTrue(slow.isSelected)
    let picture = app.buttons["media.video"]
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func checkFrame() {
      let frame = picture.frame
      XCTAssertTrue(picture.isHittable && app.frame.contains(frame))
      XCTAssertEqual(frame.minX, timeline.frame.minX, accuracy: 1)
      XCTAssertEqual(frame.maxX, timeline.frame.maxX, accuracy: 1)
      XCTAssertEqual(frame.maxY, timeline.frame.minY, accuracy: 1)
    }
    checkFrame()
    XCTAssertEqual(picture.label, "Play video")
    picture.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).tap()
    capture("After video tap")
    XCTAssertTrue(pause.waitForExistence(timeout: 1.5), "Tapping the picture should start playback")
    XCTAssertEqual(picture.label, "Pause video")
    picture.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
    XCTAssertTrue(play.waitForExistence(timeout: 2))
    XCTAssertEqual(picture.label, "Play video")
    XCTAssertTrue(slow.isSelected)
    capture("Paused video")

    // Keep the mark, rate and paused position through the native player.
    timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
    XCTAssertEqual(timeline.value as? String, "00:01")
    app.buttons["Mark Excerpt"].tap()
    let options = app.buttons["Document Options"].firstMatch
    tapVisibleCenter(options, in: app)
    let expand = app.buttons["Full Screen Video"]
    XCTAssertTrue(expand.waitForExistence(timeout: 4))
    XCTAssertTrue(app.frame.contains(expand.frame) && expand.isHittable)
    XCTAssertGreaterThanOrEqual(expand.frame.minX, timeline.frame.minX - 1)
    capture("Video options")
    expand.tap()
    let done = app.buttons["media.closeVideo"]
    XCTAssertTrue(done.waitForExistence(timeout: 4))
    XCTAssertTrue(done.isHittable && app.frame.contains(done.frame))
    capture("Expanded video")
    // XCTest can still list views underneath a full-screen presentation.
    let finish = app.buttons["Finish Excerpt (00:01)"]
    XCTAssertFalse(timeline.exists && timeline.isHittable)
    XCTAssertFalse(finish.exists && (finish.isHittable || finish.isEnabled))
    rotate(app, to: device.orientation.isLandscape ? .portrait : .landscapeLeft, showing: done)
    XCTAssertTrue(done.isHittable && app.frame.contains(done.frame))
    capture("Rotated video")
    done.tap()
    XCTAssertTrue(done.waitForNonExistence(timeout: 5))
    XCTAssertTrue(picture.waitForExistence(timeout: 4))
    checkFrame()
    rotate(app, to: UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait, showing: picture)
    checkFrame()
    XCTAssertTrue(finish.isHittable && finish.isEnabled)
    XCTAssertTrue(slow.isSelected)
    XCTAssertEqual(timeline.value as? String, "00:01")
    capture("Restored video")
    app.buttons["Cancel marking"].tap()
    app.buttons["Forward 5 seconds"].tap()
    XCTAssertEqual(timeline.value as? String, "00:02")
    picture.tap()
    XCTAssertTrue(pause.waitForExistence(timeout: 2))
    XCTAssertTrue((timeline.value as? String) != "00:02")
    pause.tap()
    XCTAssertEqual(picture.label, "Play video")
  }

  func testVideoExcerptToolbar() throws {
    let app = try openSampleVideo()
    let excerpt = app.buttons["Excerpt 30s"]
    let frame = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    frame.name = "Video filmstrip"
    frame.lifetime = .keepAlways
    add(frame)
    tapVisibleCenter(excerpt, in: app)
    playSavedExcerpt("00:00 - 00:02", in: app)
    XCTAssertTrue(app.staticTexts["00:02 / 00:02"].waitForExistence(timeout: 10),
                  "Save and play should advance to the end of the video")
  }

  private func playSavedExcerpt(_ range: String, in app: XCUIApplication) {
    if !app.buttons["Edit Card"].exists {
      tapVisibleCenter(app.buttons["Restore study pane"], in: app)
    }
    let edit = app.buttons["Edit Card"].firstMatch
    let editable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: edit)
    XCTAssertEqual(XCTWaiter.wait(for: [editable], timeout: 6), .completed)
    tapVisibleCenter(edit, in: app)
    let editor = app.navigationBars["Edit Card"]
    XCTAssertTrue(editor.waitForExistence(timeout: 6))
    XCTAssertTrue(editor.buttons["Save"].isEnabled)
    let replay = app.buttons["Save and play " + range]
    let form = app.collectionViews["cardEditor.form"].firstMatch
    for _ in 0..<5 where !replay.isHittable { form.swipeUp() }
    XCTAssertTrue(replay.isHittable, app.debugDescription)
    replay.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 6))
    XCTAssertTrue(app.buttons["Excerpt 30s"].waitForExistence(timeout: 6))
  }

  func testLongDocumentTabsKeepSelectionVisible() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-manyTabs"]
    app.launch()
    openStudy(app)
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes,'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12))
    notebook.tap()
    let strip = app.scrollViews["document.tabs"]
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(grip.waitForExistence(timeout: 6))
    if grip.identifier == "divider.stacked" {
      openNotebookActions(app)
      app.buttons["Place panes side by side"].tap()
    }
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func volume(_ number: Int) -> String { "Field observations and study exercises — volume \(number)" }
    func check(_ number: Int, _ name: String) {
      let tab = app.buttons["Document tab " + volume(number)]
      let close = app.buttons["Close tab " + volume(number)]
      let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        guard strip.exists, tab.exists, close.exists, tab.isSelected else { return false }
        let area = strip.frame.insetBy(dx: -1, dy: -1)
        return area.contains(tab.frame.union(close.frame)) && tab.isHittable && close.isHittable
      }, object: nil)
      let result = XCTWaiter.wait(for: [visible], timeout: 5)
      capture(name)
      XCTAssertEqual(result, .completed, "\(name) strip \(strip.frame), tab \(tab.frame), close \(close.frame)")
    }
    check(11, "Long tabs on open")
    grip.doubleTap()
    let handle = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let direction: CGFloat = strip.frame.midX > grip.frame.midX ? 1 : -1
    handle.press(forDuration: 0.2, thenDragTo: handle.withOffset(
      CGVector(dx: direction * (app.frame.width / 2 - 280), dy: 0)))
    check(11, "Long tabs at minimum width")
    grip.doubleTap()
    device.orientation = .portrait
    check(11, "Long tabs in portrait")
    device.orientation = .landscapeLeft
    check(11, "Long tabs after rotation")
    let toolbar = app.descendants(matching: .any)["document.toolbar"].firstMatch.frame
    strip.swipeRight()
    let currentTab = app.buttons["Document tab " + volume(11)]
    XCTAssertFalse(strip.frame.contains(currentTab.frame))
    let picker = app.descendants(matching: .any)["document.picker"].firstMatch
    func openPicker() {
      tapVisibleCenter(app.buttons["All study documents"], in: app)
      XCTAssertTrue(picker.waitForExistence(timeout: 5))
      XCTAssertTrue(app.frame.contains(picker.frame))
      XCTAssertGreaterThanOrEqual(picker.frame.minX, toolbar.minX)
      XCTAssertLessThanOrEqual(picker.frame.maxX, toolbar.maxX)
      let active = app.buttons[volume(11)].firstMatch
      XCTAssertTrue(active.isSelected && active.isHittable)
      XCTAssertTrue(picker.frame.insetBy(dx: -1, dy: -1).contains(active.frame))
    }
    openPicker()
    capture("Long document list")
    app.buttons[volume(11)].firstMatch.tap()
    check(11, "Long tabs after reselection")
    openPicker()
    let target = app.buttons[volume(3)].firstMatch
    for _ in 0..<4 {
      if target.isHittable && picker.frame.contains(target.frame) { break }
      picker.swipeDown()
    }
    XCTAssertTrue(target.isHittable)
    target.tap()
    check(3, "Long tabs after selection")
    tapVisibleCenter(app.buttons["Manage Notebook Documents"], in: app)
    let detach = app.buttons["Detach Field notes"]
    XCTAssertTrue(detach.waitForExistence(timeout: 5))
    detach.tap()
    app.buttons["Done"].tap()
    check(3, "Long tabs after removal")
    tapVisibleCenter(app.buttons["Close tab " + volume(3)], in: app)
    XCTAssertTrue(app.buttons["Remove from notebook"].waitForExistence(timeout: 4))
    app.buttons["Cancel"].tap()
    check(3, "Long tabs after cancel")
  }

  func testDocumentTabsFitAfterResizing() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTabs"]
    app.launch()
    openStudy(app)
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes,'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 10))
    notebook.tap()
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(grip.waitForExistence(timeout: 6))
    if grip.identifier == "divider.stacked" {
      openNotebookActions(app)
      app.buttons["Place panes side by side"].tap()
    }
    let strip = app.scrollViews["document.tabs"]
    let first = app.buttons["Document tab Field notes"]
    let second = app.buttons["Document tab Companion"]
    let manage = app.buttons["Manage Notebook Documents"]
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func checkTabs() {
      let visible = strip.frame.insetBy(dx: -1, dy: -1)
      var trailing = visible.minX
      for button in [first, app.buttons["Close tab Field notes"], second, app.buttons["Close tab Companion"]] {
        let rect = button.frame
        XCTAssertTrue(visible.contains(rect), "\(button.label) \(rect) outside \(visible)")
        XCTAssertGreaterThanOrEqual(rect.minX, trailing - 1)
        XCTAssertGreaterThanOrEqual(rect.width, 43.5)
        XCTAssertEqual(rect.height, 32, accuracy: 0.5)
        XCTAssertTrue(button.isHittable)
        trailing = rect.maxX
      }
      for button in [app.buttons["Add document"], app.buttons["All study documents"], manage] {
        let rect = button.frame
        XCTAssertGreaterThanOrEqual(rect.minX, trailing - 1)
        XCTAssertTrue(app.frame.contains(rect))
        XCTAssertGreaterThanOrEqual(rect.width, 43.5)
        trailing = rect.maxX
      }
    }
    grip.doubleTap()
    XCTAssertEqual(grip.frame.midX, app.frame.midX, accuracy: 3)
    capture("Equal pane document tabs")
    let center = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let direction: CGFloat = strip.frame.midX > grip.frame.midX ? 1 : -1
    center.press(forDuration: 0.2, thenDragTo: center.withOffset(
      CGVector(dx: direction * (app.frame.width / 2 - 280), dy: 0)))
    XCTAssertEqual(manage.frame.width, 44, accuracy: 1)
    checkTabs()
    capture("Narrow document tabs")
    tapVisibleCenter(second, in: app)
    XCTAssertTrue(second.isSelected)
    checkTabs()
    let narrowWidth = manage.frame.width
    grip.doubleTap()
    app.buttons["Collapse study pane"].tap()
    XCTAssertTrue(app.otherElements["document.reading"].firstMatch.waitForExistence(timeout: 5))
    revealDocumentControlsIfNeeded(app)
    XCTAssertTrue(app.buttons["Restore study pane"].waitForExistence(timeout: 5))
    XCTAssertGreaterThan(manage.frame.width, narrowWidth)
    XCTAssertTrue(second.isSelected)
    checkTabs()
    capture("Expanded document tabs")
    tapVisibleCenter(first, in: app)
    XCTAssertTrue(first.isSelected)
  }

  func testDocumentTabs() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let oldOrientation = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = oldOrientation.isValidInterfaceOrientation ? oldOrientation : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTabs"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), label + app.debugDescription)
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), label)
      button.tap()
    }
    func tapTabAction(_ label: String) {
      // Exercise the tab bar's actual touch targets. Both the reader's
      // Add button and the map's Zoom In button use the plus symbol.
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6))
      let frame = button.frame
      XCTAssertGreaterThanOrEqual(frame.width.rounded(.toNearestOrEven), 44)
      XCTAssertEqual(frame.height, 32, accuracy: 0.5)
      tapVisibleCenter(button, in: app)
    }
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes,'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12))
    notebook.tap()
    revealDocumentControlsIfNeeded(app)
    let first = app.buttons["Document tab Field notes"]
    XCTAssertTrue(first.waitForExistence(timeout: 6), app.debugDescription)
    if app.frame.width >= 652 {
      let maps = app.buttons["Mind maps"]
      XCTAssertTrue(maps.exists)
      XCTAssertLessThan(maps.frame.midX, first.frame.midX)
      tap("Collapse study pane")
      // The capsule waits for a possible double tap before collapsing.
      XCTAssertTrue(maps.waitForNonExistence(timeout: 4))
      revealDocumentControlsIfNeeded(app)
      tap("Restore study pane")
      XCTAssertTrue(maps.waitForExistence(timeout: 4))
      tap("Collapse document")
      XCTAssertTrue(first.waitForNonExistence(timeout: 4))
      openNotebookActions(app)
      tap("Show document")
      tap("Open bookmarks")
      dismissBookmarks(app)
    } else {
      XCTAssertFalse(app.buttons["Mind maps"].exists)
    }
    notebookDocumentAction("Next page", in: app)
    tap("Document Options")
    let continuous = app.buttons["Continuous Scroll"]
    let single = app.buttons["Single Page"]
    XCTAssertTrue(continuous.waitForExistence(timeout: 5))
    XCTAssertTrue(continuous.isSelected)
    for item in [continuous, single, app.buttons["Import PDF Highlights…"], app.buttons["Replace PDF…"]] {
      XCTAssertTrue(item.isHittable && app.frame.contains(item.frame), item.debugDescription)
    }
    XCTAssertFalse(app.buttons["Restore Previous PDF"].exists)
    tap("Single Page")
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5))
    tap("Document tab Companion")
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 5))
    tapTabAction("All study documents")
    tap("Field notes")
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5))
    tap("Document Options")
    XCTAssertTrue(single.waitForExistence(timeout: 5))
    XCTAssertTrue(single.isSelected)
    tap("Continuous Scroll")
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5))
    let closeCompanion = app.buttons["Close tab Companion"]
    let strip = app.scrollViews["document.tabs"]
    if !closeCompanion.isHittable || !strip.frame.contains(closeCompanion.frame) { strip.swipeLeft() }
    tap("Close tab Companion")
    tap("Remove from notebook")
    XCTAssertFalse(app.buttons["Document tab Companion"].exists)
    XCTAssertFalse(app.buttons["All study documents"].exists)
    XCTAssertTrue(first.exists)
    tapTabAction("Add document")
    XCTAssertTrue(app.staticTexts["Add Existing Document"].waitForExistence(timeout: 5))
    let search = app.textFields["Search library documents…"]
    search.tap()
    search.typeText("unmatched")
    XCTAssertTrue(app.staticTexts["No matching documents found"].exists)
    search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 9) + "Compan")
    tap("Add Companion")
    tap("Manage")
    XCTAssertTrue(app.staticTexts["Manage Study Documents"].waitForExistence(timeout: 5))
    tap("Switch to Field notes")
    XCTAssertTrue(app.buttons["Switch to Companion"].waitForExistence(timeout: 5))
    tap("Done")
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5))
    tap("Manage Notebook Documents")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Notebook document manager"
    shot.lifetime = .keepAlways
    add(shot)
    tap("Detach Companion")
    XCTAssertFalse(app.buttons["Detach Companion"].exists)
    tap("Detach Field notes")
    XCTAssertTrue(app.staticTexts["No documents attached"].waitForExistence(timeout: 5))
    tap("Add Document…")
    tap("Add Field notes")
    tap("Done")
    XCTAssertTrue(first.waitForExistence(timeout: 6))
  }
}


// The card editor can be shorter than the keyboard and its organize rows.
private func assertWritingFieldVisible(_ field: XCUIElement, in app: XCUIApplication, lineOffset: CGFloat? = nil,
                                       below fixedHeader: XCUIElement? = nil,
                                       file: StaticString = #filePath, line: UInt = #line) {
  let header = fixedHeader ?? app.navigationBars["Edit Card"]
  let keyboard = app.keyboards.firstMatch
  let done = app.buttons["cardEditor.finishTyping"].firstMatch
  let fits = NSPredicate { _, _ in
    let top = header.frame.maxY
    var bottom = app.frame.maxY
    if keyboard.exists { bottom = min(bottom, keyboard.frame.minY) }
    if done.exists && app.frame.intersects(done.frame) { bottom = min(bottom, done.frame.minY) }
    if let lineOffset {
      let line = field.frame.minY + lineOffset
      return (line - 5) >= top && (line + 5) <= bottom
    }
    // Query one frame while the keyboard settles. Subtraction of fractional
    // origins can round a fully visible single line just below its height.
    let frame = field.frame
    let visibleHeight = min(frame.maxY, bottom) - max(frame.minY, top)
    return visibleHeight > 0 && visibleHeight + 0.001 >= min(80, frame.height, bottom - top - 8)
  }
  let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: fits, object: app)], timeout: 4)
  if result != .completed {
    let bar = done.exists ? done.frame : .null
    XCTFail("Input \(field.frame), header \(header.frame), keyboard \(keyboard.frame), Done \(bar)", file: file, line: line)
  }
}

private func tapCardEditorButton(_ label: String, in app: XCUIApplication,
                                 file: StaticString = #filePath, line: UInt = #line) {
  let form = app.collectionViews["cardEditor.form"].firstMatch
  let button = app.buttons[label].firstMatch
  if form.exists {
    let done = app.buttons["cardEditor.finishTyping"].firstMatch
    if done.exists && done.isHittable { done.tap() }
    for _ in 0..<5 {
      let bounds = form.frame.intersection(app.frame)
      let navigation = app.navigationBars.firstMatch
      let top = navigation.exists ? max(bounds.minY, navigation.frame.maxY) : bounds.minY
      let keyboard = app.keyboards.firstMatch
      let bottom = keyboard.exists ? min(bounds.maxY, keyboard.frame.minY) : bounds.maxY
      let visible = CGRect(x: bounds.minX, y: top, width: bounds.width, height: max(0, bottom - top))
      if button.exists && visible.contains(button.frame) && button.isHittable { break }
      let down = button.exists && button.frame.midY < visible.midY
      let shift = min(150, visible.height / 3)
      let origin = app.coordinate(withNormalizedOffset: .zero)
      // Stay in the form margin. Drags inside Add tag or a text editor can
      // be consumed by the field before the form scrolls.
      // On a landscape phone the form extends under the sensor housing.
      // Stay just outside the inset cells, inside the scrollable safe area.
      let gutter = max(bounds.minX + 8, form.cells.firstMatch.frame.minX - 8)
      let start = origin.withOffset(CGVector(dx: gutter, dy: visible.midY + (down ? -shift : shift)))
      let end = origin.withOffset(CGVector(dx: gutter, dy: visible.midY + (down ? shift : -shift)))
      start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
    }
  }
  XCTAssertTrue(button.waitForExistence(timeout: 5) && button.isHittable, label + app.debugDescription, file: file, line: line)
  button.tap()
}

private func openSelectedEditor(_ app: XCUIApplication) {
  let editor = app.navigationBars["Edit Card"]
  let edit = app.buttons["Edit selected card"]
  // PDFKit can deliver a highlight tap after the synthesized touch returns.
  let ready = NSPredicate { _, _ in editor.exists || (edit.exists && edit.isHittable) }
  let wait = XCTNSPredicateExpectation(predicate: ready, object: app)
  XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: 6), .completed, app.debugDescription)
  if !editor.exists { edit.tap() }
  XCTAssertTrue(editor.waitForExistence(timeout: 5), app.debugDescription)
}

extension MobileTests {
  func testSplitSelectionAndBranches() {
    checkSplitSelectionAndBranches(in: .portrait)
  }

  func testSplitSelectionAndBranchesInLandscape() {
    checkSplitSelectionAndBranches(in: .landscapeLeft)
  }

  private func checkSplitSelectionAndBranches(in orientation: UIDeviceOrientation) {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = orientation
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes,'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 12))
    notebook.tap()
    chooseStudyMode("Map", in: app)
    if !app.buttons["Document Options"].exists { notebookSetting("Show document", in: app) }
    let map = app.scrollViews["Mind map canvas"].firstMatch
    XCTAssertTrue(map.frame.contains(app.buttons["Active recall"].firstMatch.frame))
    let split = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    split.name = "Opening card in split"
    split.lifetime = .keepAlways
    add(split)
    tap("Active recall")
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 6))
    XCTAssertFalse(app.navigationBars["Edit Card"].exists)
    tap("Edit selected card")
    tap("Cancel")
    for (action, name) in [("New child", "An example of active recall"), ("New sibling", "Another example of active recall")] {
      tap(action)
      let title = app.descendants(matching: .any).matching(identifier: "Card title").firstMatch
      XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
      XCTAssertFalse(app.navigationBars["Edit Card"].exists)
      title.typeText(name)
      let field = title.frame
      XCTAssertTrue(map.frame.contains(field), "Title \(field) outside canvas \(map.frame)")
      if action == "New child" { captureNotebookShelf("Inline branch creation") }
      for label in ["Zoom in", "Zoom out", "Fit map", "Map overview", "Mind maps",
                    "New sibling", "New child", "Edit selected card", "Card row Link"] {
        let control = app.descendants(matching: .any).matching(identifier: label).firstMatch
        if control.exists && control.isHittable {
          XCTAssertFalse(field.intersects(control.frame), "\(label) \(control.frame) overlaps title \(field)")
        }
      }
      tap("Save card title")
      let created = app.buttons[name]
      XCTAssertTrue(created.waitForExistence(timeout: 5))
      let sibling = app.buttons["New sibling"].firstMatch
      XCTAssertTrue(sibling.waitForExistence(timeout: 5))
      XCTAssertTrue(sibling.isHittable && app.scrollViews["Mind map canvas"].firstMatch.frame.contains(sibling.frame))
    }
    chooseStudyMode("Outline", in: app)
    tap("Collapse")
    XCTAssertTrue(app.buttons["An example of active recall"].waitForNonExistence(timeout: 4))
    XCTAssertTrue(app.buttons["Another example of active recall"].waitForNonExistence(timeout: 4))
    tap("Expand")
    tap("Another example of active recall")
    tap("Edit selected card")
    XCTAssertEqual(app.textViews["Title"].value as? String, "Another example of active recall")
  }
}


// A split iPad reader can expose the same title in the map behind a sheet.
private func tapPresentedCard(_ title: String, in app: XCUIApplication) {
  let rows = app.collectionViews.buttons.matching(NSPredicate(format: "label == %@", title))
  XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 6), app.debugDescription)
  guard let row = rows.allElementsBoundByIndex.first(where: { $0.isHittable }) else {
    return XCTFail("No visible row for " + title + app.debugDescription)
  }
  XCTAssertTrue(app.frame.contains(row.frame))
  row.tap()
}


// On iPad, XCTest can report (-1, -1) for a visible SwiftUI Menu after
// changing shelves. Exercise the actual touch target and check its actions.
private func openShelfMenu(_ name: String, in app: XCUIApplication) {
  let menu = app.buttons[name]
  XCTAssertTrue(menu.waitForExistence(timeout: 10))
  // Landscape phones scroll the sidebar to preserve 44-point controls.
  if menu.frame.maxY > app.frame.maxY {
    app.buttons["library-Notes"].firstMatch.swipeUp()
  }
  XCTAssertTrue(menu.isEnabled && app.frame.contains(menu.frame), app.debugDescription)
  menu.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
}

private func openStudy(_ app: XCUIApplication) {
  let study = app.buttons["library-Study"]
  XCTAssertTrue(study.waitForExistence(timeout: 12))
  let ready = NSPredicate(format: "enabled == true")
  XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: study)], timeout: 12), .completed)
  XCTAssertTrue(app.frame.contains(study.frame))
  study.tap()
}

extension MobileTests {
  func testShelfDeletionConfirmsExplicitSelection() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTabs"]
    app.launch()
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 10), name)
      XCTAssertTrue(app.frame.insetBy(dx: -1, dy: -1).contains(item.frame), item.debugDescription)
      return item
    }
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func confirm(_ title: String, _ action: String, _ name: String) {
      let alert = app.alerts[title]
      XCTAssertTrue(alert.waitForExistence(timeout: 6), title)
      XCTAssertTrue(app.frame.insetBy(dx: -1, dy: -1).contains(alert.frame))
      XCTAssertTrue(alert.buttons[action].isHittable)
      capture(name)
      alert.buttons[action].tap()
      XCTAssertTrue(alert.waitForNonExistence(timeout: 6))
    }
    let first = button("book-Field notes")
    let second = button("book-Companion")
    openShelfMenu("Actions for Companion", in: app)
    button("Delete").tap()
    confirm("Delete Document?", "Cancel", "Single document deletion")
    XCTAssertTrue(second.exists)
    button("Select").tap()
    button("Select All").tap()
    capture("Shelf deletion actions")
    openShelfMenu("current-Bookshelf", in: app)
    button("Search documents").tap()
    let query = app.textFields["Search all folders and books"]
    query.tap()
    query.typeText("Field")
    XCTAssertTrue(second.waitForNonExistence(timeout: 5))
    button("Delete").tap()
    XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS 'hidden by search'"))
      .firstMatch.waitForExistence(timeout: 5))
    confirm("Delete 2 Items?", "Cancel", "Hidden selection warning")
    button("Cancel").tap()
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    XCTAssertTrue(first.isSelected && second.isSelected)
    device.orientation = .portrait
    let trash = button("Delete")
    XCTAssertGreaterThanOrEqual(trash.frame.width, 43.5)
    XCTAssertGreaterThanOrEqual(trash.frame.height, 43.5)
    capture("Portrait shelf deletion")
    trash.tap()
    confirm("Delete 2 Items?", "Delete 2 Items", "Batch deletion confirmation")
    XCTAssertTrue(button("Try a sample PDF").isHittable)
    XCTAssertFalse(first.exists || second.exists)
    XCTAssertTrue(button("Select").isEnabled)
  }

  func testAddShelfSelectionToStudy() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-largeStudy", "-sampleTabs"]
    app.launch()
    func button(_ title: String) -> XCUIElement {
      let item = app.buttons[title].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 10), title)
      XCTAssertTrue(app.frame.insetBy(dx: -1, dy: -1).contains(item.frame), item.debugDescription)
      return item
    }
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    let first = button("book-Field notes")
    let second = button("book-Companion")
    button("Select").tap()
    button("Select All").tap()
    let actions = ["Add to Study…", "Move to…", "Delete", "Cancel selection"].map(button)
    for item in actions {
      XCTAssertGreaterThanOrEqual(item.frame.height, 43.5)
      XCTAssertGreaterThanOrEqual(item.frame.width, 43.5)
    }
    for (a, b) in zip(actions, actions.dropFirst()) { XCTAssertLessThanOrEqual(a.frame.maxX, b.frame.minX) }
    capture("Study shelf actions")
    XCTAssertFalse(app.staticTexts["Page 1 of 441"].exists)
    XCTAssertFalse(app.buttons["Cloud options for Field notes"].exists)
    XCTAssertLessThanOrEqual(first.frame.maxY, actions[0].frame.minY)
    actions[0].tap()
    XCTAssertTrue(app.staticTexts["2 documents selected"].waitForExistence(timeout: 6))
    capture("Study shelf picker")
    button("Cancel").tap()
    XCTAssertTrue(first.isSelected && second.isSelected)
    device.orientation = .portrait
    button("Add to Study…").tap()
    button("New Notebook").tap()
    let field = app.textFields["Enter notebook name"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "Study Notebook")
    capture("Study shelf creation")
    button("Open in Study").tap()
    XCTAssertTrue(app.buttons["Document tab Field notes"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Document tab Companion"].exists)
    button("Back").tap()
    XCTAssertTrue(first.waitForExistence(timeout: 8))
    openShelfMenu("Actions for Field notes", in: app)
    button("Add to Study…").tap()
    XCTAssertTrue(app.staticTexts["1 document selected"].waitForExistence(timeout: 5))
    let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Study Notebook'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    row.tap()
    button("Open in Study").tap()
    let tab = app.buttons["Document tab Field notes"]
    XCTAssertTrue(tab.waitForExistence(timeout: 10))
    XCTAssertTrue(tab.isSelected)
    XCTAssertTrue(app.buttons["Document tab Companion"].exists)
  }

  func testShelfHeaderActionsAndFolderPath() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTabs"]
    app.launch()
    func button(_ label: String) -> XCUIElement {
      let item = app.buttons[label].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), label)
      XCTAssertTrue(app.frame.contains(item.frame), item.debugDescription)
      return item
    }
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    let book = button("book-Field notes")
    let other = button("book-Companion")
    let row = ["Import", "New Folder", "shelf.manageLibraries", "current-Bookshelf", "Select"].map(button)
    capture("Shelf header")
    for item in row {
      XCTAssertGreaterThanOrEqual(item.frame.height, 43.5, item.debugDescription)
      XCTAssertGreaterThanOrEqual(item.frame.width, 43.5, item.debugDescription)
      XCTAssertEqual(item.frame.midY, row[0].frame.midY, accuracy: 1)
    }
    for (first, second) in zip(row, row.dropFirst()) {
      XCTAssertLessThanOrEqual(first.frame.maxX, second.frame.minX)
    }
    row[2].tap()
    XCTAssertTrue(app.staticTexts["Manage Libraries"].waitForExistence(timeout: 5))
    button("Done").tap()
    button("Select").tap()
    button("Select All").tap()
    XCTAssertTrue(book.isSelected && other.isSelected)
    capture("Selected shelf header")
    openShelfMenu("current-Bookshelf", in: app)
    button("Search documents").tap()
    let query = app.textFields["Search all folders and books"]
    query.tap()
    query.typeText("FieldXYZ")
    XCTAssertTrue(app.staticTexts["No Documents Found"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Create Folder"].exists || app.buttons["Import to Folder…"].exists)
    query.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 3))
    XCTAssertTrue(book.waitForExistence(timeout: 5))
    button("Deselect All").tap()
    button("Cancel").tap()
    XCTAssertFalse(book.isSelected)
    XCTAssertTrue(other.isSelected)
    button("Done").tap()
    func create(_ action: String, _ name: String) {
      button(action).tap()
      let field = app.textFields["Folder Name"]
      XCTAssertTrue(field.waitForExistence(timeout: 5))
      field.typeText(name)
      button("Create").tap()
      button("folder-" + name).tap()
      _ = button("current-" + name)
    }
    create("New Folder", "Study")
    create("New Subfolder", "Read")
    capture("Nested shelf header")
    if app.frame.width > 1050 {
      let crumb = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'ancestor-'")).firstMatch
      XCTAssertTrue(crumb.isHittable)
      crumb.tap()
    } else {
      button("Up one level").tap()
    }
    _ = button("current-Study")
    button("Up one level").tap()
    openShelfMenu("current-Bookshelf", in: app)
    capture("Shelf folder picker")
    let nested = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Study / Read'")).firstMatch
    XCTAssertTrue(nested.isHittable && app.frame.contains(nested.frame))
    nested.tap()
    _ = button("current-Read")
    let longName = "Research and reading notes from the winter study group"
    create("New Subfolder", longName)
    button("Select").tap()
    let longRow = ["shelf.manageLibraries", "Up one level", "current-" + longName, "Folder actions",
                   "Done", "Select All"].map(button)
    XCTAssertFalse(button("Select All").isEnabled)
    for (first, second) in zip(longRow, longRow.dropFirst()) {
      XCTAssertLessThanOrEqual(first.frame.maxX, second.frame.minX + 0.5)
    }
    capture("Long shelf path")
    button("Done").tap()
    button("Up one level").tap()
    _ = button("current-Read")
  }

  func testShelfLibraryMenuResizesInPlace() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleLibraryMove"]
    app.launch()
    let book = app.buttons["book-Field notes"]
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    let sidebar = app.buttons["library-Document"].frame
    let cover = book.frame
    let panel = app.scrollViews["shelf.libraryMenu"].firstMatch
    func check(_ label: String, _ name: String, landscape: Bool) {
      let item = app.buttons[label].firstMatch
      let settled = NSPredicate { _, _ in
        guard panel.exists, item.exists, item.isHittable,
              (app.frame.width > app.frame.height) == landscape else { return false }
        let frame = panel.frame
        return frame.height >= 44 && frame.insetBy(dx: -1, dy: -1).contains(item.frame)
          && app.frame.contains(frame)
      }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: app)],
                                    timeout: 6), .completed, panel.debugDescription)
      XCTAssertGreaterThanOrEqual(item.frame.height, 44)
      XCTAssertFalse(app.statusBars.firstMatch.exists)
      XCTAssertEqual(panel.frame.width + 12, min(335, app.frame.width - 16), accuracy: 1)
      if landscape {
        XCTAssertEqual(panel.frame.minX - 6, sidebar.maxX + 6, accuracy: 1)
        XCTAssertLessThanOrEqual(panel.frame.maxY, app.frame.maxY - 15)
      } else if app.frame.width < 652 {
        XCTAssertEqual(panel.frame.minX - 6, app.frame.minX + 8, accuracy: 1)
        XCTAssertLessThan(panel.frame.minY, app.frame.midY)
      }
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    openShelfMenu("Library options", in: app)
    check("Libraries…", "Shelf library actions", landscape: true)
    XCTAssertFalse(book.isHittable)
    app.buttons["Libraries…"].tap()
    check("Archive", "Shelf libraries", landscape: true)
    XCTAssertFalse(app.buttons["Library Tools…"].exists)
    device.orientation = .portrait
    check("Archive", "Portrait libraries", landscape: false)
    app.buttons["Back from Libraries"].tap()
    check("Library Tools…", "Portrait library actions", landscape: false)
    app.buttons["Library Tools…"].tap()
    check("Share database snapshot", "Portrait library tools", landscape: false)
    device.orientation = .landscapeLeft
    check("New library", "Landscape library tools", landscape: true)
    app.buttons["Back from Library Tools"].tap()
    app.buttons["Open MarginNote Database or Backup…"].tap()
    XCTAssertTrue(app.alerts.buttons["Current Library"].waitForExistence(timeout: 5))
    app.alerts.buttons["Cancel"].tap()
    openShelfMenu("Library options", in: app)
    XCTAssertTrue(panel.waitForExistence(timeout: 5))
    // The phone menu covers the first book. On iPad an outside tap on
    // the book must only dismiss the menu, without opening the reader.
    let point = panel.frame.insetBy(dx: -6, dy: -6).intersects(cover)
      ? CGVector(dx: 0.86, dy: 0.4)
      : CGVector(dx: (cover.midX - app.frame.minX) / app.frame.width,
                 dy: (cover.midY - app.frame.minY) / app.frame.height)
    app.coordinate(withNormalizedOffset: point).tap()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    XCTAssertTrue(book.isHittable)
    openShelfMenu("Library options", in: app)
    app.buttons["Libraries…"].tap()
    app.typeKey("l", modifierFlags: [.command, .shift])
    XCTAssertTrue(app.buttons["Back from Libraries"].isHittable)
    XCTAssertFalse(app.staticTexts["Manage Libraries"].exists)
  }

  func testShelfSidebarImportAndHelp() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTabs"]
    app.launch()
    let book = app.buttons["book-Field notes"]
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    openShelfMenu("Library options", in: app)
    app.buttons["Help & Feedback"].firstMatch.tap()
    let help = app.navigationBars["Library help"]
    XCTAssertTrue(help.waitForExistence(timeout: 5), app.debugDescription)
    let search = app.textFields["Search the guide"].firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
    search.tap()
    search.typeText("mirror")
    let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Set up a mirror'")).firstMatch
    XCTAssertTrue(result.waitForExistence(timeout: 5), app.debugDescription)
    captureNotebookShelf("Workflow search")
    search.typeText("\n")
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    XCTAssertTrue(result.isHittable && app.frame.contains(result.frame), app.debugDescription)
    captureNotebookShelf("Workflow guide")
    help.buttons.firstMatch.tap()
    XCTAssertTrue(book.waitForExistence(timeout: 5))
    openShelfMenu("Library options", in: app)
    app.buttons["Import Document…"].firstMatch.tap()
    let cancel = app.buttons["Cancel"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 10))
    cancel.tap()
    XCTAssertTrue(book.isHittable)
  }

  func testShelfSearchKeepsSidebarReachable() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTabs"]
    app.launch()
    openStudy(app)
    app.buttons["Search notebooks"].tap()
    let query = app.textFields["Search Study"]
    XCTAssertTrue(query.waitForExistence(timeout: 6))
    query.tap()
    query.typeText("Field")
    XCTAssertEqual(query.value as? String, "Field")
    let reference = app.buttons["library-Reference"]
    let keyboard = app.keyboards.firstMatch
    if keyboard.exists && reference.frame.maxY > keyboard.frame.minY {
      app.buttons["library-Study"].swipeUp()
    }
    XCTAssertTrue(reference.isHittable)
    if keyboard.exists { XCTAssertLessThanOrEqual(reference.frame.maxY, keyboard.frame.minY + 1) }
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Study sidebar search"
    shot.lifetime = .keepAlways
    add(shot)
    reference.tap()
    XCTAssertTrue(app.buttons["Open Bibliography…"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["library-Reference"].isSelected)
  }

  // Device orientation changes before the accessibility frames finish rotating.
  private func rotateShelf(_ app: XCUIApplication, to orientation: UIDeviceOrientation) {
    let document = app.buttons["library-Document"].firstMatch
    let study = app.buttons["library-Study"].firstMatch
    XCUIDevice.shared.orientation = orientation
    let settled = NSPredicate { _, _ in
      guard document.exists, study.exists, (app.frame.width > app.frame.height) == orientation.isLandscape
      else { return false }
      return app.frame.width < 652
        ? abs(document.frame.midY - study.frame.midY) <= 1
        : abs(document.frame.midX - study.frame.midX) <= 1 && abs(document.frame.width - 72) <= 1
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: app)],
                                  timeout: 5), .completed)
  }

  func testLargeTextLibraryTabsAcrossRotation() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let previous = device.orientation
    device.orientation = .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-emptyShelf",
                           "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
    app.launch()
    let names = ["Document", "Study", "Notes", "Review", "Reference"]
    let tabs = names.map { app.buttons["library-" + $0].firstMatch }
    XCTAssertTrue(tabs[0].waitForExistence(timeout: 12))
    func check(_ name: String) {
      let row = app.frame.width < 652
      var previous = app.buttons["Search library"].firstMatch.frame
      for (label, tab) in zip(names, tabs) {
        XCTAssertEqual(tab.label, label)
        XCTAssertTrue(tab.isHittable && app.frame.insetBy(dx: -1, dy: -1).contains(tab.frame))
        XCTAssertGreaterThanOrEqual(tab.frame.height, 43.5)
        if row {
          XCTAssertGreaterThanOrEqual(tab.frame.minX, previous.maxX - 0.5)
          XCTAssertGreaterThanOrEqual(tab.frame.width, 43.5)
        } else {
          XCTAssertGreaterThanOrEqual(tab.frame.minY, previous.maxY - 0.5)
          XCTAssertEqual(tab.frame.width, 72, accuracy: 1)
        }
        previous = tab.frame
      }
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    check("Large text library tabs")
    tabs[3].tap()
    XCTAssertTrue(tabs[3].isSelected)
    rotateShelf(app, to: .landscapeLeft)
    check("Large text library sidebar")
    XCTAssertTrue(tabs[3].isSelected)
    rotateShelf(app, to: .portrait)
    XCTAssertTrue(tabs[3].isSelected)
    tabs[0].tap()
    XCTAssertTrue(app.staticTexts["No Documents"].waitForExistence(timeout: 5))
    check("Restored large text library tabs")
  }

  func testBookshelfRotationKeepsActionsAndSelection() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTabs"]
    app.launch()
    let book = app.buttons["book-Field notes"]
    let actions = app.buttons["Actions for Field notes"].firstMatch
    let document = app.buttons["library-Document"]
    let study = app.buttons["library-Study"]
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func checkLandscape() {
      XCTAssertTrue(actions.waitForExistence(timeout: 8))
      let controls = [app.buttons["Search library"].firstMatch, app.buttons["Quick Fleeting Capture"],
                      document, study, app.buttons["library-Notes"],
                      app.buttons["library-Review"], app.buttons["library-Reference"],
                      app.buttons["Library options"].firstMatch]
      // SwiftUI menu wrappers can report no hit point on iPad. Exercise both
      // menus at their measured centers and check the resulting actions below.
      for control in controls.dropLast() + [book, app.buttons["Select"].firstMatch] {
        XCTAssertTrue(control.isHittable, control.debugDescription)
        // The rotated window's origin can differ from zero by a fraction of a pixel.
        XCTAssertTrue(app.frame.insetBy(dx: -0.5, dy: -0.5).contains(control.frame), control.debugDescription)
      }
      for (upper, lower) in zip(controls, controls.dropFirst()) {
        XCTAssertLessThanOrEqual(upper.frame.maxY, lower.frame.minY + 1)
        XCTAssertEqual(upper.frame.midX, lower.frame.midX, accuracy: 2)
      }
      XCTAssertEqual(document.frame.width, 72, accuracy: 1)
      if app.frame.height >= 600 {
        // Keep each sidebar destination compact around its icon and label with breathing room in the rail.
        XCTAssertGreaterThanOrEqual(document.frame.height, 44)
        XCTAssertLessThanOrEqual(document.frame.height, 68)
        let tabs = app.buttons["library-Reference"].frame.maxY - document.frame.minY
        XCTAssertLessThan(tabs, app.frame.height * 0.6)
      }
      XCTAssertLessThan(document.frame.maxX, book.frame.minX)
      XCTAssertGreaterThanOrEqual(actions.frame.minY, book.frame.maxY)
    }
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    capture("Landscape bookshelf")
    checkLandscape()
    openShelfMenu("Library options", in: app)
    capture("Landscape library options")
    let mainRows = ["Open MarginNote Database or Backup…", "Libraries…", "Manage Libraries…",
                    "Import Document…", "Library Tools…", "Help & Feedback"]
    let mainPositions = mainRows.map { app.buttons[$0].firstMatch.frame.midY }
    for (first, next) in zip(mainPositions, mainPositions.dropFirst()) { XCTAssertLessThan(first, next) }
    app.buttons["Library Tools…"].tap()
    let create = app.buttons["New library"].firstMatch
    XCTAssertTrue(create.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(create.frame))
    capture("Landscape library tools")
    let rows = ["New library",
                "Import library folder", "Export library with files",
                "Import SQLite snapshot", "Share database snapshot"]
    let positions = rows.map { app.buttons[$0].firstMatch.frame.midY }
    for (first, next) in zip(positions, positions.dropFirst()) { XCTAssertLessThan(first, next) }
    create.tap()
    app.alerts.buttons["Cancel"].firstMatch.tap()
    book.tap()
    let back = app.buttons["Back"].firstMatch
    XCTAssertTrue(back.waitForExistence(timeout: 8))
    back.tap()
    XCTAssertTrue(book.waitForExistence(timeout: 6))
    app.buttons["Select"].firstMatch.tap()
    book.tap()
    XCTAssertTrue(book.isSelected)
    func rotate(_ orientation: UIDeviceOrientation) {
      rotateShelf(app, to: orientation)
      XCTAssertTrue(book.isSelected)
    }
    rotate(.portrait)
    capture("Portrait bookshelf selection")
    rotate(.landscapeRight)
    app.buttons["Done"].firstMatch.tap()
    checkLandscape()
    capture("Restored bookshelf")
    openShelfMenu("Actions for Field notes", in: app)
    let rename = app.buttons["Rename…"].firstMatch
    XCTAssertTrue(rename.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(rename.frame))
    capture("Landscape book actions")
    rename.tap()
    // On the Mini the keyboard moves the dialog after Cancel becomes hittable.
    let title = app.textFields["Document Title"].firstMatch
    let cancel = app.buttons["Cancel"].firstMatch
    var previousFrame: CGRect?
    let ready = NSPredicate { _, _ in
      guard title.exists, cancel.exists, cancel.isHittable else { return false }
      let frame = cancel.frame
      defer { previousFrame = frame }
      return frame == previousFrame && app.frame.contains(frame)
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: app)],
                                  timeout: 6), .completed)
    cancel.tap()
    XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    book.tap()
    XCTAssertTrue(back.waitForExistence(timeout: 8))
  }

  func testLibraryLayoutAndBookActions() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTabs"]
    app.launch()
    let first = app.buttons["book-Companion"]
    let second = app.buttons["book-Field notes"]
    XCTAssertTrue(first.waitForExistence(timeout: 12))
    XCTAssertTrue(second.waitForExistence(timeout: 6))
    let document = app.buttons["library-Document"]
    let study = app.buttons["library-Study"]
    for control in [first, second, document, study, app.buttons["library-Reference"]] {
      XCTAssertTrue(control.isHittable && app.frame.contains(control.frame), control.debugDescription)
    }
    XCTAssertTrue((147...171).contains(first.frame.width))
    XCTAssertEqual(first.frame.minY, second.frame.minY, accuracy: 1)
    XCTAssertGreaterThanOrEqual(abs(first.frame.midX - second.frame.midX), first.frame.width + 23)
    if app.frame.width >= 652 {
      XCTAssertEqual(document.frame.width, 72, accuracy: 1)
      XCTAssertEqual(document.frame.midX, study.frame.midX, accuracy: 1)
      XCTAssertLessThan(document.frame.midY, study.frame.midY)
      XCTAssertGreaterThanOrEqual(first.frame.minX, document.frame.maxX + 27)
    } else {
      XCTAssertEqual(document.frame.midY, study.frame.midY, accuracy: 1)
      XCTAssertGreaterThan(document.frame.minY, first.frame.maxY)
    }
    app.buttons["Actions for Companion"].firstMatch.tap()
    let rename = app.buttons["Rename…"].firstMatch
    XCTAssertTrue(rename.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(rename.frame))
    rename.tap()
    let title = app.textFields["Document Title"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    XCTAssertEqual(title.value as? String, "Companion")
    let cancel = app.buttons["Cancel"].firstMatch
    XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 5))
    tapVisibleCenter(cancel, in: app)
    XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    second.tap()
    XCTAssertTrue(app.buttons["Back"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
  }
}


extension MobileTests {
  private func checkLinkedCardActions(in app: XCUIApplication, capture: String) {
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let edit = app.buttons["Edit selected card"].firstMatch
    let comment = app.buttons["Card row Add Comment"].firstMatch
    let ready = NSPredicate { _, _ in
      canvas.exists && edit.exists && comment.exists && edit.isHittable && comment.isHittable
        && canvas.frame.insetBy(dx: -1, dy: -1).contains(edit.frame) && app.frame.contains(comment.frame)
    }
    let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: app)], timeout: 6)
    captureNotebookShelf(capture)
    XCTAssertEqual(result, .completed, app.debugDescription)
  }

  func testLinkedPreviewLayers() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = tablet ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText", "-sampleLinkedLayers"]
    app.launch()
    // The notebook behind the sheet also contains the anchor and layer picker.
    let preview = app.descendants(matching: .any)["Linked map preview"].firstMatch
    func button(_ name: String) -> XCUIElement {
      let item = preview.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), name)
      return item
    }
    let book = app.buttons["book-Field notes"].firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 10))
    book.tap()
    chooseStudyMode("Map", in: app)
    let source = app.buttons["Active recall"].firstMatch
    XCTAssertTrue(source.waitForExistence(timeout: 8))
    let scale = source.frame.width / 220
    let child = "Child Map Review"
    XCTAssertTrue(app.buttons[child].firstMatch.exists)
    source.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: 32 * scale, dy: 47 * scale)).tap()
    let center = button("Center Linked Note")
    let prompt = button("Review prompt")
    XCTAssertTrue(prompt.isSelected && prompt.isHittable)
    let previewSource = preview.buttons["Active recall"].firstMatch
    XCTAssertFalse(previewSource.exists)
    XCTAssertEqual(button("Map zoom percentage").label, "100%")
    let canvas = preview.scrollViews["Mind map canvas"].firstMatch
    let picker = button("Mind maps")
    func choices() -> XCUIElement {
      tapVisibleCenter(picker, in: app)
      let rows = preview.descendants(matching: .any)["Map layer choices"].firstMatch
      XCTAssertTrue(rows.waitForExistence(timeout: 5))
      XCTAssertTrue(preview.frame.contains(rows.frame))
      return rows
    }
    XCTAssertEqual(picker.value as? String, child)
    for item in [picker, button("map.mode.drag"), button("map.mode.select")] {
      XCTAssertTrue(item.isHittable && canvas.frame.contains(item.frame), item.identifier)
    }
    captureNotebookShelf("Linked child map")
    let menu = choices()
    let main = menu.buttons["Main MindMap"]
    XCTAssertTrue(menu.buttons[child].isSelected)
    XCTAssertTrue(canvas.frame.contains(main.frame) && canvas.frame.contains(menu.buttons[child].frame))
    XCTAssertGreaterThanOrEqual(main.frame.height, 44)
    for name in ["New MindMap Layer…", "Edit " + child, "Move cards", "Use freeform layout"] {
      XCTAssertFalse(menu.buttons[name].exists, name)
    }
    captureNotebookShelf("Read-only map choices")
    main.tap()
    XCTAssertTrue(previewSource.waitForExistence(timeout: 6))
    XCTAssertFalse(prompt.exists)
    button(child).tap()
    XCTAssertTrue(prompt.waitForExistence(timeout: 6))
    button("Main map").tap()
    XCTAssertTrue(previewSource.waitForExistence(timeout: 6))
    let field = preview.textFields["Find a note"].firstMatch
    field.tap()
    field.typeText("review prompt")
    let find = button("Find")
    XCTAssertGreaterThanOrEqual(find.frame.height, 44)
    find.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
    XCTAssertTrue(prompt.waitForExistence(timeout: 6) && prompt.isSelected)
    XCTAssertEqual(picker.value as? String, child)
    button("map.mode.select").tap()
    button("Select all cards").tap()
    XCTAssertEqual(app.staticTexts["map.selection.count"].firstMatch.label, "2 selected")
    XCTAssertFalse(picker.exists)
    button("Finish selecting").tap()
    rotate(app, to: tablet ? .portrait : .landscapeLeft, showing: picker)
    let rotated = choices()
    XCTAssertTrue(rotated.buttons[child].isSelected)
    XCTAssertTrue(canvas.frame.contains(rotated.buttons[child].frame))
    captureNotebookShelf("Rotated linked map choices")
    rotated.buttons["Main MindMap"].tap()
    XCTAssertTrue(previewSource.waitForExistence(timeout: 6))
    center.tap()
    XCTAssertTrue(prompt.waitForExistence(timeout: 6) && prompt.isSelected)
    let close = button("Close")
    XCTAssertGreaterThanOrEqual(close.frame.height, 44)
    close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
    XCTAssertTrue(preview.waitForNonExistence(timeout: 6))
    XCTAssertTrue(source.waitForExistence(timeout: 6))
    app.buttons[child].firstMatch.tap()
    XCTAssertTrue(app.buttons["Expand"].firstMatch.waitForExistence(timeout: 6))
    XCTAssertFalse(app.buttons["Review prompt"].firstMatch.exists)
  }

  func testInlineMapPassageLinks() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    if UIDevice.current.userInterfaceIdiom == .pad { device.orientation = .landscapeLeft }
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    func button(_ name: String) -> XCUIElement {
      let element = app.buttons[name].firstMatch
      XCTAssertTrue(element.waitForExistence(timeout: 8), name + app.debugDescription)
      return element
    }
    func tapFirstBodyLine(_ card: XCUIElement) {
      let scale = card.frame.width / 220
      // Tap the displayed label inside the body, just below its title strip.
      let point = card.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 32 * scale, dy: 47 * scale))
      XCTAssertTrue(app.frame.contains(point.screenPoint))
      point.tap()
    }
    button("book-Field notes").tap()
    chooseStudyMode("Map", in: app)
    let source = button("Active recall")
    XCTAssertFalse(app.buttons["Review prompt"].exists)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Emphasis and note link"
    shot.lifetime = .keepAlways
    add(shot)
    tapFirstBodyLine(source)
    let center = button("Center Linked Note")
    XCTAssertTrue(app.frame.contains(center.frame))
    for name in ["Close", "Open in Main MindMap", "Find"] {
      let control = button(name)
      XCTAssertTrue(control.isHittable && app.frame.contains(control.frame), name)
    }
    let previewShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    previewShot.name = "Linked MindMap preview"
    previewShot.lifetime = .keepAlways
    add(previewShot)
    let prompt = button("Review prompt")
    XCTAssertTrue(prompt.isSelected)
    XCTAssertFalse(app.navigationBars["Edit Card"].exists)
    button("Close").tap()
    XCTAssertFalse(app.buttons["Review prompt"].exists)
    tapFirstBodyLine(source)
    _ = button("Center Linked Note")
    tapFirstBodyLine(button("Review prompt"))
    XCTAssertTrue(button("Next session").isSelected)
    center.tap()
    XCTAssertTrue(button("Review prompt").isSelected)
    let field = app.textFields["Find a note"]
    field.tap()
    field.typeText("Active recall\n")
    XCTAssertTrue(button("Active recall").isSelected)
    center.tap()
    tapFirstBodyLine(button("Review prompt"))
    button("Open in Main MindMap").tap()
    XCTAssertFalse(app.buttons["Center Linked Note"].exists)
    XCTAssertTrue(button("Next session").isSelected)
    XCTAssertFalse(app.navigationBars["Edit Card"].exists)
    checkLinkedCardActions(in: app, capture: "Linked notebook actions")
    button("Back").tap()
    XCTAssertFalse(app.buttons["Review prompt"].exists)
    tapFirstBodyLine(source)
    // Follow a second link, then tap the empty paper above its only card.
    // With no selection the Mac opens the original link, even across notebooks.
    tapFirstBodyLine(button("Review prompt"))
    let next = button("Next session")
    XCTAssertTrue(next.isSelected)
    let paper = next.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
      .withOffset(CGVector(dx: 0, dy: -48))
    XCTAssertGreaterThan(paper.screenPoint.y, center.frame.maxY)
    paper.tap()
    XCTAssertTrue(next.exists && !next.isSelected)
    let open = button("Open in Main MindMap")
    captureNotebookShelf("Linked preview after deselection")
    XCTAssertTrue(open.isEnabled && open.isHittable && app.frame.contains(open.frame))
    XCTAssertGreaterThanOrEqual(open.frame.height, 44)
    XCTAssertFalse(open.frame.intersects(button("Close").frame))
    open.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
    XCTAssertTrue(button("Review prompt").isSelected)
    XCTAssertFalse(app.buttons["Center Linked Note"].exists)
    checkLinkedCardActions(in: app, capture: "Linked card actions")
  }

  func testCardCopyActions() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleCardCopy"]
    app.launch()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + app.debugDescription)
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), label + app.debugDescription)
      button.tap()
    }
    func checkPaste(_ expected: String) {
      if !app.buttons["New card"].firstMatch.isHittable { openNotebookActions(app) }
      tap("New card")
      let title = app.textViews["Title"]
      XCTAssertTrue(title.waitForExistence(timeout: 5))
      title.tap()
      if UIDevice.current.userInterfaceIdiom == .pad {
        // With the hardware keyboard bar visible, a long press on an empty
        // iPad text view can leave only the caret. Paste into the focused field.
        app.typeKey(.command, modifierFlags: [])
        app.typeKey("v", modifierFlags: .command)
      } else {
        title.press(forDuration: 1)
        let paste = app.descendants(matching: .any).matching(identifier: "Paste").firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5), app.debugDescription)
        paste.tap()
      }
      XCTAssertEqual(title.value as? String, expected)
      tap("Cancel")
    }
    tap("book-Field notes")
    chooseStudyMode("Map", in: app)
    tap("Lecture")
    for (label, expected) in [("Copy Title", "Lecture"), ("Copy Note Content", "Quoted passage"),
                              ("Copy Video Timestamp", "1:01:02")] {
      openNotebookActions(app)
      tap("Copy from Card")
      if label == "Copy Title" {
        let timestamp = app.buttons["Copy Video Timestamp"].firstMatch
        XCTAssertTrue(timestamp.waitForExistence(timeout: 5))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "Card copy menu"
        shot.lifetime = .keepAlways
        add(shot)
      }
      tap(label)
      checkPaste(expected)
    }
    chooseStudyMode("Outline", in: app)
    app.buttons["Reading"].firstMatch.press(forDuration: 1)
    XCTAssertTrue(app.buttons["Copy Note Content"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Copy Video Timestamp"].exists)
    tap("Copy Note Content")
    checkPaste("Page note")
  }

  private func checkScaledCardRow(_ app: XCUIApplication, width: CGFloat) {
    let row = app.otherElements["Selected card actions"].firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    // The accessibility group omits decorative padding and the corner.
    // Check every button relative to the actual card edges.
    let card = app.scrollViews["Mind map canvas"].firstMatch.buttons.matching(
      NSPredicate(format: "selected == true")).firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 4))
    let scale = width / 220
    XCTAssertEqual(card.frame.width, width, accuracy: 1)
    let frame = CGRect(x: card.frame.minX, y: card.frame.maxY - 27 * scale, width: width, height: 27 * scale)
    XCTAssertEqual(row.frame.maxY, card.frame.maxY, accuracy: 1)
    XCTAssertEqual(row.frame.height, frame.height, accuracy: 1)
    XCTAssertTrue(app.scrollViews["Mind map canvas"].firstMatch.frame.insetBy(dx: -1, dy: -1).contains(frame))
    let names = ["Add Sibling Note (Return)", "Add Child Note (Tab)", "Add to Review Deck",
                 "Add Comment", "Link", "Merge", "Branch Style"]
    for (index, name) in names.enumerated() {
      let button = app.buttons["Card row " + name].firstMatch
      XCTAssertTrue(button.exists, name)
      XCTAssertEqual(button.frame.height, frame.height, accuracy: 1, name)
      XCTAssertEqual(button.frame.midX, frame.minX + (17.5 + 26 * CGFloat(index)) * scale, accuracy: 1, name)
      XCTAssertEqual(button.frame.midY, frame.midY, accuracy: 1, name)
      XCTAssertTrue(frame.insetBy(dx: -1, dy: -1).contains(button.frame), name)
      if name != "Merge" { XCTAssertTrue(button.isHittable, name) }
    }
  }

  func testCardRowWithAccessibilityText() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapDrag",
                           "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    let zoom = app.buttons["Map zoom percentage"].firstMatch
    XCTAssertTrue(zoom.waitForExistence(timeout: 5))
    zoom.tap()
    app.buttons["Observe"].firstMatch.tap()
    let sibling = app.buttons["Card row Add Sibling Note (Return)"].firstMatch
    XCTAssertTrue(sibling.waitForExistence(timeout: 5))
    XCTAssertEqual(zoom.label, "100%")
    checkScaledCardRow(app, width: 220)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Accessible card action row"
    shot.lifetime = .keepAlways
    add(shot)
    sibling.tap()
    let title = app.descendants(matching: .any)["Card title"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    title.typeText("Compare this with earlier notes")
    app.buttons["Save card title"].tap()
    XCTAssertTrue(app.buttons["Compare this with earlier notes"].waitForExistence(timeout: 5))
  }

  func testSelectedCardActionRow() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    if UIDevice.current.userInterfaceIdiom == .pad { device.orientation = .landscapeLeft }
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapDrag"]
    app.launch()
    func button(_ id: String) -> XCUIElement {
      let matches = app.buttons.matching(identifier: id)
      XCTAssertTrue(matches.firstMatch.waitForExistence(timeout: 7), id + app.debugDescription)
      return matches.allElementsBoundByIndex.first(where: \.isHittable) ?? matches.firstMatch
    }
    func tap(_ id: String) {
      let item = button(id)
      XCTAssertTrue(item.isHittable && app.frame.contains(item.frame), id + app.debugDescription)
      item.tap()
    }
    tap("book-Field notes")
    chooseStudyMode("Map", in: app)
    // Fit can open below the attachment threshold on compact screens.
    tap("Map zoom percentage")
    tap("Observe")
    let canvas = app.scrollViews["Mind map canvas"]
    let comment = button("Card row Add Comment")
    XCTAssertTrue(canvas.frame.contains(comment.frame))
    checkScaledCardRow(app, width: 220)
    XCTAssertLessThan(comment.frame.midX, button("Card row Link").frame.midX)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Selected card actions"
    shot.lifetime = .keepAlways
    add(shot)
    tap("Card row Add Comment")
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 7))
    tap("Cancel")
    tap("Card row Link")
    XCTAssertTrue(app.navigationBars["Text links"].waitForExistence(timeout: 7))
    tap("Add link to notes")
    tap("Field notes")
    tap("Practice")
    tap("Save")
    tap("Card row Link")
    XCTAssertTrue(button("Save and open linked card").isHittable)
    tap("Remove")
    tap("Cancel")
    tap("Card row Link")
    XCTAssertTrue(app.buttons["Save and open linked card"].waitForExistence(timeout: 7))
    tap("Cancel")
    tap("Card row Branch Style")
    if app.buttons["Change color"].exists {
      XCTAssertEqual(button("Change color").value as? String, "Green")
    } else { XCTAssertTrue(button("Color Green").isSelected) }
    // Opening Fit can start above 100%. Exercise the same zoom levels
    // on every screen by starting the zoom steps at Actual Size.
    tap("Map zoom percentage")
    for _ in 0..<3 { tap("Zoom out") }
    checkScaledCardRow(app, width: button("Observe").frame.width)
    tap("Card row Link")
    tap("Cancel")
    for _ in 0..<3 { tap("Zoom in") }
    XCTAssertTrue(canvas.frame.contains(button("Card row Link").frame))
    for _ in 0..<2 { tap("Zoom in") }
    XCTAssertTrue(button("Card row Add Child Note (Tab)").isHittable)
    XCTAssertTrue(button("Card row Add to Review Deck").isHittable)
  }

  func testContinuousMapBranchEditing() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    app.buttons["Map zoom percentage"].firstMatch.tap()
    app.buttons["Active recall"].firstMatch.tap()
    app.buttons["New child"].firstMatch.tap()
    let field = app.descendants(matching: .any)["Card title"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.typeText("An example helps us learn")
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let sibling = app.buttons["Card row Add Sibling Note (Return)"].firstMatch
    let edit = app.buttons["Edit selected card"].firstMatch
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    capture("Typing child title")
    for button in [sibling, edit] {
      XCTAssertTrue(button.waitForExistence(timeout: 4))
      XCTAssertTrue(button.isHittable && canvas.frame.contains(button.frame))
      XCTAssertFalse(button.frame.intersects(field.frame))
    }
    sibling.tap()
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.typeText("Another example helps us learn")
    XCTAssertEqual(field.value as? String, "Another example helps us learn")
    app.buttons["Save card title"].tap()
    XCTAssertTrue(app.buttons["Another example helps us learn"].waitForExistence(timeout: 5))
    XCTAssertTrue(edit.isHittable && canvas.frame.contains(edit.frame))
    XCTAssertTrue(sibling.isHittable && canvas.frame.contains(sibling.frame))
    capture("Saved sibling title")
    edit.tap()
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 5))
    XCTAssertEqual(app.textViews["Title"].value as? String, "Another example helps us learn")
    app.buttons["Cancel"].firstMatch.tap()
    // Closing the child editor after inserting its sibling would put
    // the first rename ahead of the second creation in the undo stack.
    let undo = app.buttons["Undo"].firstMatch
    XCTAssertEqual(undo.value as? String, "Undo Edit Title")
    undo.tap()
    XCTAssertEqual(undo.value as? String, "Undo Create Note")
    undo.tap()
    XCTAssertTrue(app.buttons["An example helps us learn"].waitForExistence(timeout: 5))
    XCTAssertEqual(undo.value as? String, "Undo Edit Title")
    app.buttons["Redo"].firstMatch.tap()
    app.buttons["Redo"].firstMatch.tap()
    chooseStudyMode("Outline", in: app)
    XCTAssertTrue(app.buttons["An example helps us learn"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Another example helps us learn"].exists)
    app.buttons["Collapse"].firstMatch.tap()
    XCTAssertTrue(app.buttons["An example helps us learn"].waitForNonExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Another example helps us learn"].exists)
  }

  func testInlineMapTitle() {
    checkInlineMapTitle(in: .portrait)
  }

  func testInlineMapTitleInLandscape() {
    checkInlineMapTitle(in: .landscapeLeft)
  }

  private func checkInlineMapTitle(in orientation: UIDeviceOrientation) {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    app.launch()
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 6), name + app.debugDescription)
      return item
    }
    button("book-Field notes").tap()
    chooseStudyMode("Map", in: app)
    func edit(_ name: String) -> XCUIElement {
      let header = button(name).coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.1))
      header.doubleTap()
      let field = app.descendants(matching: .any).matching(identifier: "Card title").firstMatch
      XCTAssertTrue(field.waitForExistence(timeout: 6), app.debugDescription)
      let canvas = app.scrollViews["Mind map canvas"]
      let save = button("Save card title")
      let visible = NSPredicate { _, _ in
        canvas.frame.contains(field.frame) && field.frame.maxY <= save.frame.minY && field.isEnabled
      }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visible, object: app)],
                                    timeout: 5), .completed, "Title \(field.frame) in canvas \(canvas.frame)")
      // In landscape AX can return no hit point above the keyboard even
      // when the text input has focus. Exercise the visible field directly.
      tapVisibleCenter(field, in: app)
      XCTAssertFalse(app.navigationBars["Edit Card"].exists)
      return field
    }
    let field = edit("Active recall")
    let saved = "Practice helps us remember ideas"
    field.typeText(saved)
    XCTAssertEqual(field.value as? String, saved, "The excerpt should stay in the card body.")
    XCTAssertTrue(app.scrollViews["Mind map canvas"].frame.contains(field.frame))
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Inline card title"
    shot.lifetime = .keepAlways
    add(shot)
    let done = button("Save card title")
    XCTAssertTrue(done.isEnabled)
    tapVisibleCenter(done, in: app)
    let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: button(saved))
    XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed)
    button("Undo").tap()
    XCTAssertTrue(button("Active recall").isHittable)
    button("Redo").tap()
    button(saved).tap()
    XCTAssertTrue(button("Card row Link").isHittable)
    let reopened = edit(saved)
    reopened.typeText(" discard")
    let cancel = button("Cancel card title")
    XCTAssertTrue(cancel.isEnabled)
    tapVisibleCenter(cancel, in: app)
    XCTAssertTrue(button(saved).isHittable)
    XCTAssertTrue(button("Card row Link").isHittable)
    XCTAssertTrue(button("Edit selected card").isHittable)
  }

  func testMapTapBlankPaperClearsSelection() {
    checkMapDeselection(in: .portrait)
  }

  func testMapTapBlankPaperClearsSelectionInLandscape() {
    checkMapDeselection(in: .landscapeLeft, freeform: true)
  }

  func testMapTreeSelectionKeepsCornerControlsAccessible() {
    checkMapDeselection(in: .landscapeLeft, freeform: false)
  }

  private func checkMapDeselection(in orientation: UIDeviceOrientation, freeform: Bool = false) {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview", "-freeformMap", freeform ? "YES" : "NO",
                           "-stackNotebookPanes", "NO", "-notebookWidthFraction", "0.5"]
    app.launch()
    let book = app.buttons["book-Field notes"].firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 8))
    book.tap()
    chooseStudyMode("Map", in: app)
    let card = app.buttons["Active recall"].firstMatch
    let toolbar = app.buttons["Edit selected card"].firstMatch
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 6))
    card.tap()
    XCTAssertTrue(toolbar.waitForExistence(timeout: 5))
    XCTAssertTrue(card.isSelected)
    let suffix = orientation.isLandscape ? (freeform ? " landscape" : " tree landscape") : ""
    captureNotebookShelf("Map selected" + suffix)
    let overview = app.descendants(matching: .any)["Map overview"].firstMatch
    let reopen = app.buttons["Show Overview Window"].firstMatch
    let zoom = app.buttons["Zoom out"].firstMatch.frame.union(app.buttons["Fit map"].firstMatch.frame)
    let panel = overview.exists ? overview : reopen
    XCTAssertTrue(panel.exists && panel.isHittable)
    XCTAssertTrue(canvas.frame.contains(panel.frame))
    let layer = app.buttons["Mind maps"].firstMatch.frame
    for name in ["New sibling", "Edit selected card", "Delete note", "Card row Add Comment", "Card row Link", "Card row Branch Style"] {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.isHittable, name)
      XCTAssertTrue(canvas.frame.contains(item.frame), name)
      XCTAssertFalse(layer.intersects(item.frame), name)
      XCTAssertFalse(panel.frame.intersects(item.frame), "\(name) \(item.frame) behind \(panel.frame)")
      XCTAssertFalse(zoom.intersects(item.frame), "\(name) \(item.frame) behind zoom \(zoom)")
    }
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertTrue(overview.exists)
    }

    // In landscape the floating action row can move above the card
    // after a pan. Use the blank strip beside the layer picker.
    let point = CGPoint(x: layer.minX - 32, y: layer.midY)
    XCTAssertTrue(canvas.frame.contains(point))
    XCTAssertFalse(card.frame.contains(point))
    let paper = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: point.x, dy: point.y))
    paper.press(forDuration: 0.1, thenDragTo: paper.withOffset(CGVector(dx: 0, dy: 55)),
                withVelocity: .slow, thenHoldForDuration: 0.4)
    XCTAssertTrue(card.isSelected)
    let before = card.frame
    XCTAssertFalse(before.contains(point))
    XCTAssertFalse(app.buttons["New sibling"].firstMatch.frame.contains(point))
    paper.tap()
    XCTAssertTrue(toolbar.waitForNonExistence(timeout: 3))
    captureNotebookShelf("Map deselected" + suffix)
    XCTAssertFalse(card.isSelected)
    XCTAssertTrue(overview.waitForExistence(timeout: 4))
    XCTAssertEqual(card.frame.midX, before.midX, accuracy: 2)
    XCTAssertEqual(card.frame.midY, before.midY, accuracy: 2)
    card.tap()
    XCTAssertTrue(toolbar.waitForExistence(timeout: 5))
    XCTAssertTrue(card.isSelected)
    if orientation.isLandscape && !freeform {
      if reopen.exists { reopen.tap() }
      XCTAssertTrue(overview.waitForExistence(timeout: 4))
      XCTAssertTrue(card.isSelected)
      tapVisibleCenter(app.buttons["Hide Overview Window"], in: app)
      paper.tap()
      XCTAssertTrue(toolbar.waitForNonExistence(timeout: 3))
      XCTAssertTrue(reopen.waitForExistence(timeout: 4), "An explicit close survives deselection")
    }
  }

  func testMapCardActions() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    app.launch()
    // The card row also offers Add to Review Deck at 100% zoom.
    let controls = app.buttons.matching(NSPredicate(format: "NOT (identifier BEGINSWITH %@)", "Card row "))
    func tap(_ label: String) {
      let button = controls[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), label + app.debugDescription)
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), label + app.debugDescription)
      button.tap()
    }
    tap("book-Field notes")
    chooseStudyMode("Map", in: app)
    let card = app.buttons["Active recall"].firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 6))
    tapVisibleCenter(app.buttons["Map zoom percentage"], in: app)
    XCTAssertEqual(card.frame.width, 220, accuracy: 2, "A single card must keep its own hit target")
    tap("Active recall")
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let pencil = app.buttons["Edit selected card"]
    XCTAssertTrue(pencil.waitForExistence(timeout: 5))
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "Active recall selected"
    shot.lifetime = .keepAlways
    add(shot)
    for name in ["New sibling", "New child", "Edit selected card", "Add to Review Deck", "Delete note"] {
      XCTAssertTrue(canvas.frame.contains(controls[name].frame), name)
    }
    let compact = app.buttons["Change color"].exists
    if compact { tap("Change color") }
    tap("Color Purple")
    if compact {
      XCTAssertEqual(app.buttons["Change color"].value as? String, "Purple")
    } else {
      XCTAssertTrue(app.buttons["Color Purple"].isSelected)
    }
    let width = pencil.frame.width
    tap("Zoom in")
    XCTAssertEqual(pencil.frame.width, width, accuracy: 1)
    XCTAssertTrue(canvas.frame.contains(pencil.frame))
    tap("Delete note")
    app.alerts.buttons["Cancel"].tap()
    tap("New child")
    let title = app.descendants(matching: .any).matching(identifier: "Card title").firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    title.typeText("Practice helps us remember ideas")
    tap("Save card title")
    XCTAssertTrue(app.buttons["Practice helps us remember ideas"].waitForExistence(timeout: 5))
    tap("Fit map")
    XCTAssertTrue(canvas.frame.contains(card.frame))
    XCTAssertTrue(canvas.frame.contains(app.buttons["Practice helps us remember ideas"].firstMatch.frame))
    let fitted = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    fitted.name = "Fitted new branch"
    fitted.lifetime = .keepAlways
    add(fitted)
    canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
    XCTAssertFalse(pencil.exists)
    tap("Active recall")
    if compact {
      XCTAssertEqual(app.buttons["Change color"].value as? String, "Purple")
    } else {
      XCTAssertTrue(app.buttons["Color Purple"].isSelected)
    }
    tap("Add to Review Deck")
    XCTAssertTrue(app.buttons["Field notes, 2 cards"].waitForExistence(timeout: 5), app.debugDescription)
    let scope = app.buttons["This note only (1 card)"]
    XCTAssertTrue(scope.waitForExistence(timeout: 5))
    scope.tap()
    XCTAssertTrue(app.staticTexts["1 card will be added"].exists)
    tap("This note and all its children (2 cards)")
    XCTAssertTrue(app.staticTexts["2 cards will be added"].exists)
    let name = app.textFields["New deck name"]
    if !name.isHittable { app.swipeUp() }
    name.tap()
    app.typeText("Map practice")
    tap("Add to Deck")
    tap("Add to Review Deck")
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Map practice' AND label CONTAINS '2 cards'")).firstMatch.waitForExistence(timeout: 5),
      app.debugDescription)
    tap("Cancel")
    tap("Delete note")
    app.alerts.buttons["Delete card"].tap()
    XCTAssertTrue(card.waitForNonExistence(timeout: 5))
    XCTAssertEqual(app.buttons["Undo"].firstMatch.value as? String, "Undo Delete Note")
    tap("Undo")
    XCTAssertTrue(card.waitForExistence(timeout: 5))
    XCTAssertTrue(pencil.waitForExistence(timeout: 5))
    let restored = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    restored.name = "Restored parent"
    restored.lifetime = .keepAlways
    add(restored)
    tap("Add to Review Deck")
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Map practice' AND label CONTAINS '2 cards'")).firstMatch.waitForExistence(timeout: 5))
    tap("Cancel")
    XCTAssertEqual(app.buttons["Redo"].firstMatch.value as? String, "Redo Delete Note")
    tap("Redo")
    XCTAssertTrue(card.waitForNonExistence(timeout: 5))
    chooseStudyMode("Outline", in: app)
    XCTAssertTrue(app.buttons["Practice helps us remember ideas"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Active recall"].exists)
  }
}

extension MobileTests {
  func testCropCancellationKeepsReadingOffset() {
    checkReadingOffsetAfterRotation(.cancel)
  }

  func testCropSwipeDismissalKeepsReadingOffset() {
    checkReadingOffsetAfterRotation(.swipe)
  }

  func testPDFRotationRoundTripKeepsReadingOffset() {
    checkReadingOffsetAfterRotation(.reader)
  }

  private enum RotationPath: String { case reader = "Reader", cancel = "Crop cancel", swipe = "Crop swipe" }

  private func checkReadingOffsetAfterRotation(_ path: RotationPath) {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    device.orientation = .landscapeLeft
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    let first = pdfTab(at: "1 / 2", in: app)
    let heading = app.otherElements["Field notes"].firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 6) && heading.waitForExistence(timeout: 5))
    let initial = heading.frame.midY
    let start = heading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -40)),
                withVelocity: .slow, thenHoldForDuration: 0.4)
    let scrolled = heading.frame.midY
    XCTAssertLessThan(scrolled, initial - 15)
    func capture(_ stage: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = path.rawValue + " " + stage
      shot.lifetime = .keepAlways
      add(shot)
    }
    capture("before rotation")
    let page = app.otherElements["Page crop"].firstMatch
    if path != .reader {
      app.buttons["Crop Excerpt"].firstMatch.tap()
      XCTAssertTrue(page.waitForExistence(timeout: 6))
    }
    for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
      device.orientation = orientation
      let ready = NSPredicate { _, _ in
        let bounds = app.frame
        guard (bounds.width > bounds.height) == orientation.isLandscape else { return false }
        if path == .cancel || (path == .swipe && orientation == .portrait) {
          return page.exists && bounds.contains(page.frame) && app.buttons["Cancel"].isHittable
        }
        return app.scrollViews["document.tabs"].exists
      }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: app)],
                                    timeout: 6), .completed)
      if orientation == .portrait {
        capture("portrait")
        if path == .swipe {
          let bar = app.navigationBars["Crop Excerpt"]
          let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
          let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
          start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
          XCTAssertTrue(page.waitForNonExistence(timeout: 5))
        }
      }
    }
    if path == .cancel {
      app.buttons["Cancel"].tap()
      XCTAssertTrue(page.waitForNonExistence(timeout: 5))
    }
    let restored = NSPredicate { _, _ in
      first.exists && heading.exists && abs(heading.frame.midY - scrolled) <= 4
    }
    let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: restored, object: app)], timeout: 5)
    capture("after rotation")
    XCTAssertEqual(result, .completed, "Heading was at \(scrolled), now \(heading.exists ? heading.frame.midY : -1)")
  }

  func testReopenPDFAtReadingOffset() {
    checkReadingOffsetAfterReopening(switchModes: false)
  }

  func testPDFDisplayModeRoundTripKeepsReadingOffset() {
    checkReadingOffsetAfterReopening(switchModes: true)
  }

  private func checkReadingOffsetAfterReopening(switchModes: Bool) {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    let heading = app.otherElements["Field notes"].firstMatch
    func open() {
      let book = app.buttons["book-Field notes"]
      XCTAssertTrue(book.waitForExistence(timeout: 10))
      book.tap()
      XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 6))
      XCTAssertTrue(heading.waitForExistence(timeout: 5), app.debugDescription)
    }
    open()
    let initial = heading.frame.midY
    let start = heading.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -40)),
                withVelocity: .slow, thenHoldForDuration: 0.4)
    let scrolled = heading.frame.midY
    XCTAssertLessThan(scrolled, initial - 15)
    if switchModes {
      func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
      }
      capture("Continuous before switch")
      for mode in ["Single Page", "Continuous Scroll"] {
        app.buttons["Document Options"].firstMatch.tap()
        let button = app.buttons[mode].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        XCTAssertFalse(button.isSelected)
        XCTAssertTrue(button.isHittable && app.frame.contains(button.frame))
        button.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 4))
        XCTAssertTrue(pdfTab(at: "1 / 2", in: app).exists)
        if mode == "Single Page" { capture("Single Page") }
      }
    } else {
      app.buttons["Back"].firstMatch.tap()
      open()
    }
    let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      abs(heading.frame.midY - scrolled) <= 4
    }, object: nil)
    let result = XCTWaiter.wait(for: [restored], timeout: 4)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = switchModes ? "Continuous after switch" : "Restored PDF reading offset"
    shot.lifetime = .keepAlways
    add(shot)
    XCTAssertEqual(result, .completed, "Initial \(initial), scrolled \(scrolled), reopened \(heading.frame.midY)")
  }

  func testPDFOffsetAcrossDividerAndDocumentTabs() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTabs"]
    app.launch()
    openStudy(app)
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes,'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 10))
    notebook.tap()
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(grip.waitForExistence(timeout: 5), app.debugDescription)
    if grip.identifier == "divider.stacked" {
      openNotebookActions(app)
      app.buttons["Place panes side by side"].tap()
    }
    grip.doubleTap()
    let heading = app.otherElements["Field notes"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 5))
    let initial = heading.frame.midY
    // Begin on blank paper, away from the selectable text.
    let start = heading.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
      .withOffset(CGVector(dx: 36, dy: 0))
    start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -40)),
                withVelocity: .slow, thenHoldForDuration: 0.4)
    let scrolled = heading.frame.midY
    XCTAssertLessThan(scrolled, initial - 15)
    let strip = app.scrollViews["document.tabs"]
    func headingOffset() -> CGFloat {
      // Fit-to-width changes the text size when the divider moves.
      let rect = heading.frame
      return (rect.midY - strip.frame.maxY) / rect.height
    }
    let originalOffset = headingOffset()
    let originalX = grip.frame.midX
    let handle = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    handle.press(forDuration: 0.2, thenDragTo: handle.withOffset(CGVector(dx: 40, dy: 0)))
    XCTAssertGreaterThan(grip.frame.midX, originalX + 20)
    XCTAssertEqual(headingOffset(), originalOffset, accuracy: 0.07)
    grip.doubleTap()
    func checkHeading(_ expected: CGFloat, after action: String) {
      let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        abs(grip.frame.midX - originalX) <= 2 && abs(heading.frame.midY - expected) <= 4
      }, object: nil)
      let result = XCTWaiter.wait(for: [settled], timeout: 4)
      XCTAssertEqual(result, .completed, "\(action): expected y \(expected), got \(heading.frame), divider \(grip.frame.midX) vs \(originalX)")
    }
    checkHeading(scrolled, after: "Restoring divider")

    func switchTo(_ title: String) {
      let tab = app.buttons["Document tab " + title]
      tab.tap()
      XCTAssertTrue(tab.isSelected)
      XCTAssertTrue(heading.waitForExistence(timeout: 5))
    }
    switchTo("Companion")
    checkHeading(initial, after: "Opening Companion")
    switchTo("Field notes")
    checkHeading(scrolled, after: "Returning to Field notes")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "PDF position after switching tabs"
    shot.lifetime = .keepAlways
    add(shot)
  }

  func testMixedSizePDFTabsKeepSeparatePassages() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTabs", "-mixedPageSizes"]
    app.launch()
    openStudy(app)
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes,'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 10))
    notebook.tap()
    let strip = app.scrollViews["document.tabs"]
    XCTAssertTrue(strip.waitForExistence(timeout: 5))
    func passage(_ text: String, afterSwitchTo title: String? = nil) -> CGFloat {
      if let title {
        let tab = app.buttons["Document tab " + title]
        tab.tap()
        XCTAssertTrue(tab.isSelected)
      }
      let heading = app.otherElements[text].firstMatch
      XCTAssertTrue(heading.waitForExistence(timeout: 5))
      let y = heading.frame.midY
      XCTAssertGreaterThan(y, strip.frame.maxY + 20)
      XCTAssertLessThan(y, app.frame.maxY - 20)
      return y
    }
    let first = passage("Active recall")
    let originalTab = app.buttons["Document tab Field notes"]
    XCTAssertEqual(originalTab.value as? String, "2 / 2")
    let second = passage("Companion passage", afterSwitchTo: "Companion")
    for _ in 0..<2 {
      XCTAssertEqual(passage("Active recall", afterSwitchTo: "Field notes"), first, accuracy: 3)
      XCTAssertEqual(originalTab.value as? String, "2 / 2")
      XCTAssertEqual(passage("Companion passage", afterSwitchTo: "Companion"), second, accuracy: 3)
    }
    XCTAssertEqual(passage("Active recall", afterSwitchTo: "Field notes"), first, accuracy: 3)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Mixed size tabs at page break"
    shot.lifetime = .keepAlways
    add(shot)
  }

  func testReaderRotationKeepsSource() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    let device = XCUIDevice.shared
    let original = device.orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    device.orientation = .portrait
    app.launch()
    let book = app.buttons["book-Field notes"]
    XCTAssertTrue(book.waitForExistence(timeout: 10))
    book.tap()
    let pad = app.frame.width >= 652
    if pad {
      chooseStudyMode("Map", in: app)
      app.buttons["Active recall"].tap()
    } else {
      notebookDocumentAction("Next page", in: app)
    }
    let passage = app.otherElements["Active recall"].firstMatch
    func checkOrientation(landscape: Bool) {
      let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        (app.frame.width > app.frame.height) == landscape
      }, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 5), .completed)
    }
    func checkPage() {
      revealDocumentControlsIfNeeded(app)
      XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5), app.debugDescription)
      XCTAssertTrue(passage.waitForExistence(timeout: 4))
      XCTAssertTrue(app.frame.intersects(passage.frame))
      if pad { XCTAssertTrue(app.buttons["Edit selected card"].isHittable) }
    }
    checkPage()
    device.orientation = .landscapeLeft
    checkOrientation(landscape: true)
    checkPage()
    device.orientation = .portrait
    checkOrientation(landscape: false)
    checkPage()
    // Manual page navigation takes precedence over the earlier card selection.
    notebookDocumentAction("Previous page", in: app)
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 5))
    device.orientation = .landscapeLeft
    checkOrientation(landscape: true)
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 5))
  }
}

extension MobileTests {
  func testReferenceEmptyWorkspaceAndNotebookSearch() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let previous = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    func button(_ label: String) -> XCUIElement {
      let item = app.buttons[label].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 10), label)
      XCTAssertTrue(item.isHittable && app.frame.insetBy(dx: -1, dy: -1).contains(item.frame), item.debugDescription)
      XCTAssertGreaterThanOrEqual(item.frame.height, 43.5)
      return item
    }
    XCTAssertTrue(app.buttons["book-Field notes"].waitForExistence(timeout: 12))
    button("library-Reference").tap()
    let prompt = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'No bibliography open'")).firstMatch
    XCTAssertTrue(prompt.waitForExistence(timeout: 5))
    XCTAssertFalse(app.textFields["Search Reference"].exists)
    let open = button("Open Bibliography…")
    let new = button("New Bibliography…")
    XCTAssertLessThan(open.frame.maxX, new.frame.minX)
    _ = button("Literature Folder…")
    captureNotebookShelf("Empty Reference workspace")
    button("Notebook citations").tap()
    let row = app.buttons["citation-Field notes"].firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    let search = app.textFields["Search Reference"].firstMatch
    search.tap()
    search.typeText("absent")
    XCTAssertTrue(row.waitForNonExistence(timeout: 5))
    button("Clear search").tap()
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    search.typeText("Field")
    button("finish-reference-search").tap()
    rotateShelf(app, to: UIDevice.current.userInterfaceIdiom == .pad ? .portrait : .landscapeLeft)
    XCTAssertEqual(search.value as? String, "Field")
    XCTAssertTrue(row.isHittable)
    captureNotebookShelf("Filtered notebook citations")
    button("Bibliographies").tap()
    XCTAssertTrue(prompt.waitForExistence(timeout: 5))
    button("Notebook citations").tap()
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertNotEqual(search.value as? String, "Field")
  }

  #if targetEnvironment(simulator)
  func testReferenceFilePickers() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    XCTAssertTrue(app.buttons["book-Field notes"].waitForExistence(timeout: 12))
    app.buttons["library-Reference"].tap()
    app.buttons["Open Bibliography…"].firstMatch.tap()
    let cancel = app.buttons["Cancel"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 10))
    cancel.tap()
    XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))

    app.buttons["New Bibliography…"].firstMatch.tap()
    let name = app.textFields.matching(NSPredicate(format: "value == 'references'")).firstMatch
    XCTAssertTrue(name.waitForExistence(timeout: 10), app.debugDescription)
    let local = app.otherElements.matching(NSPredicate(format: "identifier CONTAINS 'com.apple.FileProvider.LocalStorage'")).firstMatch
    XCTAssertTrue(local.exists)
    let base = "MGStudy" + UUID().uuidString.prefix(8)
    name.tap()
    app.typeKey("a", modifierFlags: .command)
    name.typeText(base)
    XCTAssertTrue(app.textFields.matching(NSPredicate(format: "value == %@", base)).firstMatch.exists)
    let save = app.buttons.matching(NSPredicate(format: "label IN %@", ["Move", "Save"])).firstMatch
    XCTAssertTrue(save.waitForExistence(timeout: 5))
    save.tap()
    let filename = base + ".bib"
    let tab = app.buttons[filename].firstMatch
    XCTAssertTrue(tab.waitForExistence(timeout: 10), app.debugDescription)
    app.buttons["Close"].firstMatch.tap()
    XCTAssertTrue(tab.waitForNonExistence(timeout: 5))
    app.buttons["Open Bibliography…"].firstMatch.tap()
    let item = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", base)).firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 10), app.debugDescription)
    item.tap()
    let open = app.buttons["Open"].firstMatch
    if open.exists && open.isHittable { open.tap() }
    XCTAssertTrue(tab.waitForExistence(timeout: 10))
    XCTAssertTrue(app.staticTexts["0 references"].exists)
  }
  #endif

  func testReferenceEditorAndOverflowTabs() {
    exerciseReferenceEditor(largeText: false)
  }

  func testReferenceEditorAccessibilityText() {
    exerciseReferenceEditor(largeText: true)
  }

  private func exerciseReferenceEditor(largeText: Bool) {
    continueAfterFailure = false
    let device = XCUIDevice.shared, original = device.orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    device.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-manyBibliographies"]
    if largeText {
      app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
    }
    app.launch()
    openStudy(app)
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), name)
      XCTAssertTrue(item.isHittable && app.frame.insetBy(dx: -1, dy: -1).contains(item.frame), item.debugDescription)
      return item
    }
    func record(_ name: String) {
      captureNotebookShelf((largeText ? "Large " : "") + name)
    }
    func checkTab(_ name: String) {
      let tab = button(name)
      let strip = app.scrollViews["bibliography-tabs"].firstMatch
      XCTAssertTrue(strip.frame.insetBy(dx: -1, dy: -1).contains(tab.frame), tab.debugDescription)
      XCTAssertTrue(tab.isSelected)
      XCTAssertLessThanOrEqual(tab.frame.maxX, button("Close").frame.minX)
      let citations = button("Notebook citations")
      XCTAssertLessThanOrEqual(button("Reload").frame.maxX, citations.frame.minX)
      XCTAssertGreaterThanOrEqual(citations.frame.width, 43.5)
      XCTAssertGreaterThanOrEqual(button("Reload").frame.height, 43.9)
    }
    button("library-Reference").tap()
    button("Open sample bibliography").tap()
    button("reference-reading").tap()
    checkTab("Reading.bib")
    record("Bibliography tabs")
    button("Edit…").tap()
    let value = app.textFields["citation-field-title"].firstMatch
    XCTAssertTrue(value.waitForExistence(timeout: 6))
    let name = app.textFields["Field name"].firstMatch
    XCTAssertTrue(app.staticTexts["Citation key, reading"].exists)
    XCTAssertFalse(app.textFields["Citation key"].exists)
    let heading = app.staticTexts["Edit Reference"].firstMatch
    let save = app.buttons["Save Entry"].firstMatch
    let remove = app.buttons["Remove title"].firstMatch
    let width = min(630, app.frame.width - 16)
    let left = app.frame.midX - width / 2
    if !largeText {
      XCTAssertEqual(heading.frame.minX, left + 20, accuracy: 1)
      XCTAssertEqual(save.frame.maxX, left + width - 20, accuracy: 1)
      XCTAssertEqual(save.frame.midY - heading.frame.minY, 480, accuracy: 1)
      XCTAssertEqual(remove.frame.midX, left + width - 42, accuracy: 1)
      XCTAssertEqual(remove.frame.midY - heading.frame.minY, 140, accuracy: 3)
      XCTAssertEqual(value.frame.midY, name.frame.midY, accuracy: 1)
    }
    XCTAssertTrue(remove.isHittable)
    XCTAssertGreaterThanOrEqual(remove.frame.width, 43.9)
    XCTAssertGreaterThanOrEqual(remove.frame.height, 43.9)
    XCTAssertFalse(remove.frame.intersects(value.frame))
    if largeText && UIDevice.current.userInterfaceIdiom == .phone {
      XCTAssertGreaterThan(value.frame.minY, name.frame.minY)
    } else if !largeText {
      XCTAssertGreaterThan(value.frame.minX, name.frame.maxX)
    }
    for label in ["Add Field", "Cancel", "Save Entry", "BibTeX preview"] {
      XCTAssertGreaterThanOrEqual(button(label).frame.height, 43.9)
    }
    record("Reference editor")
    value.tap()
    value.typeText(" revised")
    var revised = value.value as? String
    XCTAssertTrue(revised?.contains("revised") == true)
    // The reported interface orientation can change while the editor
    // is still rotating and the field frames are in transit.
    let fields = app.scrollViews["reference-fields"].firstMatch
    let landscape = NSPredicate { _, _ in
      app.frame.width > app.frame.height && value.isHittable &&
        value.frame.minX > name.frame.maxX && abs(value.frame.midY - name.frame.midY) < 1 &&
        fields.frame.insetBy(dx: -1, dy: -1).contains(value.frame)
    }
    func checkLandscape() {
      device.orientation = .landscapeLeft
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: landscape, object: app)],
                                    timeout: 6), .completed, app.debugDescription)
      XCTAssertEqual(value.value as? String, revised)
    }
    checkLandscape()
    if largeText && UIDevice.current.userInterfaceIdiom == .phone {
      if fields.frame.height < 120 {
        let type = app.textFields["Entry type"].firstMatch
        XCTAssertTrue(fields.frame.insetBy(dx: -1, dy: -1).contains(name.frame))
        XCTAssertLessThan(app.staticTexts["Entry type"].firstMatch.frame.maxX, type.frame.minX)
      }
      record("First landscape rotation")
      device.orientation = .portrait
      XCTAssertTrue(value.waitForExistence(timeout: 5))
      XCTAssertEqual(value.value as? String, revised)
      record("Return to portrait")
      checkLandscape()
    }
    record("Rotated reference editor")
    // Send input to the current responder. Tapping the field again would
    // hide a lost insertion point during the change of columns.
    app.typeText("2")
    XCTAssertEqual(value.value as? String, revised?.replacingOccurrences(of: "revised", with: "revised2"))
    revised = value.value as? String
    button("Add Field").tap()
    let search = app.textFields["Search fields or enter a custom name"].firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 6))
    search.tap()
    search.typeText("location")
    device.orientation = .portrait
    XCTAssertEqual(search.value as? String, "location")
    let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'location'")).firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5) && row.isHittable)
    record("Reference field picker")
    button("confirm-reference-field").tap()
    let added = app.textFields["citation-field-location"].firstMatch
    XCTAssertTrue(added.waitForExistence(timeout: 6))
    added.tap()
    added.typeText("Shanghai")
    button("Save Entry").tap()
    let savedTitle = (revised ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(app.staticTexts[savedTitle].firstMatch.waitForExistence(timeout: 6))
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Shanghai'")).firstMatch.exists)
    device.orientation = .landscapeLeft
    checkTab("Reading.bib")
    device.orientation = .portrait
    checkTab("Reading.bib")
    button("Close").tap()
    XCTAssertTrue(app.buttons["reference-coast1"].waitForExistence(timeout: 6))
    checkTab("Coastal research and field observations volume 1.bib")
    record("Long bibliography tab")
  }

  func testReferenceImportsAttachmentIntoLinkedNotebookOnce() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-sampleLinkedAttachment"]
    app.launch()
    openStudy(app)
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), name + app.debugDescription)
      XCTAssertTrue(item.isHittable && app.frame.contains(item.frame), item.debugDescription)
      return item
    }
    button("library-Reference").tap()
    button("Open sample bibliography").tap()
    let add = button("Add PDF & Open Study")
    XCTAssertTrue(app.staticTexts["Reading journal"].exists)
    XCTAssertFalse(app.buttons["Open Mind Map"].exists)
    XCTAssertFalse(app.buttons["Open PDF & Mind Map"].exists)
    XCTAssertLessThanOrEqual(add.frame.maxY, button("Change Link…").frame.minY)
    captureNotebookShelf("Reference with PDF to import")
    add.tap()
    XCTAssertTrue(app.buttons["Collapse document"].waitForExistence(timeout: 10), app.debugDescription)
    button("Back").tap()
    let reopen = button("Open PDF & Mind Map")
    XCTAssertTrue(app.staticTexts["Reading journal"].exists)
    XCTAssertFalse(add.exists || app.buttons["Locate PDF…"].exists)
    captureNotebookShelf("Reference with imported PDF")
    reopen.tap()
    XCTAssertTrue(app.buttons["Collapse document"].waitForExistence(timeout: 8))
    button("Back").tap()
    XCTAssertTrue(button("Open PDF & Mind Map").isEnabled)
  }

  func testReferenceActionsKeepLinkAndLocateTogether() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-manyBibliographies"]
    app.launch()
    openStudy(app)
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), name)
      XCTAssertTrue(item.isHittable && app.frame.contains(item.frame), item.debugDescription)
      XCTAssertGreaterThanOrEqual(item.frame.height, 43.5)
      return item
    }
    button("library-Reference").tap()
    button("Open sample bibliography").tap()
    button("Close").tap()
    button("reference-coast1").tap()
    let link = button("Link Notebook…"), locate = button("Locate PDF…"), copy = button("Copy to notebook…")
    let edit = button("Edit…"), literature = button("Open Literature Note…"), delete = button("Delete…")
    for (first, second) in [(edit, literature), (literature, delete), (link, locate)] {
      XCTAssertEqual(first.frame.midY, second.frame.midY, accuracy: 1)
      XCTAssertLessThan(first.frame.maxX, second.frame.minX)
    }
    XCTAssertFalse(app.buttons["Open Mind Map"].exists)
    XCTAssertFalse(app.buttons["Add PDF & Open Study"].exists)
    XCTAssertFalse(app.buttons["Open PDF & Mind Map"].exists)
    XCTAssertFalse(copy.frame.intersects(link.frame) || copy.frame.intersects(locate.frame))
    captureNotebookShelf("Unlinked reference controls")
    rotate(app, to: .landscapeLeft, showing: link)
    XCTAssertEqual(link.frame.midY, locate.frame.midY, accuracy: 1)
    XCTAssertTrue(locate.isHittable)
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertEqual(link.frame.midY, copy.frame.midY, accuracy: 1)
    }
    captureNotebookShelf("Wide unlinked reference controls")
  }

  func testClearingReferenceSearchRevealsTheSelectedRow() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-manyReferences", "-sampleReview"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let item = app.buttons[label].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8) && item.isHittable, label)
      item.tap()
    }
    tap("library-Reference")
    tap("Open sample bibliography")
    let field = app.textFields["Search title, author, citation key, or ISBN"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["41 references"].exists)
    let last = app.buttons["reference-reading"].firstMatch
    XCTAssertFalse(last.exists && last.isHittable)
    field.tap()
    field.typeText("Study Author")
    tap("finish-reference-search")
    XCTAssertTrue(app.staticTexts["1 reference"].waitForExistence(timeout: 5))
    tap("reference-reading")
    XCTAssertTrue(app.buttons["Open PDF & Mind Map"].waitForExistence(timeout: 5))
    let clear = app.buttons["Clear search"].firstMatch
    XCTAssertGreaterThanOrEqual(clear.frame.height, 43.5)
    XCTAssertLessThanOrEqual(field.frame.maxX, clear.frame.minX)
    captureNotebookShelf("Filtered bibliography result")
    tap("Clear search")
    tap("finish-reference-search")
    let revealed = NSPredicate { _, _ in
      last.exists && last.isSelected && last.isHittable && app.frame.contains(last.frame)
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: revealed, object: last)],
                                  timeout: 5), .completed, app.debugDescription)
    XCTAssertTrue(app.staticTexts["41 references"].exists)
    XCTAssertTrue(app.buttons["Open PDF & Mind Map"].isHittable)
    captureNotebookShelf("Restored bibliography selection")
  }

  func testReferenceSelectionDuringSearchAndRotation() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    device.orientation = .landscapeLeft
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-sampleReview"]
    app.launch()
    openStudy(app)
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), name)
      XCTAssertTrue(app.frame.insetBy(dx: -1, dy: -1).contains(item.frame), item.debugDescription)
      return item
    }
    button("library-Reference").tap()
    button("Open sample bibliography").tap()
    let first = button("reference-reading")
    let file = button("Reading.bib"), close = button("Close"), reload = button("Reload")
    let citations = button("Notebook citations")
    let list = app.scrollViews["bibliography-list"].firstMatch
    XCTAssertTrue(list.exists)
    XCTAssertEqual(file.frame.minX, list.frame.minX + 16, accuracy: 1)
    XCTAssertEqual(first.frame.minX, list.frame.minX + 10, accuracy: 1)
    XCTAssertEqual(first.frame.height, 49, accuracy: 1)
    XCTAssertEqual(close.frame.minX - file.frame.maxX, 6, accuracy: 1)
    XCTAssertEqual(reload.frame.minX - close.frame.maxX, 6, accuracy: 1)
    XCTAssertLessThan(reload.frame.maxX, citations.frame.minX)
    let add = button("Add Entry…")
    XCTAssertEqual(add.frame.minX, list.frame.minX + 12, accuracy: 1)
    XCTAssertGreaterThanOrEqual(add.frame.height, 43.5)
    XCTAssertLessThanOrEqual(add.frame.maxY, first.frame.minY)
    let prompt = app.staticTexts["Select a reference"].firstMatch
    XCTAssertTrue(prompt.waitForExistence(timeout: 5))
    XCTAssertGreaterThan(prompt.frame.minX, first.frame.maxX)
    XCTAssertTrue(app.staticTexts["1 reference"].exists)
    captureNotebookShelf("Reference selection prompt")
    first.tap()
    XCTAssertTrue(button("Open PDF & Mind Map").isHittable)
    XCTAssertFalse(app.buttons["Open Mind Map"].exists)
    XCTAssertFalse(app.buttons["Add PDF & Open Study"].exists)
    XCTAssertFalse(app.buttons["Locate PDF…"].exists)
    XCTAssertLessThanOrEqual(button("Open PDF & Mind Map").frame.maxY, button("Link Notebook…").frame.minY)
    let row = button("reference-reading")
    XCTAssertTrue(row.isSelected)
    XCTAssertLessThan(row.frame.maxX, button("Edit…").frame.minX)
    for name in ["Open Bibliography…", "New Bibliography…", "Reading.bib", "Close", "Reload", "Edit…"] {
      XCTAssertGreaterThanOrEqual(button(name).frame.height, 43)
    }
    captureNotebookShelf("Reference workspace")
    let search = app.textFields["Search title, author, citation key, or ISBN"].firstMatch
    search.tap()
    search.typeText("absent")
    XCTAssertTrue(app.staticTexts["0 references"].waitForExistence(timeout: 5))
    XCTAssertFalse(row.exists)
    button("finish-reference-search").tap()
    XCTAssertTrue(button("Edit…").isHittable)
    XCTAssertTrue(button("Open PDF & Mind Map").isHittable)
    captureNotebookShelf("Filtered reference")
    device.orientation = .portrait
    XCTAssertTrue(button("Edit…").isHittable)
    captureNotebookShelf("Portrait reference")
    device.orientation = .landscapeLeft
    XCTAssertEqual(search.value as? String, "absent")
    button("Clear search").tap()
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    XCTAssertTrue(row.isSelected)
    button("finish-reference-search").tap()
    button("Reload").tap()
    XCTAssertTrue(button("Open PDF & Mind Map").isHittable)
  }

  func testNotebookISBNFromOpenBibliography() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-manyBibliographies"]
    let device = XCUIDevice.shared
    let prior = device.orientation
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    device.orientation = .portrait
    app.launch()
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), name)
      XCTAssertTrue(app.frame.contains(button.frame), name)
      button.tap()
    }
    openStudy(app)
    tap("library-Reference")
    tap("Open sample bibliography")
    XCTAssertTrue(app.buttons["reference-reading"].waitForExistence(timeout: 6))
    openStudy(app)
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 8))
    notebook.tap()
    openNotebookActions(app)
    tap("Choose BibTeX citation")
    let fromISBN = app.buttons["From ISBN…"].firstMatch
    XCTAssertTrue(fromISBN.waitForExistence(timeout: 8))
    XCTAssertGreaterThan(fromISBN.frame.midY, app.buttons["Add Entry…"].firstMatch.frame.midY)
    captureNotebookShelf("Notebook citation actions")
    tap("From ISBN…")
    let prompt = app.alerts["Look up a book by ISBN"].firstMatch
    let number = prompt.textFields["ISBN-10 or ISBN-13"].firstMatch
    XCTAssertTrue(number.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(prompt.frame))
    captureNotebookShelf("Notebook ISBN lookup")
    number.typeText("9780140328721")
    tap("Look Up")
    let key = app.textFields["Citation key"].firstMatch
    XCTAssertTrue(key.waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertEqual(key.value as? String, "coast1")
    XCTAssertEqual(app.textFields["citation-field-title"].firstMatch.value as? String, "Coast 1")
    captureNotebookShelf("Notebook ISBN review")
    tap("Cancel")
    XCTAssertTrue(fromISBN.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Edit citation"].exists)
    tap("From ISBN…")
    XCTAssertTrue(number.waitForExistence(timeout: 5))
    number.typeText("9780140328721")
    tap("Look Up")
    XCTAssertTrue(key.waitForExistence(timeout: 6))
    tap("Save Entry")
    openNotebookActions(app)
    XCTAssertTrue(app.buttons["Citation · coast1"].waitForExistence(timeout: 6))
  }

  func testReferenceLookupCopyAndMatching() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let device = XCUIDevice.shared, original = device.orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    device.orientation = .portrait
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), name + app.debugDescription)
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), name + app.debugDescription)
      button.tap()
    }
    for appearance in ["light", "dark"] {
      app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-sampleLookup", "-TestAppearance", appearance]
      app.launch()
      openStudy(app)
      tap("library-Reference")
      tap("Open sample bibliography")
      tap("Lookup…")
      let field = app.textFields["DOI, arXiv ID or ISBN"].firstMatch
      XCTAssertTrue(field.waitForExistence(timeout: 6))
      field.typeText("10.1234/field")
      tap("Look Up")
      let title = app.textFields["citation-field-title"]
      XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
      XCTAssertEqual(title.value as? String, "Ocean samples")
      captureNotebookShelf("Reference lookup draft " + appearance)
      tap("Cancel")
      tap("reference-reading")
      tap("Copy citation")
      for format in ["BibTeX", "Org-cite", "Pandoc", "APA", "Chicago", "IEEE"] {
        tap("Copy " + format)
        XCTAssertTrue(app.staticTexts["Copied " + format].waitForExistence(timeout: 4))
      }
      captureNotebookShelf("Reference copy choices " + appearance)
      tap("Copy citation")
      if appearance == "light" {
        tap("Link PDF")
        XCTAssertTrue(app.buttons["Change Link…"].waitForExistence(timeout: 5), app.debugDescription)
        tap("Open PDF & Mind Map")
      } else {
        tap("library-Document")
        tap("book-Field notes")
        revealDocumentControlsIfNeeded(app)
      }
      tap("Bibliography")
      if appearance == "dark" {
        XCTAssertTrue(app.staticTexts["Suggested references"].waitForExistence(timeout: 6), app.debugDescription)
        captureNotebookShelf("Reference reverse suggestions " + appearance)
        tap("Link reference")
      }
      XCTAssertTrue(app.staticTexts["Linked BibTeX"].waitForExistence(timeout: 5))
      XCTAssertTrue(app.staticTexts["Reading.bib"].exists)
      tap("Done")
      app.terminate()
    }
  }

  func testReferenceISBN() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-manyBibliographies"]
    let device = XCUIDevice.shared
    let original = device.orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    device.orientation = .portrait
    app.launch()
    openStudy(app)
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), name)
      XCTAssertTrue(app.frame.contains(button.frame), name)
      button.tap()
    }
    tap("library-Reference")
    tap("Open sample bibliography")
    let alert = app.alerts["Look up a reference"].firstMatch
    let field = alert.textFields["DOI, arXiv ID or ISBN"].firstMatch
    func prompt() {
      tap("Lookup…")
      XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
      XCTAssertTrue(app.frame.contains(alert.frame))
      XCTAssertEqual(field.placeholderValue, "DOI, arXiv ID or ISBN")
      XCTAssertTrue((field.value as? String ?? "").isEmpty || field.value as? String == field.placeholderValue)
      XCTAssertTrue(alert.staticTexts["If no local entry matches, MarginGraph sends the identifier to Crossref, arXiv or Open Library."].exists)
    }
    prompt()
    captureNotebookShelf("ISBN lookup")
    field.typeText("123")
    tap("Cancel")
    prompt()
    field.typeText("9780140328722")
    tap("Look Up")
    XCTAssertTrue(app.staticTexts["Enter a valid ISBN-10 or ISBN-13."].firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["reference-reading"].exists)
    prompt()
    field.typeText("9780140328721")
    device.orientation = .landscapeLeft
    // The system alert rotates in its own window. Wait for both frames.
    let landscape = NSPredicate { _, _ in
      let bounds = app.frame
      return bounds.width > bounds.height && bounds.contains(alert.frame) &&
        bounds.contains(field.frame) && alert.buttons["Look Up"].isHittable
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: landscape, object: app)],
                                  timeout: 6), .completed, app.debugDescription)
    XCTAssertEqual(field.value as? String, "9780140328721")
    captureNotebookShelf("ISBN landscape")
    tap("Look Up")
    let existing = "This reference is already in Coastal research and field observations volume 1.bib."
    XCTAssertTrue(app.staticTexts[existing].firstMatch.waitForExistence(timeout: 7), app.debugDescription)
    XCTAssertTrue(app.buttons["Edit…"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(app.staticTexts["Add Reference"].exists)
    captureNotebookShelf("ISBN existing reference")
  }

  func testBibliographyWorkspace() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography"]
    let device = XCUIDevice.shared
    let original = device.orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    device.orientation = .portrait
    app.launch()
    openStudy(app)
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), name + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), name)
      button.tap()
    }
    tap("library-Reference")
    tap("Open sample bibliography")
    tap("reference-reading")
    tap("Edit…")
    XCTAssertTrue(app.staticTexts["Citation key, reading"].waitForExistence(timeout: 5))
    let title = app.textFields["citation-field-title"]
    title.tap()
    title.typeText(" revised")
    let revised = (title.value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(revised.contains("revised"))
    tap("Save Entry")
    tap("Reload")
    XCTAssertTrue(app.staticTexts[revised].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
    device.orientation = .landscapeLeft
    XCTAssertTrue(app.buttons["reference-reading"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Edit…"].firstMatch.exists)
    device.orientation = .portrait
    tap("Copy to notebook…")
    tap("Field notes")
    tap("Save copy")
    tap("Notebook citations")
    tap("citation-Field notes")
    XCTAssertTrue(app.buttons["Edit citation"].waitForExistence(timeout: 5))
    tap("Done")
    tap("Reading.bib")
    if app.buttons["References"].waitForExistence(timeout: 2) { tap("References") }
    tap("Add Entry…")
    let key = app.textFields["Citation key"]
    XCTAssertTrue(key.waitForExistence(timeout: 5))
    XCTAssertTrue(app.staticTexts["Add Reference"].exists)
    XCTAssertGreaterThan(key.frame.minX, app.textFields["Entry type"].firstMatch.frame.maxX)
    captureNotebookShelf("Add Reference form")
    tap("Remove year")
    XCTAssertTrue(app.textFields["citation-field-year"].waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.textFields["citation-field-author"].exists)
    key.tap()
    key.typeText("extra")
    device.orientation = .landscapeLeft
    XCTAssertEqual(key.value as? String, "extra")
    device.orientation = .portrait
    XCTAssertEqual(key.value as? String, "extra")
    tap("Save Entry")
    tap("Delete…")
    tap("Cancel")
    tap("Delete…")
    tap("Delete")
    XCTAssertTrue(app.staticTexts["1 reference"].waitForExistence(timeout: 5))
    let search = app.textFields["Search title, author, citation key, or ISBN"]
    search.tap()
    search.typeText("absent")
    XCTAssertTrue(app.staticTexts["0 references"].waitForExistence(timeout: 5))
    tap("Clear search")
    XCTAssertTrue(app.buttons["reference-reading"].waitForExistence(timeout: 5))
    tap("reference-reading")
    tap("Close")
    tap("Notebook citations")
    XCTAssertTrue(app.buttons["citation-Field notes"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Reading.bib"].exists)
  }
}

extension MobileTests {
  func testReferenceNotebookPickerAcrossRotation() {
    checkReferenceNotebookPicker(largeText: false)
  }

  func testReferenceNotebookPickerAtLargeText() {
    checkReferenceNotebookPicker(largeText: true)
  }

  private func checkReferenceNotebookPicker(largeText: Bool) {
    continueAfterFailure = false
    let app = XCUIApplication()
    let device = XCUIDevice.shared
    let previous = device.orientation
    device.orientation = .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-sampleNotebookShelf"]
    if largeText {
      app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
    }
    app.launch()
    openStudy(app)
    let heading = app.staticTexts["Link Study Notebook"].firstMatch
    let field = app.textFields["Search notebooks"].firstMatch
    let winter = app.buttons["link-notebook-Winter"].firstMatch
    let alpha = app.buttons["link-notebook-Alpha"].firstMatch
    let save = app.buttons["Save Link"].firstMatch
    let cancel = app.buttons["Cancel"].firstMatch
    let automatic = app.buttons["Use Automatic Match"].firstMatch
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label)
      XCTAssertTrue(button.isHittable, button.debugDescription)
      button.tap()
    }
    func shot(_ name: String) { captureNotebookShelf((largeText ? "Large " : "") + name) }
    func checkPanel(reset: Bool) {
      XCTAssertTrue(heading.waitForExistence(timeout: 6), app.debugDescription)
      // The presentation covers the whole screen. Measure the actual content edges.
      let width = min(480, app.frame.width - 16)
      let frame = CGRect(x: app.frame.midX - width / 2, y: heading.frame.minY - 20, width: width, height: 420)
      XCTAssertTrue(app.frame.contains(frame))
      XCTAssertEqual(heading.frame.minX, frame.minX + 20, accuracy: 1)
      XCTAssertEqual(save.frame.maxY, frame.maxY - 8, accuracy: 1)
      XCTAssertEqual(winter.frame.width, width - 60, accuracy: 1)
      XCTAssertEqual(field.frame.minX, frame.minX + 20, accuracy: 5)
      XCTAssertEqual(save.frame.maxX, frame.maxX - 20, accuracy: 1)
      XCTAssertLessThan(cancel.frame.maxX, save.frame.minX)
      XCTAssertEqual(automatic.exists, reset)
      let actions = reset ? [automatic, cancel, save] : [cancel, save]
      for item in actions + [winter, alpha] {
        XCTAssertTrue(item.isHittable && frame.insetBy(dx: -1, dy: -1).contains(item.frame), item.debugDescription)
        XCTAssertGreaterThanOrEqual(item.frame.height, 43.5)
      }
      XCTAssertLessThanOrEqual(alpha.frame.maxY, winter.frame.minY)
      XCTAssertLessThanOrEqual(winter.frame.maxY, actions[0].frame.minY)
      if reset { XCTAssertFalse(automatic.frame.intersects(cancel.frame)) }
    }
    tap("library-Reference")
    tap("Open sample bibliography")
    tap("reference-reading")
    tap("Link Notebook…")
    checkPanel(reset: false)
    winter.tap()
    XCTAssertTrue(winter.isSelected)
    shot("Link notebook selection")
    field.tap()
    field.typeText("win")
    XCTAssertTrue(alpha.waitForNonExistence(timeout: 5))
    device.orientation = .landscapeLeft
    let landscape = NSPredicate { _, _ in
      app.frame.width > app.frame.height && winter.exists && winter.isHittable
        && abs(winter.frame.midX - app.frame.midX) < 1 && abs(winter.frame.width - 420) < 1
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: landscape, object: app)],
                                  timeout: 6), .completed)
    XCTAssertEqual(field.value as? String, "win")
    XCTAssertTrue(winter.isSelected)
    XCTAssertTrue(app.frame.contains(winter.frame))
    XCTAssertLessThanOrEqual(field.frame.maxY, winter.frame.minY)
    shot("Link notebook keyboard")
    field.typeText("ter")
    XCTAssertEqual(field.value as? String, "winter")
    winter.tap()
    XCTAssertTrue(save.waitForExistence(timeout: 5))
    tap("Save Link")
    XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    device.orientation = .portrait
    tap("Change Link…")
    checkPanel(reset: true)
    XCTAssertTrue(winter.isSelected)
    shot("Change notebook link")
    alpha.tap()
    XCTAssertTrue(alpha.isSelected)
    cancel.tap()
    XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    tap("Change Link…")
    XCTAssertTrue(winter.waitForExistence(timeout: 5) && winter.isSelected)
    tap("Use Automatic Match")
    XCTAssertTrue(app.buttons["Link Notebook…"].waitForExistence(timeout: 6))
  }

  func testReferenceStudyNavigation() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-sampleReview"]
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    tap("library-Reference")
    tap("Open sample bibliography")
    tap("reference-reading")
    tap("Link Notebook…")
    XCTAssertTrue(app.textFields["Search notebooks"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["link-notebook-Field notes"].firstMatch.isSelected)
    captureNotebookShelf("Automatic notebook match")
    tap("Save Link")
    tap("Reload")
    XCTAssertTrue(app.buttons["Change Link…"].waitForExistence(timeout: 5))
    tap("Open PDF & Mind Map")
    let bar = app.buttons["Back"].firstMatch
    XCTAssertTrue(bar.waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertTrue(app.buttons["Collapse document"].waitForExistence(timeout: 5), app.debugDescription)
    tap("Bibliography")
    let source = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '@book{reading'")).firstMatch
    XCTAssertTrue(source.waitForExistence(timeout: 8), app.debugDescription)
    let done = app.buttons["Done"].firstMatch
    for landscape in [false, true] {
      if landscape { rotate(app, to: .landscapeLeft, showing: done) }
      XCTAssertTrue(app.staticTexts["Linked BibTeX"].exists)
      XCTAssertTrue(app.staticTexts["Reading.bib"].exists)
      XCTAssertTrue(source.label.contains("Study Author"))
      XCTAssertTrue(done.isHittable && app.frame.contains(done.frame))
      XCTAssertGreaterThanOrEqual(done.frame.height, 44)
      XCTAssertTrue(app.frame.contains(source.frame))
      captureNotebookShelf(landscape ? "Rotated linked entry" : "Linked BibTeX")
    }
    tap("Done")
    rotate(app, to: .portrait, showing: bar)
    bar.tap()
    tap("Change Link…")
    tap("Use Automatic Match")
    XCTAssertTrue(app.buttons["Link Notebook…"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Open PDF & Mind Map"].exists)
  }
}

extension MobileTests {
  func testLiteratureChoiceAndVideoTemplate() {
    checkLiteratureChoice(largeText: false)
  }

  func testLiteratureChoiceAtLargeText() {
    checkLiteratureChoice(largeText: true)
  }

  private func checkLiteratureChoice(largeText: Bool) {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    device.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-sampleLiterature"]
    if largeText {
      app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
    }
    app.launch()
    openStudy(app)
    let heading = app.staticTexts["Open Literature Note"].firstMatch
    let cancel = app.buttons["Cancel"].firstMatch
    let book = app.buttons["Book / PDF Note"].firstMatch
    let video = app.buttons["Video Note"].firstMatch
    let editor = app.textViews["literature-text"].firstMatch
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label)
      XCTAssertTrue(button.isHittable, button.debugDescription)
      button.tap()
    }
    func checkLayout(_ orientation: String) {
      XCTAssertTrue(heading.waitForExistence(timeout: 6), app.debugDescription)
      let window = app.frame
      let width = min(470, window.width - 16)
      let left = window.midX - width / 2 + 20
      XCTAssertEqual(heading.frame.minX, left, accuracy: 1)
      XCTAssertEqual(cancel.frame.minX, left, accuracy: 1)
      for button in [cancel, book, video] {
        XCTAssertTrue(window.contains(button.frame) && button.isHittable, button.debugDescription)
        XCTAssertGreaterThanOrEqual(button.frame.height, 43.5)
        XCTAssertGreaterThanOrEqual(button.frame.minX, left - 1)
        XCTAssertLessThanOrEqual(button.frame.maxX, window.maxX - left + 1)
      }
      for (first, second) in [(cancel, book), (book, video)] {
        XCTAssertTrue(first.frame.maxX <= second.frame.minX || first.frame.maxY <= second.frame.minY)
      }
      if !largeText || width == 470 {
        XCTAssertEqual(cancel.frame.midY, book.frame.midY, accuracy: 1)
        XCTAssertEqual(book.frame.midY, video.frame.midY, accuracy: 1)
        XCTAssertEqual(video.frame.maxX, window.maxX - left, accuracy: 1)
      }
      if !largeText { XCTAssertEqual(video.frame.midY - heading.frame.minY, 70, accuracy: 2) }
      captureNotebookShelf((largeText ? "Large " : "") + "Literature choice " + orientation)
    }
    tap("library-Reference")
    tap("Open sample bibliography")
    tap("reference-reading")
    tap("Open Literature Note…")
    checkLayout("portrait")
    device.orientation = .landscapeLeft
    let rotated = NSPredicate { _, _ in
      app.frame.width > app.frame.height && abs(heading.frame.minX - (app.frame.midX - 215)) < 1
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: rotated, object: app)],
                                  timeout: 6), .completed)
    checkLayout("landscape")
    cancel.tap()
    XCTAssertTrue(heading.waitForNonExistence(timeout: 5))
    XCTAssertFalse(editor.exists)
    device.orientation = .portrait
    tap("Open Literature Note…")
    tap("Video Note")
    XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertTrue((editor.value as? String)?.contains(":reading:video:literature:") == true)
    tap("Done")
    XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Open Literature Note…"].firstMatch.isHittable)
  }

  #if targetEnvironment(simulator)
  func testLiteratureFolderPickerCancellation() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography"]
    app.launch()
    openStudy(app)
    func tap(_ title: String) {
      let button = app.buttons[title].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), title)
      button.tap()
    }
    tap("library-Reference")
    tap("Open sample bibliography")
    tap("reference-reading")
    tap("Open Literature Note…")
    tap("Book / PDF Note")
    // Files can hide Cancel in compact windows. The chooser's own Cancel
    // can still appear in the hierarchy underneath the system sheet.
    let files = app.navigationBars.containing(.button, identifier: "Open").firstMatch
    XCTAssertTrue(files.waitForExistence(timeout: 8), app.debugDescription)
    // In a split Files window, Cancel belongs to the sidebar navigation bar.
    let cancel = app.navigationBars.buttons["Cancel"].firstMatch
    if cancel.exists && cancel.isHittable { cancel.tap() }
    else {
      let start = files.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
      start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
    }
    XCTAssertTrue(files.waitForNonExistence(timeout: 6))
    XCTAssertTrue(app.buttons["Book / PDF Note"].firstMatch.isHittable)
    XCTAssertFalse(app.textViews["literature-text"].exists)
    tap("Cancel")
    XCTAssertTrue(app.buttons["Open Literature Note…"].firstMatch.waitForExistence(timeout: 6))
  }
  #endif

  func testOpenLiteratureNote() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleBibliography", "-sampleLiterature"]
    let device = XCUIDevice.shared
    let original = device.orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    device.orientation = .portrait
    app.launch()
    openStudy(app)
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), label)
      button.tap()
    }
    tap("library-Reference")
    tap("Open sample bibliography")
    tap("reference-reading")
    tap("Open Literature Note…")
    tap("Book / PDF Note")
    let editor = app.textViews["literature-text"]
    XCTAssertTrue(editor.waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertTrue((editor.value as? String)?.contains("cite:&reading") == true)
    editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
    editor.typeText("\nPersonal observation")
    device.orientation = .landscapeLeft
    XCTAssertTrue((editor.value as? String)?.contains("Personal observation") == true)
    tap("Save")
    device.orientation = .portrait
    tap("Open Literature Note…")
    tap("Video Note")
    XCTAssertTrue(editor.waitForExistence(timeout: 6))
    let saved = editor.value as? String
    XCTAssertTrue(saved?.contains("Personal observation") == true)
    XCTAssertTrue(saved?.contains(":reading:book:literature:") == true)
    editor.tap()
    editor.typeText("discard this")
    tap("Cancel")
    tap("Discard changes")
    tap("Open Literature Note…")
    tap("Book / PDF Note")
    XCTAssertTrue(editor.waitForExistence(timeout: 6))
    XCTAssertEqual(editor.value as? String, saved)
    tap("Done")
  }
}

extension MobileTests {
  func testNativeOriginalRecoversCardPreview() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleNativeRecovery"]
    app.launch()
    openStudy(app)
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Archive notebook'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 10))
    notebook.tap()
    chooseStudyMode("Outline", in: app)
    let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Archive card'")).firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 8))
    card.tap()
    openSelectedEditor(app)
    let form = app.collectionViews["cardEditor.form"].firstMatch
    let image = form.images["Image excerpt"].firstMatch
    XCTAssertTrue(image.waitForExistence(timeout: 8))
    let initial = image.frame
    XCTAssertGreaterThan(initial.height, 60)
    XCTAssertTrue(app.frame.contains(initial))
    captureNotebookShelf("Recovered native image")
    XCTAssertEqual(image.frame, initial)
    XCTAssertFalse(form.staticTexts["Image unavailable"].exists)
  }

  func testLegacySnapshot() { checkLegacyCard(existing: false) }
  func testExistingLibraryRecoversCardPreview() { checkLegacyCard(existing: true) }

  private func checkLegacyCard(existing: Bool) {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleLegacySnapshot"]
    if existing { app.launchArguments.append("-existingLibrary") }
    app.launch()
    openStudy(app)
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Legacy notebook'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 10), app.debugDescription)
    notebook.tap()
    chooseStudyMode("Outline", in: app)
    app.buttons["Recovered card"].firstMatch.tap()
    openSelectedEditor(app)
    let form = app.collectionViews["cardEditor.form"].firstMatch
    let image = form.images["Image excerpt"].firstMatch
    XCTAssertTrue(image.waitForExistence(timeout: 8))
    XCTAssertFalse(form.staticTexts["Image unavailable"].exists)
    if existing {
      let initial = image.frame
      XCTAssertGreaterThan(initial.height, 80)
      let end = Date().addingTimeInterval(2)
      repeat {
        XCTAssertFalse(form.staticTexts["Image unavailable"].exists)
        XCTAssertEqual(image.frame, initial)
      } while Date() < end
      captureNotebookShelf("Recovered existing image")
    } else {
      captureNotebookShelf("Recovered archive image")
    }
    tapCardEditorButton("Formatted notes", in: app)
    let note = app.textViews["Note text"]
    XCTAssertTrue(note.waitForExistence(timeout: 5))
    XCTAssertEqual(note.value as? String, "Original with local edits\n#archived")
    app.buttons["note.selectAll"].tap()
    XCTAssertEqual(app.buttons["note.format.bold"].value as? String, "On")
  }

  func testNotebookImportFromShare() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText", "-sampleMarginNote"]
    app.launch()
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), app.debugDescription)
      button.tap()
    }
    tap("book-Field notes")
    chooseStudyMode("Map", in: app)
    tap("Share / Export")
    tap("Import MarginNote 3…")
    XCTAssertTrue(app.alerts.buttons["New Library"].waitForExistence(timeout: 5))
    app.alerts.buttons["Cancel"].tap()
    XCTAssertTrue(app.buttons["Active recall"].waitForExistence(timeout: 5))
    tap("Share / Export")
    tap("Import MarginNote 3…")
    tap("Current Library")
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 12), app.debugDescription)
    chooseStudyMode("Outline", in: app)
    XCTAssertTrue(app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'Archive card'")).firstMatch.waitForExistence(timeout: 6), app.debugDescription)
  }

  func testImportMarginNote() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMarginNote"]
    app.launch()
    openStudy(app)
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), name + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame))
      button.tap()
    }
    openShelfMenu("Add", in: app)
    tap("Import MarginNote 3…")
    tap("New Library")
    notebookDocumentAction("Next page", in: app)
    chooseStudyMode("Outline", in: app)
    XCTAssertTrue(app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'Archive card'")).firstMatch.waitForExistence(timeout: 6), app.debugDescription)
    tap("Back")
    openShelfMenu("Libraries", in: app)
    app.buttons["Library Tools…"].tap()
    XCTAssertTrue(app.buttons["Share original MarginNote file"].waitForExistence(timeout: 5))
  }

  func testOriginalImportChoicesStayInsideShelf() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleNativeRecovery"]
    app.launch()
    XCTAssertTrue(app.buttons["folder-Notebook"].waitForExistence(timeout: 12))
    openStudy(app)
    openShelfMenu("Libraries", in: app)
    app.buttons["Library Tools…"].tap()
    app.buttons["Export library with files"].tap()
    let panel = app.scrollViews["shelf.libraryMenu"].firstMatch
    for landscape in [false, true] {
      if landscape { device.orientation = .landscapeLeft }
      for label in ["Back from Export library with files", "Without original imports", "Include original imports"] {
        let button = app.buttons[label].firstMatch
        let visible = NSPredicate { _, _ in
          guard button.exists, button.isHittable, panel.exists else { return false }
          return (app.frame.width > app.frame.height) == landscape && app.frame.contains(panel.frame)
            && panel.frame.insetBy(dx: -1, dy: -1).contains(button.frame) && button.frame.height >= 44
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visible, object: app)],
                                      timeout: 6), .completed, label)
      }
      captureNotebookShelf(landscape ? "Original imports landscape" : "Original imports portrait")
    }
    app.buttons["Back from Export library with files"].tap()
    XCTAssertTrue(app.buttons["Export library with files"].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Include original imports"].exists)
  }
}

extension MobileTests {
  func testExportMarginNote() { checkDocumentPackage(original: false) }
  func testExactDocumentPackage() { checkDocumentPackage(original: true) }
  func testEPUBDocumentPackage() { checkDocumentPackage(original: true, epub: true) }

  private func checkDocumentPackage(original: Bool, epub: Bool = false) {
    continueAfterFailure = false
    let app = XCUIApplication()
    let fixture = epub ? "-samplePackagedEPUB" : (original ? "-sampleNativeRecovery" : "-sampleReview")
    app.launchArguments = ["-isolatedStudyTest", fixture]
    app.launch()
    if original {
      let folder = app.buttons["folder-Notebook"]
      XCTAssertTrue(folder.waitForExistence(timeout: 10))
      folder.tap()
    }
    openShelfMenu("Actions for Field notes", in: app)
    let export = app.buttons["Export to MarginNote Package (.marginpkg)…"].firstMatch
    XCTAssertTrue(export.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(export.frame))
    if original { captureNotebookShelf(epub ? "EPUB document export" : "Original document export") }
    export.tap()
    assertSaveToFilesAvailable(in: app)
    if original { captureNotebookShelf(epub ? "EPUB document share" : "Original document share") }
  }
}

// The share sheet uses the device's language even when the app runs in English.
private func assertSaveToFilesAvailable(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
  let labels = ["Save to Files", "保存到“文件”"]
  let save = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", labels)).firstMatch
  XCTAssertTrue(save.waitForExistence(timeout: 12), "Missing Save to Files action", file: file, line: line)
}

extension MobileTests {
  func testCurrentLibraryImport() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMarginNote", "-sampleConflict"]
    app.launch()
    openStudy(app)
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), name + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame))
      button.tap()
    }
    func start() {
      openShelfMenu("Add", in: app)
      tap("Import MarginNote 3…")
      tap("Current Library")
      XCTAssertTrue(app.buttons["Merge"].waitForExistence(timeout: 10))
      XCTAssertFalse(app.navigationBars.buttons["Import"].isEnabled)
    }
    start()
    tap("Replace")
    tap("Import")
    XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5))
    app.alerts.buttons["Cancel"].tap()
    tap("Cancel")
    start()
    tap("Merge")
    tap("Import")
    chooseStudyMode("Outline", in: app)
    for title in ["Archive card", "Local card"] {
      XCTAssertTrue(app.descendants(matching: .any).matching(
        NSPredicate(format: "label CONTAINS %@", title)).firstMatch.waitForExistence(timeout: 6), app.debugDescription)
    }
  }
}

extension MobileTests {
  func testNotebookWindows() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let device = XCUIDevice.shared
    let prior = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    openNotebookActions(app)
    let open = app.buttons["Open in New Window"].firstMatch
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Notebook window actions"
    shot.lifetime = .keepAlways
    add(shot)
    guard pad else {
      XCTAssertFalse(open.exists)
      return
    }
    guard open.waitForExistence(timeout: 5) else { return XCTFail("Missing iPad window action") }
    XCTAssertTrue(app.frame.contains(open.frame))
    open.tap()
    // iPadOS can tile the scenes or open the new one full screen. The
    // original scene can still be first in the accessibility hierarchy.
    let secondary = app.windows.containing(NSPredicate(format: "identifier IN %@",
      ["document.toolbar.secondary", "study.toolbar.secondary"])).firstMatch
    XCTAssertTrue(secondary.waitForExistence(timeout: 10), app.debugDescription)
    let readers = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    readers.name = "Two notebook windows"
    readers.lifetime = .keepAlways
    add(readers)
    let restore = secondary.buttons["Restore study pane"].firstMatch
    if restore.exists { restore.tap() }
    XCTAssertTrue(secondary.buttons["Observation"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    func actions() {
      secondary.buttons["Notebook Settings"].firstMatch.tap()
      app.buttons["More notebook actions"].firstMatch.tap()
    }
    actions()
    let close = app.buttons["Close Window"].firstMatch
    guard close.waitForExistence(timeout: 5) else { return XCTFail("Missing second window") }
    XCTAssertTrue(secondary.frame.contains(close.frame))
    app.buttons["New card"].firstMatch.tap()
    let title = app.textViews["Title"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    title.tap()
    title.typeText("Both windows show this note")
    app.buttons["Save"].firstMatch.tap()
    XCTAssertTrue(secondary.buttons["Both windows show this note"].firstMatch.waitForExistence(timeout: 5))
    actions()
    close.tap()
    XCTAssertTrue(secondary.waitForNonExistence(timeout: 8))
    chooseStudyMode("Map", in: app)
    XCTAssertTrue(app.buttons["Both windows show this note"].firstMatch.waitForExistence(timeout: 5))
    openNotebookActions(app)
    XCTAssertFalse(close.exists)
  }

  func testCardEditorKeyboardActions() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    app.buttons["We learn from field observations"].firstMatch.tap()
    let editor = app.navigationBars["Edit Card"]
    func open() {
      app.buttons["Edit Card"].firstMatch.tap()
      XCTAssertTrue(editor.waitForExistence(timeout: 5))
      XCTAssertEqual(app.textViews["Title"].value as? String, "We learn from field observations")
    }
    func cancel() {
      app.typeKey(".", modifierFlags: .command)
    }
    open()
    app.typeKey(.command, modifierFlags: [])
    app.buttons["Purple"].tap()
    let notes = app.textViews["Comments & Notes"]
    // Tap beyond the one-line note to put the caret at its end.
    notes.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: notes.frame.width - 12, dy: 12)).tap()
    notes.typeText("\nSecond paragraph")
    XCTAssertEqual(notes.value as? String, "What did we see?\nSecond paragraph")
    assertWritingFieldVisible(notes, in: app)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Card editor keyboard draft"
    shot.lifetime = .keepAlways
    add(shot)
    cancel()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    open()
    XCTAssertEqual(notes.value as? String, "What did we see?")
    XCTAssertTrue(app.buttons["Blue"].isSelected)
    let tag = app.textFields["Add tag..."]
    tag.tap()
    tag.typeText("field")
    XCTAssertEqual(tag.value as? String, "field")
    assertWritingFieldVisible(tag, in: app)
    tag.typeText("\n")
    XCTAssertTrue(editor.exists)
    XCTAssertTrue(app.buttons["Remove tag field"].waitForExistence(timeout: 5), app.debugDescription)
    tapCardEditorButton("Formatted notes", in: app)
    let sheet = app.navigationBars["Formatted notes"]
    let rich = app.textViews["Note text"]
    rich.tap()
    rich.typeText("\nDiscard")
    XCTAssertTrue((rich.value as? String)?.contains("\n") == true)
    cancel()
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
    XCTAssertTrue(editor.exists)
    XCTAssertEqual(notes.value as? String, "What did we see?")
    cancel()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    open()
    app.buttons["Orange"].tap()
    tapCardEditorButton("Formatted notes", in: app)
    XCTAssertTrue(sheet.waitForExistence(timeout: 5))
    // Send the literal line feed through XCTest to exercise native Return.
    app.typeKey("\n", modifierFlags: [])
    XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
    XCTAssertTrue(editor.exists)
    app.typeKey("\n", modifierFlags: [])
    XCTAssertTrue(editor.waitForNonExistence(timeout: 5), app.debugDescription)
    open()
    XCTAssertTrue(app.buttons["Orange"].isSelected)
  }

  func testCardAndColorHistory() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    app.buttons["Observation"].firstMatch.tap()
    let pencil = app.buttons["Edit selected card"].firstMatch
    let colors = app.buttons["Change color"].firstMatch
    let undo = app.buttons["Undo"].firstMatch
    let redo = app.buttons["Redo"].firstMatch
    let editor = app.navigationBars["Edit Card"]
    func checkColor(_ name: String) {
      XCTAssertTrue(pencil.waitForExistence(timeout: 5))
      if colors.exists { XCTAssertEqual(colors.value as? String, name) }
      else { XCTAssertTrue(app.buttons["Color " + name].firstMatch.isSelected) }
    }
    checkColor("Blue")
    if colors.exists { colors.tap() }
    app.buttons["Color Purple"].firstMatch.tap()
    checkColor("Purple")
    XCTAssertEqual(undo.value as? String, "Undo Change Color")
    openSelectedEditor(app)
    app.buttons["Orange"].firstMatch.tap()
    let title = app.textViews["Title"]
    title.tap()
    app.typeKey(.command, modifierFlags: [])
    app.typeKey("a", modifierFlags: .command)
    XCTAssertFalse(app.buttons["Save"].firstMatch.isEnabled)
    let revised = "Observation revised after more study"
    title.typeText(revised)
    XCTAssertEqual(title.value as? String, revised)
    app.buttons["Save"].firstMatch.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    XCTAssertEqual(undo.value as? String, "Undo Edit Card")
    undo.tap()
    checkColor("Purple")
    XCTAssertTrue(app.buttons["Observation"].firstMatch.exists)
    XCTAssertEqual(undo.value as? String, "Undo Change Color")
    let restored = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    restored.name = "Undo Edit Card"
    restored.lifetime = .keepAlways
    add(restored)
    undo.tap()
    checkColor("Blue")
    XCTAssertFalse(undo.isEnabled)
    XCTAssertEqual(redo.value as? String, "Redo Change Color")
    redo.tap()
    checkColor("Purple")
    XCTAssertEqual(redo.value as? String, "Redo Edit Card")
    redo.tap()
    checkColor("Orange")
    openSelectedEditor(app)
    XCTAssertEqual(title.value as? String, revised)
    XCTAssertTrue(app.buttons["Orange"].firstMatch.isSelected)
    let saved = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    saved.name = "Redo Edit Card"
    saved.lifetime = .keepAlways
    add(saved)
    app.buttons["Save"].firstMatch.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
    undo.tap()
    checkColor("Purple")
    XCTAssertTrue(app.buttons["Observation"].firstMatch.exists)
  }

  func testCardEditorLayoutAndDraft() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let device = XCUIDevice.shared
    let prior = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    app.buttons["We learn from field observations"].firstMatch.tap()
    func open() {
      let edit = app.buttons["Edit Card"].firstMatch
      XCTAssertTrue(edit.waitForExistence(timeout: 5) && edit.isEnabled)
      edit.tap()
      XCTAssertTrue(app.navigationBars["Edit Card"].waitForExistence(timeout: 5))
      XCTAssertEqual(app.textViews["Title"].value as? String, "We learn from field observations")
    }
    open()
    let blue = app.buttons["Blue"].firstMatch
    let title = app.textViews["Title"]
    let notes = app.textViews["Comments & Notes"]
    XCTAssertTrue(blue.waitForExistence(timeout: 5) && blue.isSelected)
    XCTAssertEqual(title.value as? String, "We learn from field observations")
    XCTAssertEqual(notes.value as? String, "What did we see?")
    XCTAssertLessThan(blue.frame.maxY, title.frame.minY)
    XCTAssertLessThan(title.frame.maxY, notes.frame.minY)
    XCTAssertLessThanOrEqual(notes.frame.minY - title.frame.maxY, 90, "Unexpected gap above notes")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Card editor layout"
    shot.lifetime = .keepAlways
    add(shot)
    let form = app.collectionViews["cardEditor.form"].firstMatch
    func checkPlainCardActions(landscape: Bool) {
      let positioned = NSPredicate { _, _ in
        let window = app.frame
        return (window.width > window.height) == landscape && form.exists
          && abs(form.frame.midX - window.midX) < 1
      }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: positioned, object: app)],
                                  timeout: 4), .completed)
      for name in ["Delete card", "Formatted notes"] {
        let button = app.buttons[name].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 4), name)
        XCTAssertTrue(form.frame.contains(button.frame), "\(name) \(button.frame) outside \(form.frame)")
        XCTAssertTrue(button.isHittable, name)
        XCTAssertGreaterThanOrEqual(button.frame.height, 44, name)
        XCTAssertGreaterThanOrEqual(button.frame.width, 44, name)
        XCTAssertFalse(button.frame.intersects(notes.frame), name)
      }
    }
    checkPlainCardActions(landscape: pad)
    if pad {
      device.orientation = .portrait
      checkPlainCardActions(landscape: false)
      device.orientation = .landscapeLeft
      checkPlainCardActions(landscape: true)
    }
    app.buttons["More colors"].tap()
    let teal = app.buttons["Teal"].firstMatch
    XCTAssertTrue(teal.waitForExistence(timeout: 4) && form.frame.contains(teal.frame))
    teal.tap()
    app.buttons["Cancel"].tap()
    open()
    XCTAssertTrue(blue.isSelected)
    app.buttons["More colors"].tap()
    teal.tap()
    app.buttons["Fewer colors"].tap()
    let input = app.textFields["Add tag..."]
    input.tap()
    input.typeText("field, source")
    device.orientation = pad ? .portrait : .landscapeLeft
    XCTAssertEqual(input.value as? String, "field, source")
    app.buttons["Save"].tap()
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForNonExistence(timeout: 5))
    device.orientation = pad ? .landscapeLeft : .portrait
    open()
    XCTAssertEqual(app.buttons["More colors"].value as? String, "Teal")
    XCTAssertTrue(app.buttons["Remove tag field"].exists)
    app.buttons["Remove tag field"].tap()
    notes.tap()
    notes.typeText(" Second visit.")
    let editedNotes = notes.value as? String
    XCTAssertTrue(editedNotes?.contains("Second visit.") == true)
    app.buttons["Save"].tap()
    open()
    XCTAssertEqual(notes.value as? String, editedNotes)
    XCTAssertFalse(app.buttons["Remove tag field"].exists)
    XCTAssertTrue(app.buttons["Remove tag source"].exists)
    app.buttons["Cancel"].tap()
  }

  func testMapCardContextMenu() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    let card = app.buttons["Observation"].firstMatch
    func openMenu(pointer: Bool = false) {
      XCTAssertTrue(card.waitForExistence(timeout: 5))
      let point = card.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.45))
      if pointer { point.rightClick() } else { point.press(forDuration: 0.8) }
      XCTAssertTrue(app.buttons["Edit Title"].waitForExistence(timeout: 5), app.debugDescription)
    }
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    openMenu()
    let labels = ["Edit Title", "Edit Details…", "Add to Review Deck…", "Copy Title",
                  "Copy Note Content", "Copy Deep Link", "Card Color", "Delete Note"]
    for label in labels {
      let item = app.buttons[label].firstMatch
      XCTAssertTrue(item.exists, label)
      if item.isHittable { XCTAssertTrue(canvas.frame.contains(item.frame), label) }
    }
    capture("MindMap card actions")
    app.buttons["Card Color"].tap()
    app.buttons["Purple"].tap()
    openMenu(pointer: pad)
    app.buttons["Card Color"].tap()
    XCTAssertTrue(app.buttons["✓ Purple"].waitForExistence(timeout: 4))
    app.buttons["✓ Purple"].tap()
    openMenu()
    app.buttons["Edit Details…"].tap()
    XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
    capture("MindMap card details")
    app.buttons["Cancel"].tap()
    openMenu()
    app.buttons["Add to Review Deck…"].tap()
    XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 5))
    app.buttons["Cancel"].tap()
    openMenu()
    app.buttons["Delete Note"].tap()
    XCTAssertTrue(app.alerts["Delete this card?"].waitForExistence(timeout: 5))
    app.alerts.buttons["Cancel"].tap()
    openMenu()
    app.buttons["Copy Title"].tap()
    XCTAssertFalse(app.buttons["Edit Title"].exists)
    openMenu()
    app.buttons["Edit Title"].tap()
    let field = app.descendants(matching: .any)["Card title"].firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "Observation")
    app.buttons["Cancel card title"].tap()
    if !pad {
      openMenu()
      device.orientation = .landscapeLeft
      XCTAssertFalse(app.buttons["Edit Title"].exists)
      chooseStudyMode("Map", in: app)
      openMenu()
      let rows = app.scrollViews.containing(.button, identifier: "Delete Note").firstMatch
      XCTAssertTrue(canvas.frame.contains(rows.frame))
      rows.swipeUp()
      let delete = app.buttons["Delete Note"]
      XCTAssertTrue(delete.isHittable && rows.frame.contains(delete.frame))
      delete.tap()
      app.alerts.buttons["Cancel"].tap()
    }
  }

  func testDragMapBranches() {
    checkBranchMoves(in: .portrait)
  }

  func testDragMapBranchesInLandscape() {
    checkBranchMoves(in: .landscapeLeft)
  }

  private func checkBranchMoves(in orientation: UIDeviceOrientation) {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = orientation
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapDrag"]
    app.launch()
    func button(_ name: String) -> XCUIElement {
      let element = app.buttons[name].firstMatch
      XCTAssertTrue(element.waitForExistence(timeout: 8), name + app.debugDescription)
      return element
    }
    func drag(_ name: String, onto target: String, edge: CGFloat = 0.5) {
      let start = button(name).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      let end = button(target).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: edge))
      start.press(forDuration: 0.9, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
    }
    button("book-Field notes").tap()
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: false, in: app)
    if orientation.isLandscape {
      let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
      XCTAssertTrue(grip.waitForExistence(timeout: 6))
      if grip.identifier == "divider.stacked" {
        openNotebookActions(app)
        button("Place panes side by side").tap()
      }
      grip.doubleTap()
      XCTAssertEqual(grip.frame.midX, app.frame.midX, accuracy: 2)
      if app.buttons["Show Overview Window"].exists { button("Show Overview Window").tap() }
    }
    button("Fit map").tap()
    if orientation.isLandscape {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = "Landscape branch fit"
      shot.lifetime = .keepAlways
      add(shot)
      let first = button("Observe").frame
      let last = button("Review").frame
      let layers = button("Mind maps").frame
      let overview = app.descendants(matching: .any)["Map overview"].firstMatch
      XCTAssertTrue(overview.exists)
      XCTAssertGreaterThanOrEqual(first.minY, layers.maxY, "Keep the top insertion edge accessible")
      XCTAssertFalse(last.intersects(button("map.mode.drag").frame))
      XCTAssertFalse(last.intersects(button("map.mode.select").frame))
      XCTAssertFalse(last.intersects(overview.frame))
    }
    drag("Review", onto: "Observe", edge: 0.03)
    XCTAssertTrue(button("Undo").isEnabled)
    XCTAssertLessThan(button("Review").frame.midY, button("Observe").frame.midY)
    button("Undo").tap()
    XCTAssertGreaterThan(button("Review").frame.midY, button("Observe").frame.midY)
    button("Redo").tap()
    XCTAssertLessThan(button("Review").frame.midY, button("Observe").frame.midY)
    // Redo centers Review and can put Practice in the iPad Dock's gesture area.
    button("Fit map").tap()
    drag("Practice", onto: "Observe")
    button("Fit map").tap()
    XCTAssertGreaterThan(button("Practice").frame.midX, button("Observe").frame.midX)
    button("Collapse").tap()
    XCTAssertFalse(app.buttons["Practice"].exists)
    button("Expand").tap()
    XCTAssertTrue(button("Practice").isHittable)
    app.buttons["Back"].firstMatch.tap()
    button("book-Field notes").tap()
    chooseStudyMode("Map", in: app)
    button("Fit map").tap()
    XCTAssertLessThan(button("Review").frame.midY, button("Observe").frame.midY)
    XCTAssertGreaterThan(button("Practice").frame.midX, button("Observe").frame.midX)
    // A drop on our own descendant must not fall through to a paper
    // move, create an undo entry, or interfere with the next valid lift.
    XCTAssertFalse(button("Undo").isEnabled)
    drag("Observe", onto: "Practice")
    XCTAssertFalse(button("Undo").isEnabled)
    XCTAssertGreaterThan(button("Practice").frame.midX, button("Observe").frame.midX)
    captureNotebookShelf("Branch rejected descendant \(orientation.isLandscape ? "landscape" : "portrait")")
    if orientation.isLandscape {
      let divider = app.descendants(matching: .any)["Resize panes"].firstMatch
      let canvas = app.scrollViews["Mind map canvas"].firstMatch
      let originallyLeft = canvas.frame.midX < divider.frame.midX
      for left in [originallyLeft, !originallyLeft] {
        // The two 44-point collapse targets extend past the center button.
        let handle = CGRect(x: divider.frame.midX - 50, y: divider.frame.midY - 22, width: 100, height: 44)
        for title in ["Review", "Observe", "Practice"] {
          let card = button(title).frame
          XCTAssertFalse(card.intersects(handle), "\(title) \(card) under divider \(handle)")
          XCTAssertTrue(canvas.frame.contains(card), title)
        }
        captureNotebookShelf(left ? "Fitted map left" : "Fitted map right")
        notebookSetting("Swap panes", in: app)
        let moved = NSPredicate { _, _ in (canvas.frame.midX < divider.frame.midX) != left }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: moved, object: app)], timeout: 5),
                       .completed)
        button("Fit map").tap()
      }
    }
    drag("Practice", onto: "Review", edge: 0.97)
    button("Fit map").tap()
    XCTAssertEqual(button("Practice").frame.midX, button("Review").frame.midX, accuracy: 12)
    XCTAssertLessThan(button("Practice").frame.midY, button("Observe").frame.midY)
    captureNotebookShelf("Branch moved after rejection \(orientation.isLandscape ? "landscape" : "portrait")")
    button("Undo").tap()
    button("Fit map").tap()
    XCTAssertFalse(button("Undo").isEnabled)
    XCTAssertGreaterThan(button("Practice").frame.midX, button("Observe").frame.midX)
  }
}

extension MobileTests {
  func testRecentLibrariesAndRestore() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    device.orientation = phone ? .portrait : .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleLibraryMove"]
    app.launch()
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), name)
      XCTAssertTrue(app.frame.insetBy(dx: -0.5, dy: -0.5).contains(item.frame), item.debugDescription)
      return item
    }
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func openMenu() { openShelfMenu(phone ? "Libraries" : "Library options", in: app) }
    func switchLibrary(from current: String, to next: String) {
      openMenu()
      button("Libraries…").tap()
      let active = button(current)
      let target = button(next)
      XCTAssertFalse(active.isEnabled)
      XCTAssertLessThan(active.frame.midY, target.frame.midY)
      XCTAssertTrue(target.isHittable)
      capture("Recent libraries from " + current)
      target.tap()
    }
    _ = button("book-Field notes")
    switchLibrary(from: "Reading", to: "Archive")
    _ = button("Try a sample PDF")
    switchLibrary(from: "Archive", to: "Reading")
    _ = button("book-Field notes")
    openMenu()
    button("Manage Libraries…").tap()
    let remove = button("Remove library from list")
    XCTAssertEqual(remove.value as? String, "Reading")
    XCTAssertGreaterThanOrEqual(remove.frame.width, 44)
    XCTAssertGreaterThanOrEqual(remove.frame.height, 44)
    XCTAssertEqual(app.buttons.matching(identifier: "Remove library from list").count, 1)
    capture("Manage registered libraries")
    remove.tap()
    let alert = app.alerts["Remove library from list?"]
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(alert.frame))
    XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Archive'")).firstMatch.exists)
    capture("Remove library confirmation")
    alert.buttons["Cancel"].tap()
    XCTAssertTrue(app.staticTexts["2 libraries registered"].exists)
    remove.tap()
    alert.buttons["Remove from List"].tap()
    XCTAssertTrue(app.staticTexts["1 library registered"].waitForExistence(timeout: 5))
    XCTAssertFalse(remove.exists)
    button("Add Library…").tap()
    button("Restore Library…").tap()
    _ = button("Reading")
    capture("Restore local library")
    button("Reading").tap()
    XCTAssertTrue(app.staticTexts["2 libraries registered"].waitForExistence(timeout: 5))
    button("Open Library").tap()
    button("book-Field notes").tap()
    chooseStudyMode("Map", in: app)
    _ = button("Travel notes")
  }

  func testManageLibrariesAliasDefaultAndSwitching() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    device.orientation = phone ? .portrait : .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleLibraryMove"]
    app.launch()
    func button(_ label: String) -> XCUIElement {
      let item = app.buttons[label].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), label)
      XCTAssertTrue(app.frame.insetBy(dx: -0.5, dy: -0.5).contains(item.frame), item.debugDescription)
      return item
    }
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    _ = button("book-Field notes")
    if phone {
      XCTAssertFalse(app.buttons["Manage Libraries…"].exists, "The shortcut must not expose a second menu button")
    }
    openShelfMenu(phone ? "Libraries" : "Library options", in: app)
    let manage = button("Manage Libraries…")
    XCTAssertTrue(manage.isHittable, manage.debugDescription)
    let recent = button("Libraries…")
    XCTAssertLessThan(button("Open MarginNote Database or Backup…").frame.midY, recent.frame.midY)
    XCTAssertLessThan(recent.frame.midY, manage.frame.midY)
    capture("Registered libraries")
    manage.tap()
    button("Set as Default").tap()
    XCTAssertTrue(app.staticTexts["DEFAULT"].exists && app.staticTexts["ACTIVE"].exists)
    capture("Manage Libraries")
    button("Rename Library").tap()
    let field = app.textFields["Library alias name"]
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText(" project")
    if phone {
      XCTAssertGreaterThanOrEqual(button("Save").frame.minY, field.frame.maxY)
      capture("Compact library alias editing")
    }
    device.orientation = phone ? .landscapeLeft : .portrait
    let settled = NSPredicate { _, _ in
      let window = app.frame
      guard (window.width > window.height) == phone, field.exists else { return false }
      return abs(field.frame.width - 220) <= 1 && abs(field.frame.midX - window.midX + 122) <= 1
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: app)],
                                  timeout: 6), .completed)
    field.typeText("s")
    XCTAssertEqual(field.value as? String, "Archive projects")
    let save = button("Save")
    let cancel = button("Cancel")
    let status = app.staticTexts["DEFAULT"].firstMatch
    XCTAssertTrue(status.exists)
    XCTAssertEqual(save.frame.midY, field.frame.midY, accuracy: 1)
    XCTAssertEqual(save.frame.minX - field.frame.maxX, 6, accuracy: 1)
    XCTAssertEqual(cancel.frame.minX - save.frame.maxX, 6, accuracy: 1)
    XCTAssertLessThan(cancel.frame.maxX, status.frame.minX)
    XCTAssertEqual(status.frame.midY, field.frame.midY, accuracy: 1)
    XCTAssertTrue(save.isHittable && cancel.isHittable)
    let keyboard = app.keyboards.firstMatch
    if keyboard.exists && !keyboard.frame.isEmpty {
      XCTAssertFalse(keyboard.frame.intersects(save.frame))
      XCTAssertFalse(keyboard.frame.intersects(field.frame))
    }
    capture("Library alias editing")
    save.tap()
    XCTAssertTrue(app.staticTexts["Archive projects"].waitForExistence(timeout: 5))
    let original = app.staticTexts["(Archive)"].firstMatch
    XCTAssertTrue(original.exists)
    XCTAssertEqual(original.frame.midY, app.staticTexts["Archive projects"].firstMatch.frame.midY, accuracy: 1)
    capture("Library alias saved")
    device.orientation = phone ? .portrait : .landscapeLeft
    button("Rename Library").tap()
    field.typeText(" discard")
    button("Cancel").tap()
    XCTAssertTrue(app.staticTexts["Archive projects"].exists)
    button("Add Library…").tap()
    _ = button("Import library folder")
    capture("Add Library menu")
    button("New library").tap()
    app.alerts.buttons["Cancel"].firstMatch.tap()
    openShelfMenu(phone ? "Libraries" : "Library options", in: app)
    button("Libraries…").tap()
    _ = button("Archive projects")
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    openShelfMenu(phone ? "Libraries" : "Library options", in: app)
    button("Switch to Default Library").tap()
    _ = button("Try a sample PDF")
    func openManager() {
      if phone {
        openShelfMenu("Libraries", in: app)
        button("Manage Libraries…").tap()
      } else {
        button("shelf.manageLibraries").tap()
      }
    }
    openManager()
    button("Use Last Opened").tap()
    XCTAssertFalse(app.staticTexts["DEFAULT"].exists)
    button("Done").tap()
    openManager()
    XCTAssertFalse(app.staticTexts["DEFAULT"].exists)
    button("Open Library").tap()
    _ = button("book-Field notes")
  }

  func testMoveWithoutDestinationExplainsWhereToAddOne() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    XCTAssertTrue(app.buttons["book-Field notes"].waitForExistence(timeout: 10))
    openShelfMenu("Actions for Field notes", in: app)
    app.buttons["Move to Library…"].firstMatch.tap()
    let hint = app.staticTexts["Add another library in Manage Libraries to move documents."].firstMatch
    XCTAssertTrue(hint.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(hint.frame))
    let move = app.buttons["Move"].firstMatch
    XCTAssertTrue(move.exists && !move.isEnabled)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Move without destination"
    shot.lifetime = .keepAlways
    add(shot)
    app.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(app.buttons["book-Field notes"].waitForExistence(timeout: 5))
  }

  func testMoveDestinationSurvivesConflictScrollingAndRotation() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleLibraryMove", "-manyMoveLibraries"]
    app.launch()
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func visible(_ name: String) -> XCUIElement {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), name)
      XCTAssertTrue(app.frame.insetBy(dx: -1, dy: -1).contains(button.frame), name)
      XCTAssertTrue(button.isHittable, name)
      return button
    }
    _ = visible("book-Field notes")
    openShelfMenu("Actions for Field notes", in: app)
    visible("Move to Library…").tap()
    let archive = visible("Archive")
    let move = visible("Move")
    let cancel = visible("Cancel")
    XCTAssertFalse(move.isEnabled)
    XCTAssertFalse(app.buttons["Reading"].exists)
    XCTAssertEqual(archive.frame.width, min(460, app.frame.width - 16) - 48 - 20, accuracy: 1)
    XCTAssertGreaterThanOrEqual(archive.frame.height, 44)
    XCTAssertEqual(archive.frame.midX, app.frame.midX, accuracy: 1)
    XCTAssertLessThan(cancel.frame.maxX, move.frame.minX)
    archive.tap()
    XCTAssertTrue(archive.isSelected && move.isEnabled)
    move.tap()
    let conflict = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'already contains'")).firstMatch
    XCTAssertTrue(conflict.waitForExistence(timeout: 8))
    XCTAssertTrue(conflict.isHittable && archive.isSelected)
    capture("Move destination conflict")
    let last = app.buttons["Collection 8"].firstMatch
    for _ in 0..<4 {
      if last.isHittable { break }
      let start = app.buttons["Collection 2"].firstMatch
      if start.isHittable { start.swipeUp() }
      else { app.buttons["Collection 6"].firstMatch.swipeUp() }
    }
    visible("Collection 8").tap()
    XCTAssertFalse(conflict.exists)
    XCTAssertTrue(last.isSelected && move.isEnabled && cancel.isHittable)
    capture("Move destination selected")
    device.orientation = .landscapeLeft
    let settled = NSPredicate { _, _ in
      app.frame.width > app.frame.height && last.isHittable && last.isSelected && move.isHittable && cancel.isHittable
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: app)],
                                  timeout: 8), .completed)
    XCTAssertLessThanOrEqual(last.frame.maxY, move.frame.minY + 1)
    XCTAssertTrue(app.staticTexts["Move to Library"].firstMatch.isHittable)
    capture("Move destination rotated")
    cancel.tap()
    _ = visible("book-Field notes")
  }

  func testMoveToLibraryAndBack() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleLibraryMove"]
    app.launch()
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 12), name + app.debugDescription)
      XCTAssertTrue(app.frame.contains(item.frame), name)
      return item
    }
    func libraries() {
      openShelfMenu(app.buttons["Library options"].exists ? "Library options" : "Libraries", in: app)
      button("Libraries…").tap()
    }
    _ = button("book-Field notes")
    openShelfMenu("Actions for Field notes", in: app)
    button("Move to Library…").tap()
    XCTAssertFalse(button("Move").isEnabled)
    button("Cancel").tap()
    button("Select").tap()
    button("book-Field notes").tap()
    openShelfMenu("Move to…", in: app)
    button("Move to Library…").tap()
    button("Archive").tap()
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Move to Library"
    shot.lifetime = .keepAlways
    add(shot)
    button("Move").tap()
    XCTAssertTrue(button("Try a sample PDF").isHittable)
    libraries()
    button("Archive").tap()
    _ = button("book-Field notes")
    openShelfMenu("Actions for Field notes", in: app)
    button("Move to Library…").tap()
    button("Reading").tap()
    button("Move").tap()
    _ = button("Try a sample PDF")
    libraries()
    button("Reading").tap()
    button("book-Field notes").tap()
    chooseStudyMode("Map", in: app)
    _ = button("Travel notes")
  }
}

extension MobileTests {
  // Use the runner as a separate sharing app. A file URL passed to
  // XCUIApplication.open can launch the recipient without a file handoff.
  @MainActor private func sendFile(_ file: URL, to app: XCUIApplication) {
    let runner = XCUIApplication(bundleIdentifier: Bundle.main.bundleIdentifier!)
    runner.activate()
    let host = UIViewController()
    let window: UIWindow
    if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
      window = UIWindow(windowScene: scene)
    } else {
      window = UIWindow(frame: UIScreen.main.bounds)
    }
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
    share.popoverPresentationController?.sourceView = host.view
    share.popoverPresentationController?.sourceRect = CGRect(x: 40, y: 40, width: 40, height: 40)
    host.present(share, animated: false)
    let appName = NSPredicate(format: "label IN %@", ["MarginGraph", "Copy to MarginGraph", "Open in MarginGraph"])
    var destination = runner.cells.matching(appName).firstMatch
    // A populated device only exposes the visible part of the apps row.
    // Scroll that row, never the nearby suggestions or action buttons.
    let row = runner.scrollViews.containing(.cell, identifier: "shareCell").firstMatch
    let more = row.cells.matching(NSPredicate(format: "label IN %@", ["More", "More Apps"])).firstMatch
    _ = destination.waitForExistence(timeout: 2)
    for _ in 0..<8 {
      if destination.exists && destination.isHittable { break }
      guard row.exists else { break }
      if more.exists && more.isHittable {
        more.tap()
        // In the full Apps table the name belongs to a child label.
        // The offscreen label's frame is a placeholder. Target its row.
        destination = runner.tables.cells.containing(appName).firstMatch
        break
      }
      row.swipeLeft()
    }
    guard destination.waitForExistence(timeout: 5) else {
      return XCTFail("MarginGraph is missing from the system share sheet.")
    }
    if runner.tables.firstMatch.exists {
      let table = runner.tables.firstMatch
      // The runner and share extension have separate animation clocks.
      // A row may be hittable while the Apps list is still decelerating.
      var last = CGRect.null
      let settled = NSPredicate { _, _ in
        guard destination.exists else { return false }
        let frame = destination.frame
        defer { last = frame }
        return frame == last && destination.isHittable && table.frame.contains(frame)
      }
      for _ in 0..<6 {
        if destination.isHittable && table.frame.contains(destination.frame) { break }
        if destination.frame.midY > table.frame.midY { table.swipeUp() }
        else { table.swipeDown() }
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
      }
      let ready = XCTNSPredicateExpectation(predicate: settled, object: runner)
      guard XCTWaiter.wait(for: [ready], timeout: 6) == .completed else {
        return XCTFail("The MarginGraph row did not settle inside the Apps list.")
      }
    }
    guard destination.isHittable else { return XCTFail("MarginGraph is outside the visible apps list.") }
    destination.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
  }

  @MainActor func testOpenInFictionBook() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    let file = URL.temporaryDirectory.appending(path: UUID().uuidString + ".fb2")
    defer { try? FileManager.default.removeItem(at: file) }
    let original = Data("""
    <?xml version="1.0" encoding="utf-8"?>
    <FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">
    <description><title-info><book-title>Atlas &amp; Tide</book-title></title-info></description>
    <body><section><title><p>Departure</p></title><p>The voyage begins.</p></section>
    <section><title><p>Landfall</p></title><p>Harbour lights.</p></section></body>
    </FictionBook>
    """.utf8)
    try original.write(to: file)
    app.launch()
    XCTAssertTrue(app.buttons["book-Field notes"].waitForExistence(timeout: 15))
    sendFile(file, to: app)
    let tab = app.buttons["Document tab Atlas & Tide"]
    XCTAssertTrue(tab.waitForExistence(timeout: 30), app.debugDescription)
    let contents = app.buttons["Table of contents"].firstMatch
    XCTAssertTrue(contents.waitForExistence(timeout: 5))
    tapVisibleCenter(contents, in: app)
    let chapter = app.buttons["Landfall"].firstMatch
    XCTAssertTrue(chapter.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(chapter.frame))
    chapter.tap()
    XCTAssertTrue(app.otherElements["Harbour lights."].firstMatch.waitForExistence(timeout: 8))
    XCTAssertEqual(try Data(contentsOf: file), original)
    captureNotebookShelf("Shared FictionBook")
  }

  @MainActor func testOpenInMarkedPDF() throws {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let originalOrientation = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = originalOrientation.isValidInterfaceOrientation ? originalOrientation : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-dropIntoFolder"]
    // Give each run a fresh name, then share the exact same file twice.
    let name = "Inlet " + UUID().uuidString.prefix(4)
    let file = URL.temporaryDirectory.appending(path: name + ".pdf")
    defer { try? FileManager.default.removeItem(at: file) }
    let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 420, height: 590)).pdfData { page in
      page.beginPage()
      "Inlet".draw(at: CGPoint(x: 32, y: 65), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 32)])
    }
    let pdf = try XCTUnwrap(PDFDocument(data: data))
    let page = try XCTUnwrap(pdf.page(at: 0))
    let mark = PDFAnnotation(bounds: try XCTUnwrap(pdf.findString("Inlet").first).bounds(for: page),
                             forType: .highlight, withProperties: nil)
    mark.contents = "Tide table"
    mark.color = .yellow
    page.addAnnotation(mark)
    XCTAssertTrue(pdf.write(to: file))
    let original = try Data(contentsOf: file)
    let fixture = XCTAttachment(data: original, uniformTypeIdentifier: "com.adobe.pdf")
    fixture.name = "Inlet"
    fixture.lifetime = .keepAlways
    add(fixture)
    app.launch()
    XCTAssertTrue(app.buttons["folder-Reading"].waitForExistence(timeout: 15))
    app.buttons["folder-Reading"].tap()
    XCTAssertTrue(app.buttons["Import to Folder…"].waitForExistence(timeout: 6))
    sendFile(file, to: app)
    let alert = app.alerts.firstMatch
    XCTAssertTrue(alert.buttons["Turn into Cards"].waitForExistence(timeout: 15), app.debugDescription)
    XCTAssertTrue(app.frame.contains(alert.frame))
    let question = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    question.name = "Open In highlight offer"
    question.lifetime = .keepAlways
    add(question)
    alert.buttons["Turn into Cards"].tap()
    XCTAssertTrue(app.buttons["Document tab " + name].waitForExistence(timeout: 10), app.debugDescription)
    let card = app.scrollViews["Mind map canvas"].buttons.matching(
      NSPredicate(format: "label CONTAINS 'Tide table' OR label == 'Inlet'")).firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
    let study = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    study.name = "Open In study"
    study.lifetime = .keepAlways
    add(study)
    card.tap()
    openSelectedEditor(app)
    let title = app.textViews["Title"]
    title.tap()
    title.typeText("draft")
    let draft = title.value as? String
    XCTAssertTrue(draft?.contains("draft") == true)
    let chapter = "Harbour " + name.suffix(4)
    let text = URL.temporaryDirectory.appending(path: chapter + ".txt")
    defer { try? FileManager.default.removeItem(at: text) }
    try "Chapter 1\nA high tide.".write(to: text, atomically: true, encoding: .utf8)
    sendFile(text, to: app)
    XCTAssertEqual(title.value as? String, draft)
    app.navigationBars["Edit Card"].buttons["Cancel"].tap()
    XCTAssertTrue(app.buttons["Document tab " + chapter].waitForExistence(timeout: 15), app.debugDescription)
    sendFile(file, to: app)
    XCTAssertTrue(app.buttons["Document tab " + name].waitForExistence(timeout: 12), app.debugDescription)
    XCTAssertFalse(alert.exists)
    app.buttons["Back"].tap()
    XCTAssertTrue(app.buttons["book-" + name].waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertEqual(app.buttons.matching(identifier: "book-" + name).count, 1)
    XCTAssertFalse(app.buttons["book-Field notes"].exists)
    XCTAssertEqual(try Data(contentsOf: file), original)
  }

  @MainActor func testOpenInPackageChoice() throws {
    try checkPackageChoice(directory: false)
  }

  @MainActor func testOpenInBackupDirectoryChoice() throws {
    try checkPackageChoice(directory: true)
  }

  @MainActor private func checkPackageChoice(directory: Bool) throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    XCTAssertTrue(app.buttons["book-Field notes"].waitForExistence(timeout: 15))
    let file = URL.temporaryDirectory.appending(path: directory ? "Incoming.marginbackupall" : "Incoming.marginpkg")
    defer { try? FileManager.default.removeItem(at: file) }
    if directory { try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true) }
    let payload = directory ? file.appending(path: "MarginNotes.sqlite") : file
    let original = Data("Invalid package. Cancel before reading.".utf8)
    try original.write(to: payload)
    sendFile(file, to: app)
    let choice = app.alerts["Import MarginNote 3"]
    XCTAssertTrue(choice.waitForExistence(timeout: 10), app.debugDescription)
    for name in ["Current Library", "New Library", "Cancel"] {
      XCTAssertTrue(app.frame.contains(choice.buttons[name].frame))
    }
    choice.buttons["Cancel"].tap()
    XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["book-Field notes"].isHittable)
    XCTAssertEqual(try Data(contentsOf: payload), original)
  }

  @MainActor func testExternalNotebookLinks() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleDeepLinks"]
    let topic = URL(string: "margin-graph://topic/11111111-1111-4111-8111-111111111111")!
    let card = URL(string: "margin-graph://note/22222222-2222-4222-8222-222222222222")!
    let alias = URL(string: "margin-graph://note/33333333-3333-4333-8333-333333333333")!
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 10), name + app.debugDescription)
      return item
    }
    func deliver(_ url: URL) {
      // Send from the separate runner so iOS actually dispatches the scheme.
      // SpringBoard denies requests from a background test runner.
      XCUIApplication(bundleIdentifier: Bundle.main.bundleIdentifier!).activate()
      UIApplication.shared.open(url, options: [:], completionHandler: nil)
      let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      let prompt = system.alerts.firstMatch
      if prompt.waitForExistence(timeout: 3), prompt.debugDescription.contains("MarginGraph") { prompt.buttons["Open"].tap() }
    }
    app.launch()
    _ = button("book-Field notes")
    deliver(card)
    XCTAssertTrue(button("Linked passage").isSelected)
    let passage = button("Linked passage")
    XCTAssertTrue(passage.isHittable)
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    XCTAssertTrue(canvas.frame.insetBy(dx: -1, dy: -1).contains(passage.frame),
                  "Linked card \(passage.frame) outside map \(canvas.frame)")
    XCTAssertTrue(button("Main map").isHittable)
    XCTAssertFalse(app.navigationBars["Edit Card"].exists)
    checkLinkedCardActions(in: app, capture: "External link actions")
    if !app.buttons["Document Options"].exists { notebookSetting("Show document", in: app) }
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 6))
    button("Edit selected card").tap()
    let title = app.textViews["Title"]
    title.tap()
    title.typeText(" draft")
    let draft = title.value as? String
    XCTAssertTrue(draft?.contains("draft") == true)
    deliver(topic)
    XCTAssertEqual(title.value as? String, draft)
    app.navigationBars["Edit Card"].buttons["Cancel"].tap()
    _ = button("Child Map Sources")
    button("Child Map Sources").tap()
    _ = button("Expand")
    XCTAssertFalse(app.buttons["Linked passage"].exists)
    deliver(alias)
    XCTAssertTrue(button("Linked passage").isSelected)
    checkLinkedCardActions(in: app, capture: "Alias link actions")
    openNotebookActions(app)
    let copy = button("Copy Deep Link")
    tapNotebookRow(copy, in: app)
    // Copy leaves the settings panel open. Dismiss it at the toolbar before fitting.
    if copy.exists { tapVisibleCenter(button("Notebook Settings"), in: app) }
    tapVisibleCenter(button("Fit map"), in: app)
    button("Collapse").tap()
    XCTAssertFalse(app.buttons["Linked passage"].exists)
    deliver(alias)
    XCTAssertTrue(button("Linked passage").isSelected)
    deliver(URL(string: "margin-graph://note/44444444-4444-4444-8444-444444444444")!)
    XCTAssertTrue(app.staticTexts["This linked card is unavailable in the current library. Switch libraries or import the notebook."].waitForExistence(timeout: 8))
    button("OK").tap()
  }
}

extension MobileTests {
  func testPackagedEPUBPassage() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-samplePackagedEPUB"]
    app.launch()
    openStudy(app)
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Archive notebook'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 15))
    notebook.tap()
    chooseStudyMode("Outline", in: app)
    let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Linked card'")).firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 8))
    card.tap()
    openSelectedEditor(app)
    tapCardEditorButton("Save and read page 4", in: app)
    XCTAssertTrue(pdfTab(at: "4 / 4", in: app).waitForExistence(timeout: 8))
    captureNotebookShelf("Recovered EPUB passage")
  }

  func testPackagedEPUBReader() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-samplePackagedEPUB"]
    app.launch()
    let folder = app.buttons["folder-Notebook"]
    XCTAssertTrue(folder.waitForExistence(timeout: 20))
    folder.tap()
    let book = app.buttons["book-Field notes"]
    XCTAssertTrue(book.waitForExistence(timeout: 5))
    book.tap()
    let options = app.buttons["Document Options"].firstMatch
    if !options.exists { chooseStudyMode("Read", in: app) }
    XCTAssertTrue(options.waitForExistence(timeout: 5))
    options.tap()
    let appearance = app.buttons["Reading Appearance…"].firstMatch
    XCTAssertTrue(appearance.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(appearance.frame))
    XCTAssertFalse(app.buttons["Replace PDF…"].exists)
    captureNotebookShelf("Packaged EPUB reader")
    app.buttons["More document actions"].firstMatch.tap()
    let back = app.buttons["Back to Document Options"].firstMatch
    XCTAssertTrue(back.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(back.frame))
    XCTAssertFalse(app.buttons["Replace PDF or restore version"].exists)
    back.tap()
    XCTAssertTrue(appearance.waitForExistence(timeout: 5))
    appearance.tap()
    XCTAssertTrue(app.buttons["Increase font size"].waitForExistence(timeout: 5))
  }

  func testCloudEPUBOpensWithoutReconnecting() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleCloudEPUB"]
    app.launch()
    let book = app.buttons["book-Field notes.epub"]
    XCTAssertTrue(book.waitForExistence(timeout: 15))
    book.tap()
    let ready = NSPredicate { _, _ in
      app.descendants(matching: .any)["document.reading"].firstMatch.exists ||
        (app.buttons["Document tab Field notes.epub"].firstMatch.value as? String)?.contains(" / ") == true
    }
    XCTAssertEqual(XCTWaiter.wait(for: [expectation(for: ready, evaluatedWith: app)], timeout: 25), .completed)
    revealDocumentControlsIfNeeded(app)
    let options = app.buttons["Document Options"].firstMatch
    XCTAssertTrue(options.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Locate source"].exists)
    captureNotebookShelf("Cloud EPUB reader")
    options.tap()
    let appearance = app.buttons["Reading Appearance…"].firstMatch
    XCTAssertTrue(appearance.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(appearance.frame))
  }

  func testNativeEPUBAppearance() {
    checkBookAppearance("-sampleEPUB", book: "Field notes", chapter: "Recall")
  }

  func testDropDocumentOnBookshelf() { checkDocumentDrop(inFolder: false) }
  func testDropDocumentIntoEmptyFolder() { checkDocumentDrop(inFolder: true) }

  private func checkDocumentDrop(inFolder: Bool) {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let previous = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleDrop"]
    if inFolder { app.launchArguments.append("-dropIntoFolder") }
    app.launch()
    XCTAssertTrue(app.buttons["book-Field notes"].waitForExistence(timeout: 15))
    if inFolder {
      app.buttons["folder-Reading"].tap()
      XCTAssertTrue(app.buttons["Import to Folder…"].waitForExistence(timeout: 6))
    }
    let source = app.descendants(matching: .any)["drop-source"].firstMatch
    XCTAssertTrue(source.waitForExistence(timeout: 6), app.debugDescription)
    let start = source.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let destination = app.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.48))
    start.press(forDuration: 1.0, thenDragTo: destination, withVelocity: .slow, thenHoldForDuration: 0.7)
    let book = app.buttons["book-Shoreline"]
    XCTAssertTrue(book.waitForExistence(timeout: 14), app.debugDescription)
    XCTAssertTrue(app.frame.contains(book.frame))
    XCTAssertTrue(source.waitForNonExistence(timeout: 6))
    XCTAssertEqual(app.buttons["book-Field notes"].exists, !inFolder)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = inFolder ? "Dropped into Reading" : "Dropped document"
    shot.lifetime = .keepAlways
    add(shot)
    book.tap()
    revealDocumentControlsIfNeeded(app)
    XCTAssertTrue(app.buttons["Document tab Shoreline"].waitForExistence(timeout: 10), app.debugDescription)
    app.buttons["Back"].tap()
    XCTAssertTrue(book.waitForExistence(timeout: 5))
    device.orientation = pad ? .portrait : .landscapeLeft
    XCTAssertTrue(book.waitForExistence(timeout: 5))
    XCTAssertTrue(book.isHittable)
  }

  func testOpenDocumentsKeepsBatchFolder() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-dropIntoFolder", "-sampleOpenDocuments"]
    app.launch()
    let book = app.buttons["book-Field notes"]
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    app.buttons["folder-Reading"].tap()
    XCTAssertTrue(app.buttons["Import to Folder…"].waitForExistence(timeout: 5))
    app.typeKey(.command, modifierFlags: [])
    app.typeKey("o", modifierFlags: .command)
    XCTAssertTrue(app.buttons["Document tab Numbered field notes"].waitForExistence(timeout: 15))
    app.buttons["Back"].firstMatch.tap()
    XCTAssertTrue(app.buttons["book-Numbered field notes"].waitForExistence(timeout: 8))
    XCTAssertFalse(book.exists, "Reopening the original must not move it or redirect the rest of the batch")
  }

  func testLibraryFileShortcuts() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleLibraryMove", "-sampleMarginNote"]
    app.launch()
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func checkManager(_ name: String) {
      app.typeKey("l", modifierFlags: [.command, .shift])
      let title = app.staticTexts["Manage Libraries"].firstMatch
      XCTAssertTrue(title.waitForExistence(timeout: 5))
      XCTAssertTrue(app.staticTexts["Archive"].exists && app.staticTexts["Reading"].exists)
      for label in ["Add Library…", "Done"] {
        let button = app.buttons[label].firstMatch
        XCTAssertTrue(app.frame.contains(button.frame))
        XCTAssertTrue(button.isHittable)
      }
      capture(name)
      app.buttons["Done"].firstMatch.tap()
      XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    }
    func cancelOpen() {
      app.typeKey("o", modifierFlags: .command)
      let cancel = app.buttons["Cancel"].firstMatch
      XCTAssertTrue(cancel.waitForExistence(timeout: 10))
      XCTAssertFalse(app.alerts["Import MarginNote 3"].exists)
      cancel.tap()
      XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
    }
    let book = app.buttons["book-Field notes"]
    XCTAssertTrue(book.waitForExistence(timeout: 12))
    app.typeKey(.command, modifierFlags: [])
    checkManager("Library manager from shelf")
    cancelOpen()
    XCTAssertTrue(book.isHittable)
    book.tap()
    revealDocumentControlsIfNeeded(app)
    let document = app.buttons["Document Options"].firstMatch
    XCTAssertTrue(document.waitForExistence(timeout: 8))
    notebookDocumentAction("Next page", in: app)
    let second = pdfTab(at: "2 / 2", in: app)
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    checkManager("Library manager from reader")
    cancelOpen()
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    let destination = app.alerts["Import MarginNote 3"]
    app.typeKey("o", modifierFlags: [.command, .shift])
    XCTAssertTrue(destination.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(destination.frame))
    XCTAssertTrue(destination.buttons["New Library"].isHittable)
    capture("Backup destination from reader")
    destination.buttons["Cancel"].tap()
    XCTAssertTrue(second.waitForExistence(timeout: 5))
    app.typeKey("o", modifierFlags: [.command, .shift])
    XCTAssertTrue(destination.waitForExistence(timeout: 5))
    destination.buttons["Current Library"].tap()
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 12))
    chooseStudyMode("Outline", in: app)
    XCTAssertTrue(app.descendants(matching: .any).matching(
      NSPredicate(format: "label CONTAINS 'Archive card'")).firstMatch.waitForExistence(timeout: 6))
  }

  func testShelfPresentsBookPicker() {
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    XCTAssertTrue(app.buttons["book-Field notes"].waitForExistence(timeout: 15))
    let wideImport = app.buttons["Import"].firstMatch
    if wideImport.exists && wideImport.isHittable {
      wideImport.tap()
    } else {
      app.buttons["Add"].tap()
      app.buttons["Import PDF, ebook or media"].tap()
    }
    let cancel = app.buttons["Cancel"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 10), app.debugDescription)
    cancel.tap()
    XCTAssertTrue(app.buttons["book-Field notes"].isHittable)
  }

  func testWordAppearance() throws {
    let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Tide survey", withExtension: "docx"))
    checkBookAppearance("-sampleWord", book: "Tide survey", chapter: "Soundings",
                        environment: ["MG_TEST_DOCX": try Data(contentsOf: source).base64EncodedString()])
  }

  func testWebPageAppearance() {
    checkBookAppearance("-sampleWebPage", book: "Coastal atlas", chapter: "Coastal atlas")
  }

  func testRichTextAppearance() {
    checkBookAppearance("-sampleRichText", book: "Expedition log", chapter: "Expedition log")
  }

  func testFictionBookAppearance() {
    checkBookAppearance("-sampleFictionBook", book: "Atlas & Tide", chapter: "Landfall")
  }

  func testMarkdownAppearance() {
    checkBookAppearance("-sampleMarkdown", book: "Field journal", chapter: "Recall")
  }

  func testPlainTextAppearance() {
    checkBookAppearance("-sampleTextBook", book: "Study journal", chapter: "Chapter II")
  }

  private func checkBookAppearance(_ fixture: String, book: String, chapter: String, environment: [String: String] = [:]) {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", fixture]
    app.launchEnvironment.merge(environment) { _, new in new }
    app.launch()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 20), label + app.debugDescription)
      button.tap()
    }
    tap("book-" + book)
    if !app.buttons["Document Options"].exists { chooseStudyMode("Read", in: app) }
    if fixture == "-sampleWord" {
      let attachment = XCTAttachment(screenshot: app.screenshot())
      attachment.name = "Imported Word document"
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    tap("Document Options")
    let appearance = app.buttons["Reading Appearance…"]
    XCTAssertTrue(appearance.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(appearance.frame))
    if fixture == "-sampleEPUB" {
      XCTAssertFalse(app.buttons["Replace PDF…"].exists)
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "Book document options"
      shot.lifetime = .keepAlways
      add(shot)
    }
    appearance.tap()
    tap("Reset")
    tap("Increase font size")
    XCTAssertTrue(app.staticTexts["16 pt"].exists)
    tap("2.00x")
    tap("Apply")
    XCTAssertTrue(app.descendants(matching: .any)["pdf.appearance"].firstMatch.waitForNonExistence(timeout: 30), app.debugDescription)
    tap("Reading Appearance")
    XCTAssertTrue(app.buttons["2.00x"].isSelected)
    XCTAssertTrue(app.staticTexts["16 pt"].exists)
    tap("Cancel")
    XCTAssertTrue(app.descendants(matching: .any)["pdf.appearance"].firstMatch.waitForNonExistence(timeout: 5))
    // On compact screens an offscreen annotation can have the same AX
    // frame as Contents. Tap the visible utility and verify chapter access.
    let contents = app.buttons["Table of contents"].firstMatch
    XCTAssertTrue(contents.waitForExistence(timeout: 5))
    let strip = app.scrollViews["PDF annotation tools"].firstMatch
    XCTAssertLessThanOrEqual(strip.frame.maxX, contents.frame.minX)
    tapVisibleCenter(contents, in: app)
    tap(chapter)
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = book + " chapter"
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

extension MobileTests {
  func testComicReader() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleComic"]
    app.launch()
    let book = app.buttons["book-Light & Shadow"]
    XCTAssertTrue(book.waitForExistence(timeout: 20))
    book.tap()
    if !app.buttons["Document Options"].exists { chooseStudyMode("Read", in: app) }
    notebookDocumentAction("Next page", in: app)
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5))
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = "Nightfall comic page"
    attachment.lifetime = .keepAlways
    add(attachment)
    openDocumentActions(app)
    let share = app.buttons["Share original CBZ"]
    XCTAssertTrue(share.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(share.frame))
    XCTAssertFalse(app.buttons["Reading Appearance"].exists)
  }
}


private func assertMapCardCentered(_ title: String, in app: XCUIApplication, dock: XCUIElement? = nil) {
  let card = app.buttons[title].firstMatch
  let canvas = app.scrollViews["Mind map canvas"].firstMatch
  XCTAssertTrue(canvas.waitForExistence(timeout: 5))
  XCTAssertEqual(card.frame.midX, canvas.frame.midX, accuracy: 4)
  // The dock is a separate accessibility element inside the selected card.
  let surface = dock.map { card.frame.union($0.frame) } ?? card.frame
  XCTAssertTrue(canvas.frame.insetBy(dx: -1, dy: -1).contains(surface))
  XCTAssertEqual(surface.midY, canvas.frame.midY, accuracy: 8)
}

// A pane swap changes the window coordinates of controls hosted in scroll
// views. Exercise their visible touch targets without an AX scroll-to-visible.
private func tapVisibleCenter(_ item: XCUIElement, in app: XCUIApplication) {
  let frame = item.frame
  XCTAssertTrue(app.frame.contains(frame), item.debugDescription)
  app.coordinate(withNormalizedOffset: .zero).withOffset(
    CGVector(dx: frame.midX - app.frame.minX, dy: frame.midY - app.frame.minY)).tap()
}

private func openMapLayoutMenu(in app: XCUIApplication) -> XCUIElement {
  let trigger = app.buttons["Mind maps"].firstMatch
  XCTAssertTrue(trigger.waitForExistence(timeout: 6))
  tapVisibleCenter(trigger, in: app)
  let choices = app.descendants(matching: .any)["Map layer choices"].firstMatch
  XCTAssertTrue(choices.waitForExistence(timeout: 5))
  XCTAssertTrue(app.frame.contains(choices.frame))
  return choices
}

private func setMapLayout(freeform: Bool, in app: XCUIApplication) {
  let menu = openMapLayoutMenu(in: app)
  let choice = menu.buttons[freeform ? "Use freeform layout" : "Use tree layout"]
  if choice.exists {
    choice.tap()
  } else {
    XCTAssertTrue(menu.buttons[freeform ? "Use tree layout" : "Use freeform layout"].exists)
    tapVisibleCenter(app.buttons["Mind maps"].firstMatch, in: app)
  }
  XCTAssertTrue(menu.waitForNonExistence(timeout: 4))
}

private func startMovingCards(in app: XCUIApplication) {
  let menu = openMapLayoutMenu(in: app)
  menu.buttons["Move cards"].tap()
  XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 4))
}

private func revealDocumentControlsIfNeeded(_ app: XCUIApplication) {
  let reading = app.descendants(matching: .any)["document.reading"].firstMatch
  if reading.exists {
    reading.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.55)).tap()
    XCTAssertTrue(app.buttons["Document Options"].firstMatch.waitForExistence(timeout: 5))
  }
}

private func openNotebookSettings(_ app: XCUIApplication) {
  revealDocumentControlsIfNeeded(app)
  let settings = app.buttons["Notebook Settings"].firstMatch
  let options = app.buttons["Document Options"].firstMatch
  let toolbarReady = NSPredicate { _, _ in settings.exists || options.exists }
  let ready = XCTNSPredicateExpectation(predicate: toolbarReady, object: nil)
  XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, app.debugDescription)
  if !settings.exists { options.tap() }
  XCTAssertTrue(settings.waitForExistence(timeout: 5))
  tapVisibleCenter(settings, in: app)
  XCTAssertTrue(app.buttons["More notebook actions"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
}

private func openNotebookActions(_ app: XCUIApplication) {
  openNotebookSettings(app)
  app.buttons["More notebook actions"].firstMatch.tap()
  XCTAssertTrue(app.buttons["New card"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
}

private func notebookSetting(_ label: String, in app: XCUIApplication) {
  openNotebookSettings(app)
  let item = app.buttons[label].firstMatch
  if !item.exists { app.buttons["More notebook actions"].firstMatch.tap() }
  XCTAssertTrue(item.waitForExistence(timeout: 5))
  tapNotebookRow(item, in: app)
}

private func tapNotebookRow(_ item: XCUIElement, in app: XCUIApplication) {
  let panel = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch
  XCTAssertTrue(app.frame.contains(panel.frame))
  // A short landscape panel exposes offscreen rows in the accessibility
  // tree. Scroll inside the menu before tapping the actual row center.
  for _ in 0..<4 {
    let bounds = panel.frame, row = item.frame
    if bounds.contains(row) { break }
    let start = panel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: row.midY > bounds.midY ? 0.75 : 0.25))
    let distance = min(bounds.height / 2, max(-bounds.height / 2, row.midY - bounds.midY))
    start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -distance)),
                withVelocity: .slow, thenHoldForDuration: 0.3)
  }
  XCTAssertTrue(panel.frame.contains(item.frame))
  tapVisibleCenter(item, in: app)
}

private func chooseStudyMode(_ mode: String, in app: XCUIApplication) {
  revealDocumentControlsIfNeeded(app)
  if mode == "Read" {
    notebookSetting("Document Only (1-View)", in: app)
    revealDocumentControlsIfNeeded(app)
    XCTAssertTrue(app.buttons["Switch to Split View"].waitForExistence(timeout: 5), app.debugDescription)
    return
  }
  let outline = app.buttons["Toggle Outline"].firstMatch
  let restore = app.buttons["Switch to Split View"].firstMatch
  // The import sheet can still be dismissing when the merge finishes.
  // Wait for the reader to choose its layout before looking for Split View toggle.
  let pane = app.buttons.matching(NSPredicate(format: "label IN %@", ["Toggle Outline", "Switch to Split View"])).firstMatch
  XCTAssertTrue(pane.waitForExistence(timeout: 10), app.debugDescription)
  if restore.exists { tapVisibleCenter(restore, in: app) }
  XCTAssertTrue(outline.waitForExistence(timeout: 5), app.debugDescription)
  if mode == "Outline" && !app.textFields["Search cards and tags"].exists {
    if app.frame.width >= 902 && app.buttons["Document Options"].exists {
      notebookSetting("Outline", in: app)
    } else {
      tapVisibleCenter(outline, in: app)
    }
    XCTAssertTrue(app.textFields["Search cards and tags"].waitForExistence(timeout: 5))
  } else if mode == "Map" && outline.isSelected { tapVisibleCenter(outline, in: app) }
  XCTAssertEqual(outline.isSelected, mode == "Outline")
}

private func openDocumentActions(_ app: XCUIApplication) {
  revealDocumentControlsIfNeeded(app)
  let options = app.buttons["Document Options"].firstMatch
  if options.exists {
    tapVisibleCenter(options, in: app)
    let actions = app.buttons["More document actions"].firstMatch
    XCTAssertTrue(actions.waitForExistence(timeout: 5), app.debugDescription)
    tapNotebookRow(actions, in: app)
  } else {
    notebookSetting("Document actions", in: app)
  }
}

private func tapSelectionAction(_ label: String, in app: XCUIApplication, toolbar: String = "PDF selection actions") {
  let bar = app.scrollViews[toolbar].firstMatch
  XCTAssertTrue(bar.waitForExistence(timeout: 5), app.debugDescription)
  let button = bar.buttons["pdf-selection-" + label].firstMatch
  for _ in 0..<5 {
    if button.exists && bar.frame.contains(button.frame) && button.isHittable { break }
    bar.swipeLeft()
  }
  XCTAssertTrue(button.isHittable, app.debugDescription)
  button.tap()
}

private func pdfTab(at page: String, in app: XCUIApplication) -> XCUIElement {
  app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Document tab ' AND value == %@", page)).firstMatch
}

private func notebookDocumentAction(_ label: String, in app: XCUIApplication) {
  if label.hasPrefix("Undo ") || label.hasPrefix("Redo ") {
    let button = app.buttons[String(label.prefix(4))].firstMatch
    let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND value == %@", label), object: button)
    XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, app.debugDescription)
    tapVisibleCenter(button, in: app)
  } else {
    openDocumentActions(app)
    // The PDF toolbar underneath can expose an action with the same label.
    let panel = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch
    let action = panel.buttons[label].firstMatch
    XCTAssertTrue(action.waitForExistence(timeout: 5), label + app.debugDescription)
    action.tap()
  }
}

extension MobileTests {
  func testPrintedPageNumberToolbarAndUndo() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let oldOrientation = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = oldOrientation.isValidInterfaceOrientation ? oldOrientation : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-samplePageNumbers"]
    app.launch()
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), name + app.debugDescription)
      return item
    }
    func capture(_ name: String) {
      let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      image.name = name
      image.lifetime = .keepAlways
      add(image)
    }
    button("book-Numbered field notes").tap()
    revealDocumentControlsIfNeeded(app)
    button("Document Options").tap()
    button("Single Page").tap()
    capture("Printed footer visible")
    notebookDocumentAction("Hide Page Numbers", in: app)
    let toolbar = app.descendants(matching: .any)["document.toolbar"].firstMatch
    let show = toolbar.buttons["Show Page Numbers"].firstMatch
    XCTAssertTrue(show.waitForExistence(timeout: 5))
    XCTAssertTrue(show.isSelected)
    capture("Printed footer hidden")
    notebookDocumentAction("Undo Remove Page Numbers from Notes", in: app)
    notebookDocumentAction("Redo Remove Page Numbers from Notes", in: app)
    tapVisibleCenter(show, in: app)
    let hide = toolbar.buttons["Hide Page Numbers"].firstMatch
    XCTAssertTrue(hide.waitForExistence(timeout: 5))
    XCTAssertFalse(hide.isSelected)
    capture("Printed footer restored")
  }

  func testLastViewModeAcrossDocumentAndStudy() {
    continueAfterFailure = false
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    XCUIDevice.shared.orientation = tablet ? .landscapeLeft : .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    let book = app.buttons["book-Field notes"]
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes,'")).firstMatch
    let reading = app.descendants(matching: .any)["document.reading"].firstMatch
    let options = app.buttons["Document Options"].firstMatch
    let settings = app.buttons["Notebook Settings"].firstMatch
    func back() {
      revealDocumentControlsIfNeeded(app)
      let button = app.buttons["Back"].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 5))
      button.tap()
      XCTAssertTrue(app.buttons["library-Study"].waitForExistence(timeout: 6))
    }
    XCTAssertTrue(book.waitForExistence(timeout: 10))
    book.tap()
    notebookSetting("Document Only (1-View)", in: app)
    // A phone already starts in Document Only. Reselecting the active
    // mode leaves its toolbar visible until the reader is reopened.
    back()
    openStudy(app)
    let empty = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Companion notebook,'")).firstMatch
    XCTAssertTrue(empty.waitForExistence(timeout: 6))
    empty.tap()
    XCTAssertTrue(settings.waitForExistence(timeout: 6))
    XCTAssertFalse(options.exists)
    back()
    notebook.tap()
    XCTAssertTrue(reading.waitForExistence(timeout: 6))
    XCTAssertFalse(options.exists || settings.exists)
    captureNotebookShelf("Study reopened Document Only")
    revealDocumentControlsIfNeeded(app)
    tapVisibleCenter(options, in: app)
    tapNotebookRow(app.buttons["MindMap Only"].firstMatch, in: app)
    XCTAssertTrue(settings.waitForExistence(timeout: 5))
    back()
    app.buttons["library-Document"].tap()
    book.tap()
    XCTAssertTrue(settings.waitForExistence(timeout: 6))
    XCTAssertFalse(options.exists || reading.exists)
    captureNotebookShelf("Document reopened MindMap Only")
    openNotebookSettings(app)
    XCTAssertTrue(app.buttons["MindMap Only"].firstMatch.isSelected)
    tapNotebookRow(app.buttons["Split View (2-View)"].firstMatch, in: app)
    XCTAssertTrue(options.waitForExistence(timeout: 5))
    back()
    openStudy(app)
    notebook.tap()
    XCTAssertTrue(options.waitForExistence(timeout: 6))
    XCTAssertTrue(settings.exists)
    captureNotebookShelf("Study reopened Split View")
    notebookSetting("Three View (3-View)", in: app)
    back()
    app.buttons["library-Document"].tap()
    book.tap()
    XCTAssertTrue(settings.waitForExistence(timeout: 6))
    if tablet { XCTAssertTrue(app.textFields["Search notes or #tag"].waitForExistence(timeout: 5)) }
    captureNotebookShelf("Document reopened Three View")
    openNotebookSettings(app)
    XCTAssertTrue(app.buttons["Three View (3-View)"].firstMatch.isSelected)
  }

  func testDocumentOnlyControlsAndViewMode() throws {
    continueAfterFailure = false
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    XCUIDevice.shared.orientation = tablet ? .landscapeLeft : .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    let tab = app.buttons["Document tab Field notes"].firstMatch
    let options = app.buttons["Document Options"].firstMatch
    let settings = app.buttons["Notebook Settings"].firstMatch
    let reading = app.descendants(matching: .any)["document.reading"].firstMatch
    func tapPage() {
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.55)).tap()
    }
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    if tablet { notebookSetting("Document Only (1-View)", in: app) }
    XCTAssertTrue(reading.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertFalse(tab.exists || options.exists || settings.exists)
    XCTAssertEqual(reading.frame.minY, app.frame.minY, accuracy: 1)
    XCTAssertEqual(reading.frame.maxY, app.frame.maxY, accuracy: 1)
    capture("Document Only")
    if !tablet {
      // The pane can fill the screen while PDFKit still insets the paper.
      // This two-page fixture has white margins at both portrait edges.
      let screen = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage)
      for y in [20, screen.height - 30] {
        let patch = try XCTUnwrap(screen.cropping(to: CGRect(x: screen.width / 5, y: y, width: 10, height: 10)))
        var gray: UInt8 = 0
        try withUnsafeMutablePointer(to: &gray) { pixel in
          let context = try XCTUnwrap(CGContext(data: pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
          context.draw(patch, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        XCTAssertGreaterThan(gray, 248, "Expected white PDF paper at y=\(y)")
      }
    }
    reading.swipeUp()
    XCTAssertTrue(reading.exists)
    func pdfScrollFrame() -> CGRect {
      app.scrollViews.allElementsBoundByIndex
        .map(\.frame)
        .max(by: { $0.height < $1.height }) ?? .zero
    }
    let hiddenScrollFrame = pdfScrollFrame()
    tapPage()
    XCTAssertTrue(options.waitForExistence(timeout: 5))
    XCTAssertTrue(tab.exists)
    XCTAssertEqual(tab.frame.height, 32, accuracy: 0.5)
    if tablet { XCTAssertEqual(options.frame.minY, app.frame.minY + 12, accuracy: 1) }
    // Overlaid controls in Document Only must not push down or resize the PDF scroll surface.
    let revealedPane = app.otherElements["document.pane"].firstMatch
    XCTAssertEqual(revealedPane.frame.minY, app.frame.minY, accuracy: 1)
    XCTAssertEqual(revealedPane.frame.maxY, app.frame.maxY, accuracy: 1)
    let revealedScrollFrame = pdfScrollFrame()
    XCTAssertEqual(revealedScrollFrame.minY, hiddenScrollFrame.minY, accuracy: 1)
    XCTAssertEqual(revealedScrollFrame.height, hiddenScrollFrame.height, accuracy: 1)
    capture("Document Only Controls Overlay")
    let page = tab.value as? String
    tapPage()
    XCTAssertTrue(reading.waitForExistence(timeout: 5))
    XCTAssertFalse(tab.exists || options.exists)
    for choice in ["Split View (2-View)", "Three View (3-View)", "MindMap Only"] {
      XCTAssertTrue(reading.waitForExistence(timeout: 5))
      tapPage()
      XCTAssertTrue(options.waitForExistence(timeout: 5))
      XCTAssertEqual(tab.value as? String, page)
      XCTAssertTrue(app.frame.contains(options.frame))
      XCTAssertGreaterThanOrEqual(options.frame.height, 44)
      tapVisibleCenter(options, in: app)
      XCTAssertTrue(app.buttons["Continuous Scroll"].firstMatch.waitForExistence(timeout: 5))
      XCTAssertTrue(app.buttons["Document Only (1-View)"].firstMatch.isSelected)
      capture("View Mode before " + choice)
      tapNotebookRow(app.buttons[choice].firstMatch, in: app)
      XCTAssertTrue(settings.waitForExistence(timeout: 5))
      if choice == "Split View (2-View)" {
        XCTAssertTrue(options.exists && tab.exists)
      } else if choice == "MindMap Only" {
        XCTAssertFalse(tab.exists || options.exists)
      }
      if options.exists {
        tapVisibleCenter(options, in: app)
        let panel = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        let pane = app.otherElements["document.pane"].firstMatch
        XCTAssertTrue(pane.frame.insetBy(dx: -1, dy: -1).contains(panel.frame))
        XCTAssertFalse(panel.buttons["Document Only (1-View)"].isSelected)
        capture("Document menu in " + choice)
      } else {
        settings.tap()
      }
      XCTAssertTrue(app.buttons[choice].firstMatch.isSelected)
      tapNotebookRow(app.buttons["Document Only (1-View)"].firstMatch, in: app)
    }
    XCTAssertTrue(reading.waitForExistence(timeout: 5))
  }

  func testNotebookPaneToolbars() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = tablet ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    func button(_ name: String) -> XCUIElement {
      let item = app.buttons[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), name + app.debugDescription)
      return item
    }
    func checkRow(_ labels: [String]) {
      var previous: CGRect?
      for label in labels {
        let frame = button(label).frame
        XCTAssertTrue(app.frame.contains(frame), label)
        XCTAssertEqual(frame.height, 44, accuracy: 1, label)
        XCTAssertGreaterThanOrEqual(frame.width, 19.5, label)
        if let previous {
          XCTAssertEqual(previous.midY, frame.midY, accuracy: 1, label)
          XCTAssertLessThanOrEqual(previous.maxX, frame.minX + 0.5, label)
        }
        previous = frame
      }
    }
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    button("book-Field notes").tap()
    revealDocumentControlsIfNeeded(app)
    var docLabels = ["Hand / Drag", "Text Excerpt", "Capture area", "Lasso Excerpt", "Crop Excerpt", "Pen and marker", "Find", "Table of contents", "Bibliography",
                     "Add bookmark", "Open bookmarks", "Document Options"]
    let strip = app.scrollViews["PDF annotation tools"].firstMatch
    if strip.frame.insetBy(dx: -1, dy: -1).contains(button("Select Area").frame) {
      docLabels.insert(contentsOf: ["Highlighter", "Eraser", "Text Box", "Select Area"], at: 6)
    }
    checkRow(docLabels)
    capture("Reader toolbar")
    let document = app.descendants(matching: .any)["document.toolbar"].firstMatch.frame
    if tablet && document.width >= 665 {
      XCTAssertEqual(button("Hand / Drag").frame.midX - document.minX, 29, accuracy: 1)
      XCTAssertEqual(button("Pen and marker").frame.midX - button("Crop Excerpt").frame.midX, 54.5, accuracy: 1)
      XCTAssertEqual(button("Open bookmarks").frame.midX - button("Add bookmark").frame.midX, 24, accuracy: 1)
      XCTAssertEqual(document.maxX - button("Document Options").frame.midX, 30, accuracy: 1)
    }
    let tab = button("Document tab Field notes")
    XCTAssertGreaterThanOrEqual(tab.frame.minY, button("Find").frame.maxY - 1)
    let mapLabels = ["Back", "Undo", "Redo", "Toggle Outline", "Edit Card", "Share / Export",
                     "Export to Emacs Org", "Search MindMap", "Notebook Settings"]
    let docX = (button("Capture area").frame.midX + button("Document Options").frame.midX) / 2
    notebookDocumentAction("Next page", in: app)
    capture(tablet ? "Wide notebook" : "Compact document")
    let start = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: docX, dy: app.frame.height * 0.32))
    start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: app.frame.height * 0.39)), withVelocity: .slow, thenHoldForDuration: 0.3)
    capture("PDF page break")
    func checkMenu(_ labels: [String], in pane: CGRect, width: CGFloat) {
      let panel = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch
      XCTAssertTrue(panel.waitForExistence(timeout: 5))
      let bounds = panel.frame
      XCTAssertTrue(app.frame.contains(bounds))
      XCTAssertEqual(bounds.width, width, accuracy: 1)
      // Each 32-point action has two points of spacing. Budget the
      // section heading, separators and outer padding independently.
      let chrome: CGFloat = labels.contains("Continuous Scroll") ? 60 : 48
      XCTAssertLessThanOrEqual(bounds.height, CGFloat(labels.count) * 34 + chrome)
      XCTAssertGreaterThanOrEqual(bounds.minX, pane.minX)
      XCTAssertLessThanOrEqual(bounds.maxX, pane.maxX)
      var previous = bounds.minY
      for label in labels {
        let frame = button(label).frame
        XCTAssertTrue(bounds.insetBy(dx: -1, dy: -1).contains(frame), label)
        XCTAssertGreaterThanOrEqual(frame.minY, previous - 0.5, label)
        XCTAssertGreaterThanOrEqual(frame.height, 32 - 0.01, label)
        previous = frame.maxY
      }
    }
    button("Document Options").tap()
    let primary = ["Continuous Scroll", "Single Page", "Capture Image + OCR", "Export Annotated PDF…",
                   "Import PDF Highlights…", "Replace PDF…", "More document actions"]
    let modes = ["Document Only (1-View)", "Split View (2-View)", "Three View (3-View)", "MindMap Only"]
    checkMenu(modes + primary + (tablet ? [] : ["Notebook Settings"]), in: document, width: 218)
    XCTAssertTrue(button(tablet ? "Split View (2-View)" : "Document Only (1-View)").isSelected)
    capture("Document menu")
    button("More document actions").tap()
    let back = button("Back to Document Options")
    let submenu = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch
    XCTAssertEqual(submenu.frame.width, 234, accuracy: 1)
    XCTAssertTrue(app.frame.contains(submenu.frame))
    XCTAssertGreaterThanOrEqual(submenu.frame.minX, document.minX)
    XCTAssertLessThanOrEqual(submenu.frame.maxX, document.maxX)
    XCTAssertTrue(submenu.buttons["Hide Page Numbers"].exists)
    capture("Additional document actions")
    back.tap()
    button("Single Page").tap()
    button("Document Options").tap()
    XCTAssertTrue(button("Single Page").isSelected)
    XCTAssertFalse(button("Continuous Scroll").isSelected)
    button("Continuous Scroll").tap()
    if !tablet { button("Restore study pane").tap() }
    checkRow(mapLabels)
    let study = app.descendants(matching: .any)["study.toolbar"].firstMatch.frame
    XCTAssertEqual(button("Back").frame.midX - study.minX, 23, accuracy: 1)
    XCTAssertEqual(study.maxX - button("Notebook Settings").frame.midX, 23, accuracy: 1)
    XCTAssertEqual(button("Undo").frame.midX - button("Back").frame.midX, min(36, (study.width - 46) / 8), accuracy: 1)
    XCTAssertFalse(button("Undo").isEnabled)
    XCTAssertFalse(button("Redo").isEnabled)
    capture(tablet ? "Wide study" : "Compact study")
    button("Toggle Outline").tap()
    XCTAssertTrue(app.textFields[tablet ? "Search notes or #tag" : "Search cards and tags"].waitForExistence(timeout: 5))
    button("Toggle Outline").tap()
    button("Search MindMap").tap()
    XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout: 5))
    button("Search MindMap").tap()
    button("Notebook Settings").tap()
    checkMenu(["Document Only (1-View)", "Split View (2-View)", "Three View (3-View)",
               "MindMap Only", "Review Flashcards", "Quick Fleeting Capture", "More notebook actions"], in: study, width: 218)
    XCTAssertTrue(button(tablet ? "Split View (2-View)" : "MindMap Only").isSelected)
    capture("Study settings panel")
    let outside = app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.75))
    outside.tap()
    button("Share / Export").tap()
    checkMenu(["Export to Markdown…", "Export to OPML…", "Export to Anki (TSV)…",
               "Import MarginNote 3…", "More export options"], in: study, width: 218)
    capture("Study share panel")
    outside.tap()
    if !tablet {
      device.orientation = .landscapeLeft
      XCTAssertTrue(button("Document Options").isHittable)
      checkRow(mapLabels)
      capture("Expanded notebook")
      device.orientation = .portrait
      XCTAssertTrue(button("Notebook Settings").isHittable)
      XCTAssertFalse(app.buttons["Document Options"].exists)
    }
  }
}

extension MobileTests {
  func testOutlineFollowsMapSelection() throws {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = tablet ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleLongOutline"]
    app.launch()
    let book = app.buttons["book-Field notes"].firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 8))
    book.tap()
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: true, in: app)
    notebookSetting("Three View (3-View)", in: app)
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let toggle = app.buttons["Toggle Outline"].firstMatch
    let field = app.textFields["Search notes or #tag"].firstMatch
    func select(_ number: Int) throws -> XCUIElement {
      XCTAssertTrue(canvas.waitForExistence(timeout: 5))
      tapVisibleCenter(app.buttons["Fit map"].firstMatch, in: app)
      let title = "Observation \(number)"
      let card = canvas.buttons[title].firstMatch
      XCTAssertTrue(card.waitForExistence(timeout: 5))
      tapVisibleCenter(card, in: app)
      XCTAssertTrue(app.buttons["Edit selected card"].firstMatch.waitForExistence(timeout: 5))
      XCTAssertTrue(card.isSelected)
      if !tablet { tapVisibleCenter(toggle, in: app) }
      XCTAssertTrue(field.waitForExistence(timeout: 5))
      captureNotebookShelf("Outline follows \(number)")
      let row = try XCTUnwrap(app.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", title)).allElementsBoundByIndex
        .first { $0.isHittable && $0.frame.midX < field.frame.maxX && $0.isSelected })
      XCTAssertGreaterThanOrEqual(row.frame.minY, field.frame.maxY)
      XCTAssertLessThanOrEqual(row.frame.maxY, app.frame.maxY)
      return row
    }
    let row = try select(38)
    let rowY = row.frame.midY
    if !tablet { tapVisibleCenter(toggle, in: app) }
    XCTAssertTrue(canvas.waitForExistence(timeout: 5))
    let selected = canvas.buttons["Observation 38"].firstMatch
    let below = canvas.buttons["Observation 43"].firstMatch
    let gap = CGPoint(x: selected.frame.midX, y: (selected.frame.maxY + below.frame.minY) / 2)
    XCTAssertTrue(canvas.frame.contains(gap))
    app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: gap.x - app.frame.minX, dy: gap.y - app.frame.minY)).tap()
    XCTAssertTrue(app.buttons["Edit selected card"].firstMatch.waitForNonExistence(timeout: 3))
    XCTAssertFalse(selected.isSelected)
    if tablet {
      XCTAssertTrue(row.isHittable)
      XCTAssertFalse(row.isSelected)
      XCTAssertEqual(row.frame.midY, rowY, accuracy: 2)
    }
    _ = try select(8)
  }

  func testOutlineJumpToFoldedMapCard() throws {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = tablet ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapSearch"]
    app.launch()
    let book = app.buttons["book-Field notes"].firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 8))
    book.tap()
    chooseStudyMode("Map", in: app)
    setMapLayout(freeform: true, in: app)
    notebookSetting("Three View (3-View)", in: app)
    let toggle = app.buttons["Toggle Outline"].firstMatch
    let field = app.textFields["Search notes or #tag"].firstMatch
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let target = canvas.buttons["Practice"].firstMatch
    if !tablet { tapVisibleCenter(toggle, in: app) }
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText("#memory\n")
    func chooseResult() throws {
      let row = try XCTUnwrap(app.descendants(matching: .any)
        .matching(NSPredicate(format: "label == %@", "Practice")).allElementsBoundByIndex
        .first { $0.isHittable && $0.frame.midX < field.frame.maxX })
      tapVisibleCenter(row, in: app)
      XCTAssertTrue(canvas.waitForExistence(timeout: 5))
      XCTAssertTrue(target.waitForExistence(timeout: 5))
      XCTAssertTrue(target.isSelected && target.isHittable, target.debugDescription)
      XCTAssertEqual(target.frame.midX, canvas.frame.midX, accuracy: 4)
      XCTAssertTrue(canvas.frame.contains(CGPoint(x: target.frame.midX, y: target.frame.midY)))
    }
    XCTAssertFalse(target.exists)
    try chooseResult()
    if tablet { XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5)) }
    captureNotebookShelf("Outline jump to folded card")

    let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: 0.25))
    start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 90, dy: 0)),
                withVelocity: .slow, thenHoldForDuration: 0.4)
    XCTAssertGreaterThan(abs(target.frame.midX - canvas.frame.midX), 25)
    if !tablet { tapVisibleCenter(toggle, in: app) }
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "#memory")
    try chooseResult()
    let before = target.frame
    start.tap()
    XCTAssertFalse(target.isSelected)
    XCTAssertTrue(target.isHittable)
    XCTAssertEqual(target.frame.midX, before.midX, accuracy: 3)
    XCTAssertEqual(target.frame.minY, before.minY, accuracy: 3)
    if !tablet { tapVisibleCenter(toggle, in: app) }
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.tap()
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7) + "\n")
    XCTAssertTrue(app.buttons["Expand"].firstMatch.waitForExistence(timeout: 5))
    if !tablet { tapVisibleCenter(toggle, in: app) }
    XCTAssertTrue(canvas.waitForExistence(timeout: 5))
    XCTAssertFalse(target.exists)
    let parent = canvas.buttons["Recall plan"].firstMatch
    XCTAssertTrue(parent.isHittable)
    XCTAssertEqual(parent.frame.midX, canvas.frame.midX, accuracy: 4)
    XCTAssertEqual(parent.frame.midY, canvas.frame.midY, accuracy: 4)
    XCTAssertFalse(parent.isSelected)
    captureNotebookShelf("Outline return to folded parent")
  }

  func testOutlineBranchActions() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapSearch"]
    app.launch()
    func button(_ label: String) -> XCUIElement { app.buttons[label].firstMatch }
    func tap(_ label: String) {
      let action = button(label)
      XCTAssertTrue(action.waitForExistence(timeout: 6), label)
      XCTAssertTrue(action.isHittable && app.frame.contains(action.frame), "\(label) \(action.frame)")
      action.tap()
    }
    tap("book-Field notes")
    chooseStudyMode("Outline", in: app)
    let parent = button("Recall plan"), other = button("Other topic"), child = button("Practice")
    XCTAssertTrue(other.waitForExistence(timeout: 5))
    XCTAssertFalse(child.exists)
    other.press(forDuration: 1)
    XCTAssertTrue(button("Move Before Previous").waitForExistence(timeout: 5))
    for name in ["Indent under Previous", "Move Before Previous", "Copy Deep Link", "Delete"] {
      XCTAssertTrue(button(name).isHittable && app.frame.contains(button(name).frame), name)
    }
    captureNotebookShelf("Outline branch actions")
    tap("Indent under Previous")
    XCTAssertTrue(child.waitForExistence(timeout: 5))
    XCTAssertEqual(other.frame.minX - parent.frame.minX, 14, accuracy: 1)
    captureNotebookShelf("Indented Outline")
    tap("Undo")
    XCTAssertTrue(child.waitForNonExistence(timeout: 5))
    XCTAssertEqual(other.frame.minX, parent.frame.minX, accuracy: 1)
    tap("Redo")
    XCTAssertTrue(child.waitForExistence(timeout: 5))
    other.press(forDuration: 1)
    tap("Outdent")
    XCTAssertEqual(other.frame.minX, parent.frame.minX, accuracy: 1)
    other.press(forDuration: 1)
    tap("Move Before Previous")
    XCTAssertLessThan(other.frame.minY, parent.frame.minY)
    other.press(forDuration: 1)
    tap("Move to End")
    XCTAssertGreaterThan(other.frame.minY, child.frame.minY)
    other.press(forDuration: 1)
    tap("Delete")
    let confirmation = app.alerts.buttons["Delete card"].firstMatch
    XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
    confirmation.tap()
    XCTAssertTrue(other.waitForNonExistence(timeout: 5))
    tap("Undo")
    XCTAssertTrue(other.waitForExistence(timeout: 5))
  }

  func testOutlineFiltersFollowNotebookLayout() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = tablet ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapSearch"]
    app.launch()
    let book = app.buttons["book-Field notes"].firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 8))
    book.tap()
    chooseStudyMode("Outline", in: app)
    let field = app.textFields["Search cards and tags"].firstMatch
    let filter = app.buttons["Filter outline by color"].firstMatch
    let match = app.buttons["Practice"].firstMatch
    XCTAssertFalse(match.exists)
    field.tap()
    field.typeText("#memory\n")
    XCTAssertTrue(match.waitForExistence(timeout: 5))
    let parent = app.buttons["Recall plan"].firstMatch
    XCTAssertTrue(parent.exists)
    XCTAssertEqual(match.frame.minX - parent.frame.minX, 14, accuracy: 1,
                   "Child \(match.frame), parent \(parent.frame)")
    XCTAssertFalse(app.buttons["Other topic"].exists)
    func choose(_ name: String, capture: String? = nil) {
      XCTAssertTrue(filter.waitForExistence(timeout: 5))
      XCTAssertGreaterThanOrEqual(filter.frame.width, 44)
      tapVisibleCenter(filter, in: app)
      let target = app.buttons[name].firstMatch
      XCTAssertTrue(target.waitForExistence(timeout: 5))
      XCTAssertTrue(target.isHittable && app.frame.contains(target.frame))
      XCTAssertGreaterThanOrEqual(target.frame.height, 44)
      XCTAssertLessThanOrEqual(target.frame.maxX, filter.frame.maxX + 1)
      if let capture { captureNotebookShelf(capture) }
      tapVisibleCenter(target, in: app)
      XCTAssertTrue(target.waitForNonExistence(timeout: 5))
    }
    choose("Filter Yellow", capture: "Outline palette")
    XCTAssertTrue(match.waitForNonExistence(timeout: 5))
    choose("Filter Ochre")
    XCTAssertTrue(match.waitForExistence(timeout: 5))
    captureNotebookShelf("Filtered Outline")
    notebookSetting("Three View (3-View)", in: app)
    if !tablet { tapVisibleCenter(app.buttons["Toggle Outline"].firstMatch, in: app) }
    let sidebar = app.textFields["Search notes or #tag"].firstMatch
    XCTAssertTrue(sidebar.waitForExistence(timeout: 5))
    XCTAssertEqual(sidebar.value as? String, "#memory")
    XCTAssertEqual(filter.value as? String, "Ochre")
    choose("All Colors", capture: "Sidebar palette")
    XCTAssertEqual(filter.value as? String, "All Colors")
    sidebar.tap()
    sidebar.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7) + "\n")
    XCTAssertTrue(app.buttons["Expand"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(match.exists)
  }

  func testResizeReleasesTransientMenus() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let app = XCUIApplication()
    device.orientation = .landscapeLeft
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    let book = app.buttons["book-Field notes"]
    XCTAssertTrue(book.waitForExistence(timeout: 10))
    book.tap()
    let initiallySplit = app.buttons["Resize panes"].firstMatch
    XCTAssertTrue(initiallySplit.waitForExistence(timeout: 8), app.debugDescription)
    notebookSetting("Three View (3-View)", in: app)
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertTrue(app.textFields["Search notes or #tag"].waitForExistence(timeout: 6))
    }
    openNotebookSettings(app)
    let menu = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch
    XCTAssertTrue(app.frame.contains(menu.frame))
    device.orientation = .portrait
    XCTAssertTrue(menu.waitForNonExistence(timeout: 6), app.debugDescription)
    let settings = app.buttons["Notebook Settings"].firstMatch
    XCTAssertTrue(settings.waitForExistence(timeout: 6))
    XCTAssertTrue(settings.isHittable && app.frame.contains(settings.frame))
    captureNotebookShelf("Resized notebook")
    device.orientation = .landscapeLeft
    let document = app.buttons["Document Options"].firstMatch
    XCTAssertTrue(document.waitForExistence(timeout: 6))
    if UIDevice.current.userInterfaceIdiom == .pad {
      XCTAssertTrue(app.textFields["Search notes or #tag"].waitForExistence(timeout: 6))
    }
    XCTAssertTrue(document.isHittable && app.frame.contains(document.frame))
    captureNotebookShelf("Restored notebook")
  }

  func testThreeViewAdaptsAndRestoresOutline() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    let original = device.orientation
    device.orientation = tablet ? .landscapeLeft : .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    let book = app.buttons["book-Field notes"]
    XCTAssertTrue(book.waitForExistence(timeout: 10))
    book.tap()
    if tablet {
      XCTAssertTrue(app.buttons["Resize panes"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
    }
    notebookSetting("Three View (3-View)", in: app)
    let search = app.textFields["Search notes or #tag"]
    let settings = app.buttons["Notebook Settings"].firstMatch
    let outline = app.buttons["Toggle Outline"]
    let document = app.buttons["Document Options"].firstMatch
    func capture(_ title: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = title
      shot.lifetime = .keepAlways
      add(shot)
    }
    if tablet {
      XCTAssertTrue(search.waitForExistence(timeout: 5), app.debugDescription)
      XCTAssertLessThan(search.frame.maxX, app.buttons["Back"].firstMatch.frame.minX)
      XCTAssertLessThan(settings.frame.maxX, document.frame.minX)
      let grip = app.descendants(matching: .any)["Resize outline"].firstMatch
      let start = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
      let initial = grip.frame.midX
      start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 32, dy: 0)))
      XCTAssertGreaterThan(grip.frame.midX, initial + 15)
      grip.doubleTap()
      XCTAssertEqual(grip.frame.midX, initial, accuracy: 2)
      let filter = app.buttons["Filter outline by color"].firstMatch
      tapVisibleCenter(filter, in: app)
      let allColors = app.buttons["All Colors"].firstMatch
      XCTAssertTrue(allColors.waitForExistence(timeout: 5))
      XCTAssertTrue(app.frame.contains(allColors.frame))
      allColors.tap()
      notebookDocumentAction("Next page", in: app)
      let sidebarRow = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Active recall"))
        .allElementsBoundByIndex.first { $0.frame.midX < grip.frame.midX && $0.isHittable }
      XCTAssertNotNil(sidebarRow, app.debugDescription)
      if let sidebarRow { tapVisibleCenter(sidebarRow, in: app) }
      XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 5))
      capture("Three pane notebook")
      search.tap()
      search.typeText("recall\n")
      device.orientation = .portrait
      XCTAssertTrue(search.waitForNonExistence(timeout: 6))
      XCTAssertTrue(document.exists)
      tapVisibleCenter(outline, in: app)
      XCTAssertTrue(search.waitForExistence(timeout: 5))
      XCTAssertEqual(search.value as? String, "recall")
      device.orientation = .landscapeLeft
      XCTAssertTrue(search.waitForExistence(timeout: 6))
      XCTAssertEqual(search.value as? String, "recall")
      XCTAssertTrue(outline.isSelected)
      tapVisibleCenter(outline, in: app)
      XCTAssertTrue(search.waitForNonExistence(timeout: 5))
      XCTAssertTrue(document.exists)
    } else {
      XCTAssertTrue(settings.waitForExistence(timeout: 5))
      XCTAssertFalse(search.exists)
      tapVisibleCenter(outline, in: app)
      XCTAssertTrue(search.waitForExistence(timeout: 5))
      capture("Compact outline")
      tapVisibleCenter(outline, in: app)
      capture("Compact map")
      notebookSetting("Split View (2-View)", in: app)
      XCTAssertTrue(document.waitForExistence(timeout: 5))
      // A previous pane swap persists independently for stacked layouts.
      let divider = app.descendants(matching: .any)["Resize panes"].firstMatch
      XCTAssertTrue(divider.waitForExistence(timeout: 5))
      let upper = min(settings.frame.maxY, document.frame.maxY)
      let lower = max(settings.frame.minY, document.frame.minY)
      XCTAssertLessThan(upper, divider.frame.midY)
      XCTAssertGreaterThan(lower, divider.frame.midY)
    }
    notebookSetting("MindMap Only", in: app)
    XCTAssertTrue(document.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Search MindMap"].exists)
    notebookSetting("Document Only (1-View)", in: app)
    revealDocumentControlsIfNeeded(app)
    XCTAssertTrue(document.waitForExistence(timeout: 5))
    XCTAssertFalse(settings.exists)
  }
}

extension MobileTests {
  private func assertPDFHistoryRestoresBothScrolledPassages(
    extraArguments: [String] = [],
    capturePrefix: String = "History",
    scrollOriginFromPane: Bool = false,
    navigateToPageTwo: (_ app: XCUIApplication, _ pane: XCUIElement, _ first: XCUIElement) -> Void
  ) {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    device.orientation = .landscapeLeft
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-documentRight", "YES", "-notebookWidthFraction", "0.5"] + extraArguments
    app.launch()
    app.buttons["book-Field notes"].tap()
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func scroll(_ heading: XCUIElement, by delta: CGFloat, from dragSource: XCUIElement? = nil) -> CGFloat {
      XCTAssertTrue(heading.waitForExistence(timeout: 5))
      let y = heading.frame.midY
      let source = dragSource ?? heading
      let offset = dragSource == nil ? CGVector(dx: 0.5, dy: 0.5) : CGVector(dx: 0.5, dy: 0.55)
      let start = source.coordinate(withNormalizedOffset: offset)
      start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: delta)),
                  withVelocity: .slow, thenHoldForDuration: 0.4)
      let moved = heading.frame.midY
      XCTAssertGreaterThan(abs(moved - y), 15)
      return moved
    }
    let pane = app.otherElements["document.pane"].firstMatch
    XCTAssertTrue(pane.waitForExistence(timeout: 6))
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 6))
    let firstHeading = app.otherElements["Field notes"].firstMatch
    let firstLink = pane.links.firstMatch
    let first: XCUIElement
    if scrollOriginFromPane {
      // PDFKit may expose an internal link over the heading instead of the text element itself.
      let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        firstHeading.exists || firstLink.exists
      }, object: pane)
      XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed, app.debugDescription)
      first = firstHeading.exists ? firstHeading : firstLink
    } else {
      first = firstHeading
    }
    let second = app.otherElements["Active recall"].firstMatch
    let origin = scroll(first, by: -40, from: scrollOriginFromPane ? pane : nil)
    capture("\(capturePrefix) origin")
    navigateToPageTwo(app, pane, first)
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 6))
    let destination = scroll(second, by: 40)
    capture("\(capturePrefix) destination")
    for (action, number, heading, y) in [("Back", "1 / 2", first, origin), ("Forward", "2 / 2", second, destination)] {
      let label = action + " in page history"
      // PageNavigator also registers a hidden 0x0 keyboard-shortcut button with the same label.
      let matches = pane.buttons.matching(NSPredicate(format: "label == %@", label))
      var candidates: [XCUIElement] = []
      let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        candidates = matches.allElementsBoundByIndex.filter { !$0.frame.isEmpty && $0.isHittable }
        return !candidates.isEmpty
      }, object: pane)
      XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed,
                     "Expected visible \(label) button in document.pane.\n\(app.debugDescription)")
      XCTAssertEqual(candidates.count, 1,
                     "Expected exactly one visible \(label) button in document.pane.\n\(app.debugDescription)")
      guard let button = candidates.first else { return }
      let frame = button.frame
      XCTAssertTrue(button.isEnabled && button.isHittable)
      XCTAssertTrue(app.frame.contains(frame), "\(label) frame \(frame) must stay inside app \(app.frame)")
      XCTAssertTrue(pane.frame.insetBy(dx: -1, dy: -1).contains(frame),
                    "\(label) frame \(frame) must stay inside document.pane \(pane.frame)")
      XCTAssertGreaterThanOrEqual(frame.width.rounded(), 44)
      XCTAssertGreaterThanOrEqual(frame.height.rounded(), 44)
      button.tap()
      XCTAssertTrue(pdfTab(at: number, in: app).waitForExistence(timeout: 5))
      let position = NSPredicate { _, _ in heading.exists && abs(heading.frame.midY - y) <= 4 }
      let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: position, object: app)], timeout: 4)
      capture("\(capturePrefix) \(action)")
      XCTAssertEqual(result, .completed, "\(action) moved the heading from \(y) to \(heading.frame.midY)")
    }
  }

  func testPDFHistoryRestoresBothScrolledPassages() {
    assertPDFHistoryRestoresBothScrolledPassages { app, _, _ in
      notebookDocumentAction("Next page", in: app)
    }
  }

  func testPDFReferenceLinkRestoresBothPassages() {
    assertPDFHistoryRestoresBothScrolledPassages(
      extraArguments: ["-samplePDFLink"],
      capturePrefix: "Reference link",
      scrollOriginFromPane: true
    ) { app, pane, first in
      let link = pane.links.allElementsBoundByIndex.first {
        !$0.frame.isEmpty && pane.frame.intersects($0.frame)
          && (!first.exists || $0.frame.intersects(first.frame))
      }
      let target = link ?? first
      XCTAssertTrue(target.exists && !target.frame.isEmpty, app.debugDescription)
      let tapPoint = CGPoint(x: target.frame.midX, y: target.frame.midY)
      XCTAssertTrue(app.frame.contains(tapPoint) && pane.frame.contains(tapPoint),
                    "Reference link tap \(tapPoint) must stay inside app \(app.frame) and document.pane \(pane.frame)")
      target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }
  }

  func testCrossDocumentReadingProgress() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    func check(_ title: String, page: String) {
      let tab = app.buttons["Document tab " + title].firstMatch
      let target = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
        tab.exists && tab.isSelected && tab.value as? String == page
      }, object: nil)
      XCTAssertEqual(XCTWaiter.wait(for: [target], timeout: 6), .completed, app.debugDescription)
    }
    for mode in ["light", "dark"] {
      app.launchArguments = ["-isolatedStudyTest", "-sampleReadingTrail", "-TestAppearance", mode]
      app.launch()
      let book = app.buttons["book-Field notes"]
      XCTAssertTrue(book.waitForExistence(timeout: 12))
      book.tap()
      chooseStudyMode("Map", in: app)
      if !app.buttons["Document Options"].exists { notebookSetting("Show document", in: app) }
      check("Field notes", page: "1 / 2")
      let card = app.buttons["Survey excerpt"].firstMatch
      XCTAssertTrue(card.waitForExistence(timeout: 6), app.debugDescription)
      card.tap()
      check("Tide survey", page: "2 / 2")
      let backHistory = app.buttons["Back in page history"].firstMatch
      XCTAssertFalse(backHistory.exists && backHistory.isHittable)
      XCTAssertTrue(!backHistory.exists || backHistory.frame.isEmpty)
      captureNotebookShelf("Reading history passage " + mode)
      app.typeKey(.command, modifierFlags: [])
      app.typeKey("[", modifierFlags: .command)
      check("Field notes", page: "1 / 2")
      app.typeKey("]", modifierFlags: .command)
      check("Tide survey", page: "2 / 2")
      app.buttons["Back"].firstMatch.tap()
      let survey = app.buttons["book-Tide survey"]
      XCTAssertTrue(survey.waitForExistence(timeout: 6))
      XCTAssertEqual(survey.value as? String, "p. 2 / 2 · 100%")
      captureNotebookShelf("Reading history shelf " + mode)
      app.terminate()
    }
  }

  func testFloatingPDFPageNavigation() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    let badge = app.buttons["pdf.pageBadge"].firstMatch
    if app.descendants(matching: .any)["document.reading"].firstMatch.exists {
      XCTAssertFalse(badge.exists)
      app.swipeUp()
      XCTAssertFalse(badge.exists)
      app.swipeDown()
    }
    revealDocumentControlsIfNeeded(app)
    let tab = app.buttons["Document tab Field notes"]
    XCTAssertTrue(tab.waitForExistence(timeout: 6))
    XCTAssertTrue(badge.waitForExistence(timeout: 3))
    // Read this transient element before other AX queries and the screenshot.
    let badgeFrame = badge.frame
    let badgeLabel = badge.label
    XCTAssertEqual(badgeLabel, "Go to Page")
    XCTAssertEqual(tab.value as? String, "1 / 2")
    XCTAssertTrue(app.frame.contains(badgeFrame))
    let pane = app.descendants(matching: .any)["document.pane"].firstMatch
    XCTAssertTrue(pane.waitForExistence(timeout: 5), app.debugDescription)
    let paneFrame = pane.frame
    XCTAssertTrue(paneFrame.contains(badgeFrame),
                  "badge \(badgeFrame) must stay inside document.pane \(paneFrame)")
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Floating page indicator"
    shot.lifetime = .keepAlways
    add(shot)
    // On iOS 18.1 the first synthetic key can start keyboard registration.
    // Prime it before the badge fades. Back-to-back Escape and Command-G
    // can send the shortcut to SpringBoard before the reader registers it.
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(badge.waitForNonExistence(timeout: 6), app.debugDescription)
    app.typeKey("g", modifierFlags: .command)
    // The number pad can move the in-pane jump panel after Page becomes hittable.
    let field = pane.textFields["Page"].firstMatch
    var previousFrame: CGRect?
    let settled = NSPredicate { _, _ in
      guard field.exists, field.isHittable else { previousFrame = nil; return false }
      let frame = field.frame
      defer { previousFrame = frame }
      return frame == previousFrame && pane.frame.contains(frame)
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: app)],
                                  timeout: 6), .completed)
    XCTAssertEqual(field.value as? String, "1")
    let go = pane.buttons["Go"].firstMatch
    field.tap()
    field.typeText(XCUIKeyboardKey.delete.rawValue + "99")
    XCTAssertFalse(go.isEnabled)
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "2")
    XCTAssertTrue(go.isEnabled)
    XCTAssertTrue(app.frame.contains(field.frame) && app.frame.contains(go.frame))
    let panel = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    panel.name = "Go to Page"
    panel.lifetime = .keepAlways
    add(panel)
    go.tap()
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5))
    func assertHistory(back: Bool, forward: Bool) {
      XCTAssertTrue(badge.waitForExistence(timeout: 4))
      let currentPane = pane.frame
      XCTAssertTrue(currentPane.contains(badge.frame))
      for (label, enabled) in [("Back in page history", back), ("Forward in page history", forward)] {
        let matches = pane.buttons.matching(NSPredicate(format: "label == %@", label))
        let visible = matches.allElementsBoundByIndex.filter { !$0.frame.isEmpty }
        XCTAssertEqual(visible.count, 1, label + app.debugDescription)
        guard let control = visible.first else { return }
        XCTAssertEqual(control.isEnabled, enabled, label)
        if enabled { XCTAssertTrue(control.isHittable, label) }
        XCTAssertTrue(app.frame.contains(control.frame))
        XCTAssertTrue(currentPane.contains(control.frame))
      }
    }
    app.typeKey(.command, modifierFlags: [])
    app.typeKey("[", modifierFlags: .command)
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 5))
    assertHistory(back: false, forward: true)
    app.typeKey("]", modifierFlags: .command)
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5))
    assertHistory(back: true, forward: false)
    XCTAssertTrue(badge.waitForExistence(timeout: 3))
    badge.tap()
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    XCTAssertEqual(field.value as? String, "2")
    let cancel = pane.buttons["pdf.cancelPageJump"].firstMatch
    XCTAssertTrue(cancel.waitForExistence(timeout: 5))
    tapVisibleCenter(cancel, in: app)
    XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).exists)
  }
}

extension MobileTests {
  func testCloseFindBesideDividerWithKeyboard() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-documentRight", "NO", "-stackNotebookPanes", "NO"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    let divider = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(divider.waitForExistence(timeout: 6))
    let x = divider.frame.midX
    app.buttons["Find"].tap()
    let field = pdfFindField(in: app)
    field.typeText("notes")
    XCTAssertTrue(app.staticTexts["pdf.find.count"].waitForExistence(timeout: 5))
    let tab = app.buttons["Document tab Field notes"]
    if divider.exists { XCTAssertGreaterThanOrEqual(divider.frame.minY, tab.frame.maxY - 1) }
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Find beside divider"
    shot.lifetime = .keepAlways
    add(shot)
    tapVisibleCenter(app.buttons["Close PDF Find"], in: app)
    XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    XCTAssertTrue(tab.isHittable)
    XCTAssertTrue(divider.waitForExistence(timeout: 5))
    XCTAssertEqual(divider.frame.midX, x, accuracy: 1)
    XCTAssertGreaterThanOrEqual(divider.frame.minY, tab.frame.maxY - 1)
  }

  func testPDFFindInResizedSplit() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText", "-stackNotebookPanes", "NO", "-documentRight", "YES"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    let divider = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(divider.waitForExistence(timeout: 6))
    divider.doubleTap()
    let equal = divider.frame.midX
    let branch = app.buttons["Review branch"].firstMatch
    let recall = app.buttons["Active recall"].firstMatch
    let zoom = app.buttons["Map zoom percentage"]
    let original = [branch.frame, recall.frame]
    let initialZoom = zoom.label
    let opening = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    opening.name = "Map before PDF Find"
    opening.lifetime = .keepAlways
    add(opening)
    app.buttons["Find"].tap()
    let field = pdfFindField(in: app)
    field.typeText("notes")
    let bar = app.descendants(matching: .any)["pdf.find.bar"].firstMatch
    let count = bar.staticTexts["pdf.find.count"].firstMatch
    let previous = bar.buttons["Previous Match"].firstMatch
    let next = bar.buttons["Next Match"].firstMatch
    let close = bar.buttons["Close PDF Find"].firstMatch
    func check(_ value: String, _ name: String, typing: Bool = false) {
      let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", value), object: count)
      XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 5), .completed)
      let frame = bar.frame
      XCTAssertTrue(app.frame.contains(frame))
      XCTAssertEqual(frame.height, 44, accuracy: 1)
      XCTAssertGreaterThanOrEqual(frame.minX, (divider.exists ? divider.frame.midX : equal) - 1)
      XCTAssertGreaterThanOrEqual(frame.minY, app.buttons["Find"].frame.maxY - 1)
      XCTAssertLessThanOrEqual(frame.maxY, app.buttons["Document tab Field notes"].frame.minY + 1)
      XCTAssertEqual(field.value as? String, "notes")
      XCTAssertLessThanOrEqual(field.frame.maxX, count.frame.minX + 1)
      var edge = count.frame.maxX
      for item in [previous, next, close] {
        XCTAssertTrue(item.isEnabled)
        if !typing { XCTAssertTrue(item.isHittable) }
        XCTAssertTrue(frame.insetBy(dx: -1, dy: -1).contains(item.frame))
        XCTAssertGreaterThanOrEqual(item.frame.minX, edge - 1)
        XCTAssertEqual(item.frame.width, 44, accuracy: 1)
        XCTAssertEqual(item.frame.height, 44, accuracy: 1)
        edge = item.frame.maxX
      }
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    check("1 of 2", "PDF Find typing", typing: true)
    // Use real taps while the landscape keyboard is up. AX can report
    // no hit point for the visible buttons until it disappears.
    tapVisibleCenter(previous, in: app)
    check("2 of 2", "PDF Find previous while typing", typing: true)
    tapVisibleCenter(next, in: app)
    check("1 of 2", "PDF Find next while typing", typing: true)
    let layer = app.buttons["Mind maps"].firstMatch
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let drag = app.buttons["map.mode.drag"]
    if canvas.frame.height < 184 {
      // The Mac opening scale for these 220-point cards bottoms out at 60%.
      XCTAssertFalse(zoom.exists || layer.exists || drag.exists)
      for card in [branch, recall] {
        XCTAssertGreaterThanOrEqual(card.frame.width, 131)
        XCTAssertTrue(card.frame.intersects(canvas.frame))
      }
    } else {
      XCTAssertTrue(zoom.isHittable && layer.isHittable && drag.isHittable)
      for card in [branch, recall] {
        XCTAssertTrue(canvas.frame.insetBy(dx: -1, dy: -1).contains(card.frame))
        XCTAssertFalse(card.frame.intersects(layer.frame) || card.frame.intersects(zoom.frame))
      }
    }
    field.typeText("\n")
    check("2 of 2", "PDF Find split")
    XCTAssertTrue(zoom.isHittable && layer.isHittable && drag.isHittable)
    XCTAssertEqual(zoom.label, initialZoom, "Map before \(original), after \([branch.frame, recall.frame])")
    for (card, before) in zip([branch, recall], original) {
      XCTAssertTrue(card.isHittable)
      XCTAssertFalse(card.frame.intersects(layer.frame))
      XCTAssertEqual(card.frame.midX, before.midX, accuracy: 2)
      XCTAssertEqual(card.frame.midY, before.midY, accuracy: 2)
    }
    let actions = app.scrollViews["PDF selection actions"].firstMatch
    func checkActions(rows: CGFloat) {
      XCTAssertTrue(actions.waitForExistence(timeout: 5))
      let frame = actions.frame
      XCTAssertTrue(app.frame.contains(frame))
      XCTAssertGreaterThanOrEqual(frame.minX, divider.frame.midX)
      checkPassageClearance(actions, in: app)
      XCTAssertEqual(frame.height, rows * 44, accuracy: 1)
      for name in ["Copy", "color-0", "color-4", "Add Comment", "Add Tag", "Research", "Excerpt", "Use selection in card"] {
        let button = actions.buttons["pdf-selection-" + name].firstMatch
        XCTAssertTrue(button.isHittable && frame.insetBy(dx: -1, dy: -1).contains(button.frame), name)
        XCTAssertEqual(button.frame.height, 44, accuracy: 1)
      }
    }
    checkActions(rows: 1)
    let grip = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    grip.press(forDuration: 0.2, thenDragTo: grip.withOffset(CGVector(dx: 240, dy: 0)))
    XCTAssertGreaterThan(divider.frame.midX, equal + 20)
    check("2 of 2", "PDF Find narrow")
    checkActions(rows: 2)
    tapVisibleCenter(next, in: app)
    divider.doubleTap()
    XCTAssertEqual(divider.frame.midX, equal, accuracy: 2)
    check("1 of 2", "PDF Find restored")
    checkActions(rows: 1)
    tapVisibleCenter(close, in: app)
    XCTAssertTrue(field.waitForNonExistence(timeout: 4))
  }

  private func checkPassageClearance(_ actions: XCUIElement, in app: XCUIApplication) {
    for name in ["Collapse document", "Resize panes", "Collapse study pane"] {
      let target = app.descendants(matching: .any)[name].firstMatch
      XCTAssertTrue(target.exists, name)
      XCTAssertFalse(actions.frame.intersects(target.frame),
                     "Action strip \(actions.frame) overlaps \(name) \(target.frame)")
    }
  }

  func testPDFSearchAcrossTabs() {
    checkPDFSearchTabs(keepingFindOpen: true)
  }

  func testPDFSearchSavesSamePagePassage() {
    checkPDFSearchTabs(keepingFindOpen: false)
  }

  private func checkPDFSearchTabs(keepingFindOpen: Bool) {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleTabs", "-mixedPageSizes",
                           "-documentRight", "NO", "-stackNotebookPanes", "NO", "-notebookWidthFraction", "0.5"]
    app.launch()
    openStudy(app)
    let notebook = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes,'")).firstMatch
    XCTAssertTrue(notebook.waitForExistence(timeout: 10))
    notebook.tap()
    let companion = app.buttons["Document tab Companion"]
    XCTAssertTrue(companion.waitForExistence(timeout: 5))
    companion.tap()
    XCTAssertTrue(app.otherElements["Companion passage"].firstMatch.waitForExistence(timeout: 5))
    app.buttons["Find"].tap()
    let field = pdfFindField(in: app)
    field.typeText("Observation 30")
    let count = app.staticTexts["pdf.find.count"]
    let match = app.otherElements["Observation 30"].firstMatch
    let strip = app.scrollViews["document.tabs"]
    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    func checkMatch() {
      XCTAssertTrue(count.waitForExistence(timeout: 5))
      XCTAssertEqual(count.label, "1 of 1")
      XCTAssertEqual(field.value as? String, "Observation 30")
      XCTAssertTrue(match.waitForExistence(timeout: 5))
      XCTAssertGreaterThanOrEqual(match.frame.midY, strip.frame.maxY)
      XCTAssertLessThan(match.frame.midY, app.frame.maxY)
    }
    checkMatch()
    if !keepingFindOpen { tapVisibleCenter(app.buttons["Close PDF Find"], in: app) }
    let y = match.frame.midY
    capture("Found passage")
    tapVisibleCenter(app.buttons["Document tab Field notes"], in: app)
    if keepingFindOpen {
      XCTAssertTrue(app.staticTexts["No matches"].waitForExistence(timeout: 5))
      XCTAssertEqual(field.value as? String, "Observation 30")
      capture("Find across tabs")
    }
    tapVisibleCenter(companion, in: app)
    if keepingFindOpen {
      checkMatch()
      capture("Find on return")
      let actions = app.scrollViews["PDF selection actions"].firstMatch
      XCTAssertTrue(actions.waitForExistence(timeout: 5))
      checkPassageClearance(actions, in: app)
      let reuse = actions.buttons["pdf-selection-Use selection in card"].firstMatch
      XCTAssertTrue(reuse.isHittable && actions.frame.contains(reuse.frame))
      tapVisibleCenter(reuse, in: app)
      XCTAssertTrue(app.navigationBars["Use selection"].waitForExistence(timeout: 5))
      app.buttons["Cancel"].firstMatch.tap()
      XCTAssertTrue(companion.isSelected)
    } else {
      XCTAssertFalse(field.exists)
      XCTAssertTrue(match.waitForExistence(timeout: 5))
      capture("Restored passage")
      XCTAssertEqual(match.frame.midY, y, accuracy: 4)
    }
  }

  func testLivePDFFindBar() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    app.buttons["Find"].tap()
    let field = pdfFindField(in: app)
    field.typeText("notes")
    let count = app.staticTexts["pdf.find.count"]
    func check(_ value: String, page: String) {
      let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", value), object: count)
      XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 5), .completed)
      XCTAssertTrue(pdfTab(at: page, in: app).exists)
    }
    check("1 of 2", page: "1 / 2")
    let previous = app.buttons["Previous Match"].firstMatch
    let next = app.buttons["Next Match"].firstMatch
    let close = app.buttons["Close PDF Find"]
    let tab = app.buttons["Document tab Field notes"]
    XCTAssertGreaterThanOrEqual(field.frame.minY, app.buttons["Find"].frame.maxY - 1)
    XCTAssertLessThanOrEqual(close.frame.maxY, tab.frame.minY + 1)
    XCTAssertLessThan(field.frame.maxX, previous.frame.midX)
    XCTAssertLessThan(previous.frame.midX, next.frame.midX)
    XCTAssertLessThan(next.frame.midX, close.frame.midX)
    tapVisibleCenter(previous, in: app)
    check("2 of 2", page: "2 / 2")
    XCTAssertFalse(app.scrollViews["PDF selection actions"].exists)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "PDF Find matches"
    shot.lifetime = .keepAlways
    add(shot)
    tapVisibleCenter(next, in: app)
    check("1 of 2", page: "1 / 2")
    field.tap()
    field.typeText("\n")
    check("2 of 2", page: "2 / 2")
    XCTAssertTrue(app.scrollViews["PDF selection actions"].waitForExistence(timeout: 5))
    // Submission dismissed the keyboard. Tap below the text near the
    // lower edge of the same search row to resume editing.
    let bar = app.descendants(matching: .any)["pdf.find.bar"].firstMatch
    bar.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: field.frame.midX - bar.frame.minX, dy: 40)).tap()
    field.typeText("xyz")
    XCTAssertTrue(app.staticTexts["No matches"].waitForExistence(timeout: 5))
    XCTAssertFalse(previous.exists)
    tapVisibleCenter(close, in: app)
    XCTAssertTrue(field.waitForNonExistence(timeout: 4))
    app.buttons["Find"].tap()
    XCTAssertTrue(field.waitForExistence(timeout: 4))
    XCTAssertFalse(count.exists)
    XCTAssertFalse(app.staticTexts["No matches"].exists)
  }
}

// Find focuses the field when the bar appears. Asking XCTest to tap it
// again can trigger a scroll-to-visible on an already focused text field
// in the short landscape split. Type directly and verify the results.
private func pdfFindField(in app: XCUIApplication, file: StaticString = #filePath,
                          line: UInt = #line) -> XCUIElement {
  let field = app.textFields["Find in PDF"]
  XCTAssertTrue(field.waitForExistence(timeout: 5), file: file, line: line)
  XCTAssertTrue(app.frame.contains(field.frame), file: file, line: line)
  return field
}

private func readingTool(_ label: String, in app: XCUIApplication) -> XCUIElement {
  let toolbar = app.descendants(matching: .any)["document.toolbar"].firstMatch
  let actionPanel = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch
  let readingTools = toolbar.buttons["Reading Tools"].firstMatch
  let direct = toolbar.buttons[label].firstMatch
  if direct.exists { return direct }
  let grouped = actionPanel.buttons[label].firstMatch
  if actionPanel.exists && grouped.exists { return grouped }
  XCTAssertTrue(readingTools.waitForExistence(timeout: 5), app.debugDescription)
  tapVisibleCenter(readingTools, in: app)
  XCTAssertTrue(actionPanel.waitForExistence(timeout: 5), app.debugDescription)
  let toolbarFrame = toolbar.frame
  XCTAssertTrue(app.frame.contains(actionPanel.frame), app.debugDescription)
  XCTAssertGreaterThanOrEqual(actionPanel.frame.minX, toolbarFrame.minX)
  XCTAssertLessThanOrEqual(actionPanel.frame.maxX, toolbarFrame.maxX)
  XCTAssertTrue(grouped.waitForExistence(timeout: 5), label + app.debugDescription)
  return grouped
}

private func dismissBookmarks(_ app: XCUIApplication) {
  app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.9)).tap()
  XCTAssertTrue(app.descendants(matching: .any)["pdf.bookmarks"].firstMatch.waitForNonExistence(timeout: 4))
}

extension MobileTests {
  func testLongBookmarkListFollowsReadingPosition() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleManyBookmarks"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    XCTAssertTrue(pdfTab(at: "20 / 32", in: app).waitForExistence(timeout: 6))
    let panel = app.descendants(matching: .any)["pdf.bookmarks"].firstMatch
    func open() {
      tapVisibleCenter(readingTool("Open bookmarks", in: app), in: app)
      XCTAssertTrue(panel.waitForExistence(timeout: 5))
    }
    func check(_ number: Int, current: Bool, name: String) {
      let row = panel.buttons["Page \(number)"]
      let visible = NSPredicate { _, _ in
        row.exists && row.isHittable && row.isSelected == current &&
          panel.frame.contains(row.frame) && row.frame.maxY <= panel.buttons["Delete All Bookmarks"].frame.minY
      }
      let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visible, object: app)], timeout: 5)
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
      XCTAssertEqual(result, .completed)
      XCTAssertTrue(app.frame.contains(panel.frame))
    }
    open()
    check(19, current: false, name: "Nearby bookmarks")
    let list = panel.collectionViews.firstMatch
    list.swipeDown(velocity: .fast)
    XCTAssertFalse(panel.buttons["Page 19"].isHittable)
    panel.buttons["Bookmark page 20"].tap()
    check(20, current: true, name: "New bookmark")
    panel.buttons["Page 21"].tap()
    XCTAssertTrue(pdfTab(at: "21 / 32", in: app).waitForExistence(timeout: 5))
    open()
    check(21, current: true, name: "Current bookmark")
    panel.buttons["Delete bookmark for page 21"].tap()
    XCTAssertTrue(panel.buttons["Bookmark page 21"].waitForExistence(timeout: 4))
    check(20, current: false, name: "After removal")
  }

  func testDocumentBookmarksPanel() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    let toolbar = app.descendants(matching: .any)["document.toolbar"].firstMatch
    XCTAssertTrue(toolbar.waitForExistence(timeout: 5), app.debugDescription)
    let actionPanel = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch
    let readingTools = toolbar.buttons["Reading Tools"].firstMatch
    let panel = app.descendants(matching: .any)["pdf.bookmarks"].firstMatch
    func open() {
      tapVisibleCenter(readingTool("Open bookmarks", in: app), in: app)
      XCTAssertTrue(panel.waitForExistence(timeout: 5))
    }
    let documentToolbar = toolbar.frame
    open()
    XCTAssertTrue(app.staticTexts["No Bookmarks in this document"].exists)
    panel.buttons["Bookmark page 1"].tap()
    XCTAssertTrue(panel.buttons["Page 1"].waitForExistence(timeout: 4))
    XCTAssertTrue(panel.buttons["Page 1"].isSelected)
    XCTAssertTrue(panel.buttons["Page 1"].isHittable)
    dismissBookmarks(app)
    notebookDocumentAction("Next page", in: app)
    tapVisibleCenter(readingTool("Add bookmark", in: app), in: app)
    if readingTools.exists {
      XCTAssertTrue(actionPanel.waitForNonExistence(timeout: 4), app.debugDescription)
      XCTAssertTrue(readingTool("Remove bookmark", in: app).isSelected, app.debugDescription)
    } else {
      XCTAssertTrue(toolbar.buttons["Remove bookmark"].firstMatch.waitForExistence(timeout: 5))
    }
    open()
    XCTAssertTrue(panel.buttons["Page 2"].isSelected)
    XCTAssertTrue(panel.buttons["Page 1"].frame.minY < panel.buttons["Page 2"].frame.minY)
    XCTAssertTrue(app.frame.contains(panel.frame))
    XCTAssertGreaterThanOrEqual(panel.frame.minX, documentToolbar.minX)
    XCTAssertLessThanOrEqual(panel.frame.maxX, documentToolbar.maxX)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Document bookmarks"
    shot.lifetime = .keepAlways
    add(shot)
    panel.buttons["Page 1"].tap()
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 5))
    open()
    panel.buttons["Delete bookmark for page 2"].tap()
    XCTAssertFalse(panel.buttons["Page 2"].exists)
    dismissBookmarks(app)
    notebookDocumentAction("Next page", in: app)
    open()
    panel.buttons["Bookmark page 2"].tap()
    XCTAssertTrue(panel.buttons["Delete All Bookmarks"].waitForExistence(timeout: 5))
    device.orientation = pad ? .portrait : .landscapeLeft
    // The workspace dismisses transient menus when rotation changes the
    // split layout. Reopen from the new anchor and check the saved rows.
    if !panel.exists {
      revealDocumentControlsIfNeeded(app)
      open()
    }
    XCTAssertTrue(panel.buttons["Delete All Bookmarks"].waitForExistence(timeout: 5))
    XCTAssertTrue(panel.buttons["Page 2"].exists)
    XCTAssertTrue(app.frame.contains(panel.frame))
    panel.buttons["Delete All Bookmarks"].tap()
    XCTAssertTrue(app.staticTexts["No Bookmarks in this document"].waitForExistence(timeout: 5))
    app.typeKey(.command, modifierFlags: [])
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(panel.waitForNonExistence(timeout: 4))
    if readingTools.exists {
      XCTAssertFalse(readingTool("Add bookmark", in: app).isSelected, app.debugDescription)
      app.typeKey(.command, modifierFlags: [])
      app.typeKey(".", modifierFlags: .command)
      XCTAssertTrue(actionPanel.waitForNonExistence(timeout: 4), app.debugDescription)
    } else {
      XCTAssertTrue(toolbar.buttons["Add bookmark"].firstMatch.exists)
    }
  }
}

extension MobileTests {
  func testBookmarksInSwappedAndHiddenDocumentPane() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    let toggle = app.buttons["Add bookmark"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 4))
    tapVisibleCenter(toggle, in: app)
    XCTAssertTrue(app.buttons["Remove bookmark"].firstMatch.waitForExistence(timeout: 5))
    let panel = app.descendants(matching: .any)["pdf.bookmarks"].firstMatch
    if pad {
      notebookSetting("Swap panes", in: app)
      let toolbar = app.descendants(matching: .any)["document.toolbar"].firstMatch.frame
      tapVisibleCenter(app.buttons["Open bookmarks"].firstMatch, in: app)
      XCTAssertTrue(panel.waitForExistence(timeout: 5))
      XCTAssertGreaterThanOrEqual(panel.frame.minX, toolbar.minX)
      XCTAssertLessThanOrEqual(panel.frame.maxX, toolbar.maxX)
      dismissBookmarks(app)
      notebookSetting("Swap panes", in: app)
    }
    notebookDocumentAction("Next page", in: app)
    let restore = app.buttons["Restore study pane"].firstMatch
    if restore.exists { tapVisibleCenter(restore, in: app) }
    notebookSetting("MindMap Only", in: app)
    XCTAssertFalse(app.buttons["Document Options"].exists)
    notebookDocumentAction("Bookmarks", in: app)
    XCTAssertTrue(panel.waitForExistence(timeout: 5))
    tapVisibleCenter(panel.buttons["Page 1"], in: app)
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 5))
    tapVisibleCenter(app.buttons["Open bookmarks"].firstMatch, in: app)
    XCTAssertTrue(panel.waitForExistence(timeout: 5))
    let cell = panel.cells.firstMatch
    let start = cell.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
    start.press(forDuration: 0.1, thenDragTo: cell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
    let delete = app.buttons["Delete"].firstMatch
    XCTAssertTrue(delete.waitForExistence(timeout: 4))
    tapVisibleCenter(delete, in: app)
    XCTAssertTrue(app.staticTexts["No Bookmarks in this document"].waitForExistence(timeout: 5))
  }
}

extension MobileTests {
  func testContentsRevealsNestedChapter() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleNestedContents"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    revealDocumentControlsIfNeeded(app)
    XCTAssertTrue(pdfTab(at: "1 / 2", in: app).waitForExistence(timeout: 6))
    notebookDocumentAction("Next page", in: app)
    XCTAssertTrue(pdfTab(at: "2 / 2", in: app).waitForExistence(timeout: 5))
    let anchor = app.buttons["Table of contents"].firstMatch
    let panel = app.descendants(matching: .any)["pdf.contents"].firstMatch
    let section = panel.buttons["Active recall"]
    let search = panel.textFields["Search contents…"]
    func check(_ name: String) {
      let visible = NSPredicate { _, _ in
        section.exists && section.isSelected && section.isHittable &&
          panel.frame.contains(section.frame) && section.frame.minY >= search.frame.maxY
      }
      let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visible, object: app)], timeout: 5)
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
      XCTAssertEqual(result, .completed)
      XCTAssertTrue(app.frame.contains(panel.frame))
    }
    tapVisibleCenter(anchor, in: app)
    XCTAssertTrue(panel.waitForExistence(timeout: 5))
    check("Nested contents")
    search.tap()
    search.typeText("Example 4")
    XCTAssertTrue(panel.buttons["Example 4"].waitForExistence(timeout: 5))
    panel.buttons["Clear contents search"].tap()
    check("Nested after clear")
    panel.buttons["Collapse Practice"].tap()
    let expand = panel.buttons["Expand Practice"]
    XCTAssertTrue(expand.waitForExistence(timeout: 4))
    XCTAssertFalse(section.exists)
    search.tap()
    search.typeText("recall")
    XCTAssertTrue(section.waitForExistence(timeout: 4))
    panel.buttons["Clear contents search"].tap()
    XCTAssertTrue(expand.wait(for: \.isHittable, toEqual: true, timeout: 5))
    XCTAssertFalse(section.exists)
    expand.tap()
    XCTAssertTrue(section.waitForExistence(timeout: 4))
  }

  func testDocumentContentsPanel() throws {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Tide survey", withExtension: "docx"))
    app.launchArguments = ["-isolatedStudyTest", "-sampleWord"]
    app.launchEnvironment["MG_TEST_DOCX"] = try Data(contentsOf: source).base64EncodedString()
    app.launch()
    let book = app.buttons["book-Tide survey"]
    XCTAssertTrue(book.wait(for: \.isHittable, toEqual: true, timeout: 20))
    book.tap()
    revealDocumentControlsIfNeeded(app)
    let toolbar = app.descendants(matching: .any)["document.toolbar"].firstMatch
    let anchor = app.buttons["Table of contents"].firstMatch
    let panel = app.descendants(matching: .any)["pdf.contents"].firstMatch
    func open() {
      XCTAssertTrue(anchor.waitForExistence(timeout: 5))
      tapVisibleCenter(anchor, in: app)
      XCTAssertTrue(panel.waitForExistence(timeout: 5))
    }
    XCTAssertTrue(toolbar.waitForExistence(timeout: 5))
    let bounds = toolbar.frame
    open()
    let first = panel.buttons["Tide survey"]
    let last = panel.buttons["Soundings"]
    XCTAssertTrue(first.isSelected)
    XCTAssertTrue(last.exists)
    XCTAssertTrue(app.frame.contains(panel.frame))
    XCTAssertGreaterThanOrEqual(panel.frame.minX, bounds.minX)
    XCTAssertLessThanOrEqual(panel.frame.maxX, bounds.maxX)
    let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    image.name = "Document contents"
    image.lifetime = .keepAlways
    add(image)
    let search = panel.textFields["Search contents…"]
    search.tap()
    search.typeText("absent")
    XCTAssertTrue(panel.staticTexts["No matching sections"].waitForExistence(timeout: 5))
    panel.buttons["Clear contents search"].tap()
    search.tap()
    search.typeText("sound")
    XCTAssertTrue(last.waitForExistence(timeout: 5))
    last.tap()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    func checkSection(_ section: XCUIElement, name: String) {
      open()
      XCTAssertTrue(section.isSelected)
      XCTAssertTrue(app.frame.contains(panel.frame))
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
      // Start a fresh modifier press after the previous keyboard session.
      app.typeKey(.command, modifierFlags: [])
      app.typeKey(".", modifierFlags: .command)
      XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    }
    checkSection(last, name: "Contents Soundings")
    app.typeKey(.command, modifierFlags: [])
    app.typeKey("[", modifierFlags: .command)
    checkSection(first, name: "Contents Back")
    app.typeKey("]", modifierFlags: .command)
    checkSection(last, name: "Contents Forward")
  }
}

extension MobileTests {
  func testAppearancePreviewCancelAndSaveCopy() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleEPUB"]
    app.launch()
    let book = app.buttons["book-Field notes"]
    XCTAssertTrue(book.waitForExistence(timeout: 30))
    book.tap()
    revealDocumentControlsIfNeeded(app)
    let anchor = app.buttons["Reading Appearance"].firstMatch
    let panel = app.descendants(matching: .any)["pdf.appearance"].firstMatch
    let toolbar = app.descendants(matching: .any)["document.toolbar"].firstMatch
    let tab = app.buttons["Document tab Field notes"]
    func open() {
      XCTAssertTrue(anchor.waitForExistence(timeout: 8))
      tapVisibleCenter(anchor, in: app)
      XCTAssertTrue(panel.waitForExistence(timeout: 5))
    }
    notebookDocumentAction("Next page", in: app)
    let position = tab.value as? String
    XCTAssertTrue(position?.hasPrefix("2 / ") == true)
    // Start simulator keyboard registration with no panel open. Otherwise
    // the first Command can arrive before the reader registers Command-Period.
    app.typeKey(.escape, modifierFlags: [])
    let bounds = toolbar.frame
    open()
    let panelRight = panel.frame.maxX
    XCTAssertTrue(app.frame.contains(panel.frame))
    XCTAssertGreaterThanOrEqual(panel.frame.minX, bounds.minX)
    XCTAssertLessThanOrEqual(panel.frame.maxX, bounds.maxX)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Reading appearance panel"
    shot.lifetime = .keepAlways
    add(shot)
    panel.buttons["Font Family"].tap()
    panel.buttons["Serif (Georgia)"].tap()
    panel.buttons["Increase font size"].tap()
    XCTAssertTrue(panel.staticTexts["appearance.preview"].waitForExistence(timeout: 25))
    let previewShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    previewShot.name = "Reading appearance preview"
    previewShot.lifetime = .keepAlways
    add(previewShot)
    device.orientation = pad ? .portrait : .landscapeLeft
    XCTAssertTrue(panel.staticTexts["appearance.preview"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.frame.contains(panel.frame))
    device.orientation = pad ? .landscapeLeft : .portrait
    let returned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      abs(panel.frame.maxX - panelRight) < 2 && panel.buttons["Cancel"].isHittable
    }, object: panel)
    XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 8), .completed)
    XCTAssertEqual(panel.buttons["Font Family"].value as? String, "Serif (Georgia)")
    tapVisibleCenter(panel.buttons["Cancel"], in: app)
    XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    XCTAssertEqual(tab.value as? String, position)
    open()
    XCTAssertEqual(panel.buttons["Font Family"].value as? String, "System")
    XCTAssertTrue(panel.staticTexts["15 pt"].exists)
    app.typeKey(".", modifierFlags: .command)
    XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    tapVisibleCenter(app.buttons["Add bookmark"].firstMatch, in: app)
    open()
    XCTAssertTrue(panel.buttons["Save Copy"].waitForExistence(timeout: 5))
    panel.buttons["Increase font size"].tap()
    panel.buttons["Save Copy"].tap()
    XCTAssertTrue(panel.waitForNonExistence(timeout: 30))
    XCTAssertTrue(app.buttons["Document tab Field notes · 16 pt"].waitForExistence(timeout: 8))
    tab.tap()
    XCTAssertEqual(tab.value as? String, position)
    XCTAssertTrue(app.buttons["Remove bookmark"].exists)
    captureNotebookShelf("Original reading position after Save Copy")
  }
}

extension MobileTests {
  private func captureNotebookShelf(_ title: String) {
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = title
    shot.lifetime = .keepAlways
    add(shot)
  }

  func testNotebookShelfManagement() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let phone = UIDevice.current.userInterfaceIdiom == .phone
    device.orientation = phone ? .portrait : .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleNotebookShelf"]
    app.launch()
    openStudy(app)
    let alpha = app.buttons["Alpha, 0 cards"]
    XCTAssertTrue(alpha.waitForExistence(timeout: 10))
    app.buttons["Name"].firstMatch.tap()
    XCTAssertTrue(alpha.isHittable)
    captureNotebookShelf("Study notebook grid")
    let actions = app.buttons["Actions for notebook Alpha"]
    XCTAssertEqual(actions.frame.width, 44, accuracy: 1)
    XCTAssertEqual(actions.frame.height, 44, accuracy: 1)
    actions.tap()
    let panel = app.scrollViews["notebook.actions"].firstMatch
    XCTAssertTrue(panel.waitForExistence(timeout: 5))
    func checkPanel() {
      let frame = panel.frame
      XCTAssertEqual(frame.width, 170, accuracy: 1)
      XCTAssertTrue(app.frame.insetBy(dx: 11, dy: 11).contains(frame))
      var bottom = frame.minY
      for label in ["Open Notebook", "Rename…", "Delete"] {
        let item = panel.buttons[label]
        XCTAssertTrue(item.isHittable, label)
        XCTAssertTrue(frame.insetBy(dx: -1, dy: -1).contains(item.frame), label)
        XCTAssertGreaterThanOrEqual(item.frame.height, 44)
        XCTAssertGreaterThanOrEqual(item.frame.minY, bottom - 1)
        bottom = item.frame.maxY
      }
    }
    checkPanel()
    captureNotebookShelf("Study notebook actions")
    device.orientation = phone ? .landscapeLeft : .portrait
    let settled = NSPredicate { _, _ in
      (app.frame.width > app.frame.height) == phone && panel.exists && abs(panel.frame.width - 170) <= 1
        && app.frame.insetBy(dx: 11, dy: 11).contains(panel.frame)
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: app)],
                                  timeout: 6), .completed)
    checkPanel()
    panel.buttons["Rename…"].tap()
    let title = app.alerts.textFields.firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 5))
    title.tap()
    title.typeText("Beta")
    app.alerts.buttons["Rename"].tap()
    let renamed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Actions for notebook ' AND label CONTAINS 'Beta'")).firstMatch
    XCTAssertTrue(renamed.waitForExistence(timeout: 5))
    renamed.tap()
    panel.buttons["Open Notebook"].tap()
    let back = app.buttons["Back"].firstMatch
    XCTAssertTrue(back.waitForExistence(timeout: 8))
    back.tap()
    XCTAssertTrue(renamed.waitForExistence(timeout: 5))
    renamed.tap()
    panel.buttons["Delete"].tap()
    app.alerts.buttons["Cancel"].tap()
    XCTAssertTrue(renamed.exists)
    renamed.tap()
    panel.buttons["Delete"].tap()
    app.alerts.buttons["Delete"].tap()
    XCTAssertTrue(renamed.waitForNonExistence(timeout: 5))
    XCTAssertTrue(app.buttons["Winter, 1 card"].exists)
    app.buttons["library-Document"].tap()
    XCTAssertTrue(app.buttons["book-Field notes"].waitForExistence(timeout: 5))
  }

  func testNotebookShelfFilteredSelection() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleNotebookShelf"]
    app.launch()
    openStudy(app)
    app.buttons["Show notebook list"].tap()
    let winter = app.buttons["Winter, 1 card"]
    let alpha = app.buttons["Alpha, 0 cards"]
    XCTAssertTrue(winter.waitForExistence(timeout: 5))
    captureNotebookShelf("Study notebook list")
    func filter(_ name: String) {
      let control = app.buttons["Filter notebooks"]
      if UIDevice.current.userInterfaceIdiom == .pad {
        XCTAssertGreaterThanOrEqual(control.frame.minY - app.frame.minY, 24)
      }
      control.tap()
      let panel = app.scrollViews["notebook.actions"].firstMatch
      XCTAssertTrue(panel.waitForExistence(timeout: 5))
      XCTAssertTrue(app.frame.contains(panel.frame))
      panel.buttons[name].tap()
    }
    let backup = app.buttons["Backup 2025-04-05 06:07:08 · Winter, 1 card"]
    XCTAssertFalse(backup.exists)
    filter("Backups")
    XCTAssertTrue(backup.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(backup.frame))
    captureNotebookShelf("Historical notebook")
    XCTAssertFalse(winter.exists)
    XCTAssertFalse(alpha.exists)
    filter("With Cards")
    XCTAssertTrue(winter.waitForExistence(timeout: 5))
    XCTAssertFalse(alpha.exists)
    app.buttons["Select"].tap()
    app.buttons["Select All"].tap()
    XCTAssertTrue(winter.isSelected)
    filter("Empty")
    XCTAssertFalse(winter.exists)
    alpha.tap()
    device.orientation = .portrait
    let delete = app.buttons["Delete selected notebooks"]
    let settled = NSPredicate { _, _ in
      app.frame.height > app.frame.width && delete.exists && app.frame.contains(delete.frame) && delete.isHittable
    }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: settled, object: app)],
                                  timeout: 6), .completed)
    XCTAssertTrue(alpha.isSelected)
    delete.tap()
    let alert = app.alerts["Delete 2 Notebooks?"]
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS '1 hidden' AND label CONTAINS '1 card'")).firstMatch.exists)
    captureNotebookShelf("Confirm notebook deletion")
    alert.buttons["Cancel"].tap()
    XCTAssertTrue(alpha.isSelected)
    delete.tap()
    alert.buttons["Delete"].tap()
    XCTAssertTrue(alpha.waitForNonExistence(timeout: 5))
    filter("All")
    XCTAssertFalse(winter.exists)
    XCTAssertTrue(app.buttons["Field notes, 0 cards"].exists)
    app.buttons["Show notebook grid"].tap()
    XCTAssertTrue(app.buttons["Field notes, 0 cards"].isHittable)
  }
}

extension MobileTests {
  func testMigratedNotebookCoversFollowReader() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleNotebookCovers"]
    app.launch()
    openStudy(app)
    app.buttons["Name"].firstMatch.tap()

    enum Badge { case teal, pink, detached }
    func badge(_ tile: XCUIElement) -> Badge? {
      // Count actual thumbnail pixels. Element existence alone cannot
      // distinguish the fallback glyph from a resolved PDF preview.
      guard tile.exists, tile.isHittable, let source = tile.screenshot().image.cgImage else { return nil }
      var bytes = [UInt8](repeating: 0, count: 128 * 128 * 4)
      return bytes.withUnsafeMutableBytes { raw -> Badge? in
        guard let context = CGContext(data: raw.baseAddress, width: 128, height: 128, bitsPerComponent: 8,
                                      bytesPerRow: 512, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: 128, height: 128))
        var teal = 0, pink = 0, red = 0
        for i in stride(from: 0, to: raw.count, by: 4) {
          let r = raw[i], g = raw[i + 1], b = raw[i + 2]
          if r < 70 && g > 100 && b > 100 { teal += 1 }
          if r > 145 && g < 85 && b > 100 { pink += 1 }
          if r > 150 && g < 125 && b < 95 { red += 1 }
        }
        if teal > 120 { return .teal }
        if pink > 120 { return .pink }
        return red > 35 ? .detached : nil
      }
    }
    func expect(_ label: String, _ expected: Badge) {
      let tile = app.buttons[label]
      let ready = NSPredicate { _, _ in badge(tile) == expected }
      XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: ready, object: app)],
                                    timeout: 8), .completed, label)
    }
    expect("Atlas, 0 cards", .teal)
    expect("Coastal Guide, 0 cards", .pink)
    expect("Source cards, 1 card", .teal)
    expect("Detached Atlas, 0 cards", .detached)
    captureNotebookShelf("Migrated notebook covers")
    app.buttons["Atlas, 0 cards"].tap()
    XCTAssertTrue(app.buttons["Document tab Marine life"].waitForExistence(timeout: 8))
    captureNotebookShelf("Migrated notebook reader")
    app.buttons["Back"].firstMatch.tap()
    app.buttons["Show notebook list"].tap()
    app.buttons["Show notebook grid"].tap()
    expect("Atlas, 0 cards", .teal)
    expect("Detached Atlas, 0 cards", .detached)
  }
}

extension MobileTests {
  func testReviewShelfSelectionAndList() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, previous = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview", "-sampleReviewShelf"]
    app.launch()
    let tab = app.buttons["library-Review"]
    XCTAssertTrue(tab.waitForExistence(timeout: 12))
    tab.tap()
    let practice = app.buttons["Practice"], notebook = app.buttons["Field notes"]
    XCTAssertTrue(practice.waitForExistence(timeout: 10))
    let filter = app.buttons["Filter review decks"], panel = app.scrollViews["review.actions"].firstMatch
    filter.tap()
    XCTAssertTrue(panel.waitForExistence(timeout: 5))
    XCTAssertTrue(app.frame.contains(panel.frame))
    XCTAssertTrue(panel.buttons["Custom"].isSelected)
    captureNotebookShelf("Review deck filters")
    panel.buttons["All"].tap()
    XCTAssertTrue(notebook.waitForExistence(timeout: 5))
    app.buttons["Name"].firstMatch.tap()
    for name in ["New deck", "Filter review decks", "Select", "Show review list", "Search review decks",
                 "Manage decks", "Study schedule", "Manage Practice", "Open notebook Field notes"] {
      let button = app.buttons[name]
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), name)
      XCTAssertGreaterThanOrEqual(button.frame.width, 43.99, name)
      XCTAssertGreaterThanOrEqual(button.frame.height, 43.99, name)
    }
    captureNotebookShelf("Review deck grid")
    app.buttons["Show review list"].tap()
    XCTAssertLessThan(notebook.frame.midY, practice.frame.midY)
    XCTAssertEqual(practice.value as? String, "1 due, 1 card")
    captureNotebookShelf("Review deck list")
    app.buttons["Select"].tap()
    app.buttons["Select All"].tap()
    XCTAssertTrue(practice.isSelected)
    XCTAssertFalse(notebook.isEnabled)
    filter.tap()
    XCTAssertTrue(panel.waitForExistence(timeout: 5))
    device.orientation = pad ? .portrait : .landscapeLeft
    let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      (app.frame.width > app.frame.height) != pad && panel.exists && app.frame.contains(panel.frame)
        && abs(panel.frame.width - 170) < 1 && panel.buttons["Custom"].isHittable
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 8), .completed)
    panel.buttons["Custom"].tap()
    let empty = app.buttons["Empty deck"]
    XCTAssertTrue(empty.waitForExistence(timeout: 5))
    XCTAssertTrue(practice.isSelected)
    XCTAssertFalse(notebook.exists)
    empty.tap()
    filter.tap()
    panel.buttons["Notebooks"].tap()
    let delete = app.buttons["Delete selected decks"]
    delete.tap()
    let alert = app.alerts["Delete 2 Decks?"]
    XCTAssertTrue(alert.waitForExistence(timeout: 5))
    XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS '2 hidden'")).firstMatch.exists)
    alert.buttons["Cancel"].tap()
    delete.tap()
    alert.buttons["Delete"].tap()
    XCTAssertTrue(delete.waitForNonExistence(timeout: 5))
    filter.tap()
    panel.buttons["Custom"].tap()
    XCTAssertTrue(app.staticTexts["No custom decks"].waitForExistence(timeout: 5))
    filter.tap()
    panel.buttons["All"].tap()
    app.buttons["Show review grid"].tap()
    XCTAssertTrue(notebook.isEnabled)
    XCTAssertEqual(notebook.value as? String, "1 due, 1 card")
    notebook.tap()
    XCTAssertTrue(app.buttons["Show Answer"].waitForExistence(timeout: 5))
  }
}

extension MobileTests {
  func testRemoveReviewTagFromCard() {
    checkReviewTagRemoval(fromDeck: false)
  }

  func testRemoveCardFromTagDeck() {
    checkReviewTagRemoval(fromDeck: true)
  }

  private func checkReviewTagRemoval(fromDeck: Bool) {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview", "-sampleReviewShelf"]
    app.launch()
    let review = app.buttons["library-Review"]
    XCTAssertTrue(review.waitForExistence(timeout: 10))
    review.tap()
    tapVisibleCenter(app.buttons["Review by Tag"].firstMatch, in: app)
    let tagged = app.buttons["#practice"].firstMatch
    XCTAssertTrue(tagged.waitForExistence(timeout: 5))
    tagged.tap()
    app.buttons["Save"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Manage #practice"].waitForExistence(timeout: 6))
    XCTAssertEqual(tagged.value as? String, "1 due, 1 card")

    if fromDeck {
      app.buttons["Manage #practice"].tap()
      let member = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Active recall")).firstMatch
      XCTAssertTrue(member.waitForExistence(timeout: 6))
      member.swipeLeft()
      let remove = app.buttons["Remove"].firstMatch
      if remove.waitForExistence(timeout: 2) { remove.tap() }
      XCTAssertTrue(member.waitForNonExistence(timeout: 5))
      app.navigationBars["#practice"].buttons.element(boundBy: 0).tap()
    }
    app.buttons["library-Document"].tap()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    app.buttons["Active recall"].firstMatch.tap()
    openSelectedEditor(app)
    if fromDeck {
      XCTAssertTrue(app.textFields["Add tag..."].waitForExistence(timeout: 5))
      XCTAssertFalse(app.buttons["Remove tag practice"].exists)
      captureNotebookShelf("Card after removal from tag deck")
      app.buttons["Cancel"].firstMatch.tap()
    } else {
      tapCardEditorButton("Remove tag practice", in: app)
      app.buttons["Save"].firstMatch.tap()
    }
    XCTAssertTrue(app.navigationBars["Edit Card"].waitForNonExistence(timeout: 5))
    app.buttons["Back"].firstMatch.tap()
    XCTAssertTrue(review.waitForExistence(timeout: 6))
    review.tap()
    let manual = app.buttons["Practice"].firstMatch
    XCTAssertTrue(manual.waitForExistence(timeout: 6))
    XCTAssertEqual(app.buttons["Filter review decks"].value as? String, "Custom")
    XCTAssertTrue(tagged.waitForExistence(timeout: 5))
    XCTAssertEqual(tagged.value as? String, "0 due, 0 cards")
    XCTAssertEqual(manual.value as? String, "1 due, 1 card")
    captureNotebookShelf("Review tag removed")
  }

  func testReviewByTag() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, prior = device.orientation
    let tablet = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = tablet ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview", "-sampleReviewShelf"]
    app.launch()
    let tab = app.buttons["library-Review"]
    XCTAssertTrue(tab.waitForExistence(timeout: 10))
    tab.tap()
    let opener = app.buttons["Review by Tag"].firstMatch
    XCTAssertTrue(opener.waitForExistence(timeout: 10))
    XCTAssertTrue(app.frame.contains(opener.frame) && opener.isHittable)
    captureNotebookShelf("Review tag button")
    tapVisibleCenter(opener, in: app)
    let match = app.buttons["#practice"].firstMatch
    XCTAssertTrue(match.waitForExistence(timeout: 6))
    match.tap()
    let input = app.textFields["Find or enter a tag"].firstMatch
    input.tap()
    input.typeText("#Important")
    let add = app.buttons["Add #Important"].firstMatch
    XCTAssertTrue(add.waitForExistence(timeout: 4))
    add.tap()
    XCTAssertTrue(match.isSelected)
    XCTAssertTrue(app.buttons["#Important"].firstMatch.isSelected)
    let save = app.buttons["Save"].firstMatch
    rotate(app, to: tablet ? .portrait : .landscapeLeft, showing: save)
    captureNotebookShelf("Review tag picker rotated")
    rotate(app, to: tablet ? .landscapeLeft : .portrait, showing: save)
    captureNotebookShelf("Review tag picker")
    save.tap()
    let deck = app.buttons["Manage #practice"].firstMatch
    XCTAssertTrue(deck.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["Manage #Important"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertEqual(match.value as? String, "1 due, 1 card")
    captureNotebookShelf("Review tag decks")
    match.tap()
    XCTAssertTrue(app.buttons["Show Answer"].waitForExistence(timeout: 6))
    app.buttons["Close"].tap()
    tapVisibleCenter(opener, in: app)
    XCTAssertTrue(input.waitForExistence(timeout: 5))
    XCTAssertTrue(match.isSelected)
    match.tap()
    save.tap()
    XCTAssertTrue(deck.waitForExistence(timeout: 6))
    XCTAssertEqual(match.value as? String, "1 due, 1 card")
  }
}

extension MobileTests {
  func testLargeNotebookOverlappingHighlights() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-largeStudy", "-stackNotebookPanes", "NO"]
    app.launch()
    let book = app.buttons["book-Field notes"]
    XCTAssertTrue(book.waitForExistence(timeout: 20))
    book.tap()
    let line = app.otherElements["Field notes"].firstMatch
    XCTAssertTrue(line.waitForExistence(timeout: 10))
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    if !canvas.exists {
      app.buttons["Document Options"].firstMatch.tap()
      tapNotebookRow(app.buttons["Split View (2-View)"].firstMatch, in: app)
    }
    XCTAssertTrue(canvas.waitForExistence(timeout: 5))
    let point = line.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    let bar = app.scrollViews["Saved PDF highlight actions"].firstMatch
    point.tap()
    XCTAssertTrue(bar.waitForExistence(timeout: 5))
    let first = bar.value as? String ?? ""
    XCTAssertTrue(["Opening note 1", "Opening note 2"].contains(first))
    for title in [first == "Opening note 1" ? "Opening note 2" : "Opening note 1", first] {
      point.tap()
      let change = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", title), object: bar)
      XCTAssertEqual(XCTWaiter.wait(for: [change], timeout: 5), .completed, String(describing: bar.value))
      let selected = canvas.buttons.matching(NSPredicate(format: "selected == true AND label == %@", title)).firstMatch
      XCTAssertTrue(selected.waitForExistence(timeout: 3))
      XCTAssertTrue(canvas.frame.contains(CGPoint(x: selected.frame.midX, y: selected.frame.midY)))
      XCTAssertFalse(app.navigationBars["Overlapping highlights"].exists)
    }
    // A rapid pair selects once and zooms the line instead of selecting a
    // word or cycling a second time. Use the PDF's actual text geometry.
    let width = line.frame.width
    point.doubleTap()
    let enlarged = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      line.frame.width > width * 1.4
    }, object: line)
    XCTAssertEqual(XCTWaiter.wait(for: [enlarged], timeout: 4), .completed)
    XCTAssertNotEqual(bar.value as? String, first)
    line.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
    let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      abs(line.frame.width - width) < 2
    }, object: line)
    XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 4), .completed)
  }

  func testLargeNotebookTitleAtLowZoom() throws {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-largeStudy", "-preferStudySnapshot",
                           "-stackNotebookPanes", "NO", "-notebookWidthFraction", "0.5", "-freeformMap", "NO"]
    app.launch()
    let book = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'book-'")).firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 20))
    book.tap()
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    XCTAssertTrue(canvas.waitForExistence(timeout: 10))
    let zoom = app.buttons["Map zoom percentage"].firstMatch
    for _ in 0..<10 {
      let value = Int(zoom.label.filter(\.isNumber)) ?? 0
      if (32...37).contains(value) { break }
      app.buttons[value > 37 ? "Zoom out" : "Zoom in"].firstMatch.tap()
    }
    XCTAssertTrue((32...37).contains(Int(zoom.label.filter(\.isNumber)) ?? 0))
    let safe = canvas.frame.insetBy(dx: 32, dy: 75)
    var card = try XCTUnwrap(canvas.buttons.allElementsBoundByIndex.first {
      let r = $0.frame
      return r.width > 55 && r.height > 22 && safe.contains(CGPoint(x: r.midX, y: r.minY + 4))
        && r.minY < canvas.frame.maxY - 115 && !$0.isSelected && $0.isHittable && !$0.label.isEmpty
    })
    let heading = card.label
    card.tap()
    card = canvas.buttons.matching(NSPredicate(format: "selected == true AND label == %@", heading)).firstMatch
    XCTAssertTrue(card.waitForExistence(timeout: 5))
    checkScaledCardRow(app, width: card.frame.width)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Selected card at low zoom"
    shot.lifetime = .keepAlways
    add(shot)
    let comment = app.buttons["Card row Add Comment"].firstMatch
    XCTAssertTrue(comment.isHittable)
    comment.tap()
    let editor = app.navigationBars["Edit Card"].firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 4))
    app.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(editor.waitForNonExistence(timeout: 4))
    let title = app.descendants(matching: .any).matching(identifier: "Card title").firstMatch
    for _ in 0..<2 {
      let r = card.frame
      app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: r.midX, dy: r.minY + 4)).doubleTap()
      XCTAssertTrue(title.waitForExistence(timeout: 4))
      XCTAssertFalse(app.navigationBars["Edit Card"].exists)
      XCTAssertEqual(title.value as? String, heading)
      app.buttons["Cancel card title"].firstMatch.tap()
      XCTAssertTrue(title.waitForNonExistence(timeout: 4))
      // The row index can change when the keyboard recenters the map.
      card = canvas.buttons.matching(NSPredicate(format: "selected == true AND label == %@", heading)).firstMatch
      XCTAssertTrue(card.waitForExistence(timeout: 4))
    }
  }

  func testLargeNotebookSplit() throws {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-largeStudy", "-preferStudySnapshot",
                           "-stackNotebookPanes", "NO", "-notebookWidthFraction", "0.5", "-freeformMap", "NO"]
    app.launch()
    let book = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'book-'")).firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 20))
    let start = Date()
    book.tap()
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    XCTAssertTrue(canvas.waitForExistence(timeout: 10))
    let elapsed = Date().timeIntervalSince(start)
    print("Large notebook split opening (including XCTest):", elapsed)
    XCTAssertLessThan(elapsed, 12)
    XCTAssertTrue(app.buttons["Collapse document"].exists)
    let bounds = canvas.frame.insetBy(dx: 15, dy: 55)
    let card = try XCTUnwrap(canvas.buttons.allElementsBoundByIndex.first {
      let rect = $0.frame
      return bounds.contains(CGPoint(x: rect.midX, y: rect.midY)) && $0.isHittable
    })
    let tap = Date()
    card.tap()
    XCTAssertTrue(canvas.buttons.matching(NSPredicate(format: "selected == true")).firstMatch.waitForExistence(timeout: 5))
    let response = Date().timeIntervalSince(tap)
    print("Large notebook selection (including XCTest):", response)
    XCTAssertLessThan(response, 6)
    XCTAssertFalse(app.staticTexts["No cards yet"].exists)
    XCTAssertEqual(canvas.frame.insetBy(dx: 15, dy: 55), bounds)
    let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    shot.name = "Large notebook card and PDF"
    shot.lifetime = .keepAlways
    add(shot)
    canvas.swipeUp()
    XCTAssertTrue(canvas.exists)
  }
}

extension MobileTests {
  func testZettelReview() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle", "-sampleZettelConnections"]
    app.launch()
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), name + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame), name)
      button.tap()
    }
    tap("library-Notes")
    tap("Literature")
    let river = app.buttons.matching(NSPredicate(format: "label CONTAINS 'River surveys'")).firstMatch
    XCTAssertTrue(river.waitForExistence(timeout: 8))
    river.tap()
    tap("More Actions")
    tap("Add to Review")
    if app.buttons["Note list"].exists { tap("Note list") }
    tap("library-Review")
    tap("review.zettel")
    tap("Show Answer")
    XCTAssertTrue(app.buttons["Seasons shape the migration of swallows"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
    captureNotebookShelf("Review answer")
    tap("Open in Notes")
    XCTAssertTrue(app.textFields["Abstract"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
    if app.buttons["Note list"].exists { tap("Note list") }
    tap("library-Review")
    tap("review.zettel")
    tap("Show Answer")
    tap("Good")
    XCTAssertTrue(app.staticTexts["No notes due"].waitForExistence(timeout: 6))
    tap("Done")
  }
}

extension MobileTests {
  func testReadingSurfacesInBothAppearances() {
    continueAfterFailure = false
    let app = XCUIApplication()
    for mode in ["light", "dark"] {
      app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle", "-sampleZettelConnections",
                             "-TestAppearance", mode]
      app.launch()
      func tap(_ name: String) {
        let item = app.buttons[name].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), name + app.debugDescription)
        item.tap()
      }
      XCTAssertTrue(app.buttons["book-Field notes"].firstMatch.waitForExistence(timeout: 12))
      captureNotebookShelf(mode + " shelf")
      tap("library-Notes")
      tap("Literature")
      let river = app.buttons.matching(NSPredicate(format: "label CONTAINS 'River surveys'")).firstMatch
      XCTAssertTrue(river.waitForExistence(timeout: 8))
      river.tap()
      tap("Preview Formatted Note")
      XCTAssertTrue(app.staticTexts["Earlier surveys."].waitForExistence(timeout: 5))
      captureNotebookShelf(mode + " note")
      tap("More Actions")
      XCTAssertTrue(app.buttons["Add to Review"].waitForExistence(timeout: 5))
      captureNotebookShelf(mode + " actions")
      app.terminate()
    }
  }
}

extension MobileTests {
  func testAccessibleQuickSwitcher() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle", "-sampleZettelConnections",
                           "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityM"]
    app.launch()
    XCTAssertTrue(app.buttons["book-Field notes"].firstMatch.waitForExistence(timeout: 12))
    app.typeKey(.command, modifierFlags: [])
    app.typeKey("k", modifierFlags: .command)
    let search = app.textFields["Search library and actions"].firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
    let action = app.buttons["New Fleeting Note, Action"].firstMatch
    XCTAssertTrue(action.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(action.isSelected && action.isHittable && app.frame.contains(action.frame))
    let close = app.buttons["Close Quick Switcher"].firstMatch
    XCTAssertTrue(close.isHittable && app.frame.contains(close.frame))
    captureNotebookShelf("Quick Switcher with accessibility text")
    close.tap()
    XCTAssertTrue(search.waitForNonExistence(timeout: 5))
  }

  func testQuickSwitcher() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle", "-sampleZettelConnections"]
    app.launch()
    func tap(_ title: String) {
      let button = app.buttons[title].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), title + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame) && button.isHittable, title + app.debugDescription)
      button.tap()
    }
    tap("Search library")
    tap("Quick Switcher")
    let search = app.textFields["Search library and actions"].firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 6), app.debugDescription)
    search.tap()
    search.typeText("River surveys")
    let result = app.buttons.matching(NSPredicate(format: "label CONTAINS 'River surveys'")).firstMatch
    XCTAssertTrue(result.waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertTrue(app.frame.contains(result.frame))
    captureNotebookShelf("Quick Switcher")
    result.tap()
    XCTAssertTrue(app.buttons["More Actions"].waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertFalse(search.exists)
  }
}

extension MobileTests {
  func testProjectOutline() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-sampleZettelConnections", "-sampleOutline"]
    app.launch()
    func tap(_ title: String) {
      let item = app.buttons[title].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 8), title + app.debugDescription)
      XCTAssertTrue(item.isHittable && app.frame.contains(item.frame), title + app.debugDescription)
      item.tap()
    }
    tap("library-Notes")
    tap("Projects")
    tap("Project Outline")
    let titles = [
      app.buttons.matching(NSPredicate(format: "label CONTAINS 'Permanent' AND label CONTAINS 'Seasons shape'")).firstMatch,
      app.buttons.matching(NSPredicate(format: "label CONTAINS 'Introduction'")).firstMatch
    ]
    XCTAssertTrue(titles[1].waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertLessThan(titles[0].frame.minY, titles[1].frame.minY)
    tap("Move Down")
    XCTAssertGreaterThan(titles[0].frame.minY, titles[1].frame.minY)
    tap("Undo")
    XCTAssertLessThan(titles[0].frame.minY, titles[1].frame.minY)
    tap("Redo")
    tap("Project Actions")
    XCTAssertTrue(app.buttons["Export Project as Markdown"].isHittable, app.debugDescription)
    XCTAssertTrue(app.buttons["Export Project as Org Manuscript"].isHittable)
    captureNotebookShelf("Project Actions")
    tap("Project Actions")
    tap("Remove from Project")
    XCTAssertFalse(titles[1].exists)
    tap("Undo")
    XCTAssertTrue(titles[1].waitForExistence(timeout: 5))
    titles[0].tap()
    XCTAssertTrue(app.buttons["More Actions"].waitForExistence(timeout: 6), app.debugDescription)
  }
}

extension MobileTests {
  func testInlineNoteSuggestions() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    for mode in ["light", "dark"] {
      app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle", "-sampleZettelConnections",
                             "-sampleInlineTags", "-TestAppearance", mode]
      app.launch()
      XCTAssertTrue(app.buttons["book-Field notes"].firstMatch.waitForExistence(timeout: 12))
      app.buttons["library-Notes"].tap()
      app.buttons["Literature"].tap()
      app.buttons.matching(NSPredicate(format: "label CONTAINS 'River surveys'")).firstMatch.tap()
      let editor = app.textViews["Detail"].firstMatch
      XCTAssertTrue(editor.waitForExistence(timeout: 6))
      editor.tap()
      editor.typeText("\n")
      editor.typeText("[[")
      XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Insert ' AND label != 'Insert Note Link' AND label != 'Insert Image' AND label != 'Insert URL'")).firstMatch.waitForExistence(timeout: 5))
      editor.typeText("Seas")
      let result = app.buttons["Insert Seasons shape the migration of swallows"].firstMatch
      XCTAssertTrue(result.waitForExistence(timeout: 6), app.debugDescription)
      XCTAssertTrue(app.frame.contains(result.frame) && result.isHittable)
      captureNotebookShelf(mode + " inline link")
      result.tap()
      XCTAssertTrue((editor.value as? String)?.contains("][Seasons shape the migration of swallows]]") == true)
      editor.typeText(" #wi")
      let tag = app.buttons["Insert #wiki"].firstMatch
      XCTAssertTrue(tag.waitForExistence(timeout: 6), app.debugDescription)
      XCTAssertTrue(app.frame.contains(tag.frame) && tag.isHittable)
      captureNotebookShelf(mode + " inline tags")
      tag.tap()
      XCTAssertTrue(tag.waitForNonExistence(timeout: 4))
      XCTAssertTrue((editor.value as? String)?.contains("#wiki") == true)
      app.terminate()
    }
  }

  func testInlineStudySuggestions() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle", "-sampleZettelConnections"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    app.buttons["We learn from field observations"].firstMatch.tap()
    app.buttons["Edit Card"].firstMatch.tap()
    let editor = app.textViews["Comments & Notes"].firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 6))
    editor.tap()
    editor.typeText("\n[[River")
    let result = app.buttons["Insert River surveys reveal seasonal change"].firstMatch
    XCTAssertTrue(result.waitForExistence(timeout: 6), app.debugDescription)
    XCTAssertTrue(app.frame.contains(result.frame) && result.isHittable)
    captureNotebookShelf("Study inline link")
    result.tap()
    XCTAssertTrue((editor.value as? String)?.contains("][River surveys reveal seasonal change]]") == true)
    XCTAssertTrue(app.navigationBars["Edit Card"].exists)
  }
}

extension MobileTests {
  func testUnlinkedMentionsAndLocalGraph() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    func tap(_ title: String) {
      let button = app.buttons[title].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 7), title + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame) && button.isHittable, title)
      button.tap()
    }
    func check(_ nodes: Int, _ links: Int) {
      let count = app.staticTexts["\(nodes) nodes · \(links) links"]
      XCTAssertTrue(count.waitForExistence(timeout: 8), app.debugDescription)
    }
    for mode in ["light", "dark"] {
      app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle",
        "-sampleZettelConnections", "-sampleMentions", "-TestAppearance", mode]
      app.launch()
      XCTAssertTrue(app.buttons["book-Field notes"].firstMatch.waitForExistence(timeout: 10))
      tap("library-Notes")
      tap("Permanent")
      let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Seasons shape the migration of swallows'")).firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 5))
      row.tap()
      tap("Links Inspector")
      let link = "Link Coastal winds influence migration patterns"
      XCTAssertTrue(app.buttons[link].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
      captureNotebookShelf(mode + " unlinked mentions")
      tap(link)
      XCTAssertTrue(app.buttons[link].firstMatch.waitForNonExistence(timeout: 5))
      tap("Backlinks")
      let backlink = app.buttons.matching(NSPredicate(
        format: "identifier BEGINSWITH 'noteConnection.' AND label CONTAINS 'Coastal winds'")).firstMatch
      XCTAssertTrue(backlink.waitForExistence(timeout: 5), app.debugDescription)
      XCTAssertFalse(app.buttons[link].exists)
      tap("Focus in Graph")
      check(3, 2)
      XCTAssertTrue(app.buttons["1 hop"].firstMatch.isSelected)
      captureNotebookShelf(mode + " local graph")
      tap("2 hops")
      check(4, 3)
      tap("Full")
      check(5, 3)
      tap("1 hop")
      check(3, 2)
      tap("Close Graph")
      XCTAssertEqual(app.textFields["Abstract"].firstMatch.value as? String, "Seasons shape the migration of swallows")
      app.terminate()
    }
  }
}

extension MobileTests {
  func testNoteSplit() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let app = XCUIApplication()
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), label + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame) && button.isHittable, label + app.debugDescription)
      button.tap()
    }
    for mode in ["light", "dark"] {
      device.orientation = .portrait
      app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle",
                             "-sampleZettelConnections", "-TestAppearance", mode]
      app.launch()
      XCTAssertTrue(app.buttons["book-Field notes"].firstMatch.waitForExistence(timeout: 12))
      tap("library-Notes")
      tap("Literature")
      app.buttons.matching(NSPredicate(format: "label CONTAINS 'River surveys'")).firstMatch.tap()
      tap("More Actions")
      tap("Open in Split View")
      let title = app.textFields["Abstract"].firstMatch
      XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
      title.tap()
      let abstract = "Seasons determine local river levels"
      title.typeText(abstract)
      if !pad {
        tap("Read reference")
        XCTAssertTrue(app.staticTexts["River2026"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
        captureNotebookShelf(mode + " split compact reference")
        tap("Done")
      }
      tap("Insert Reference Link")
      let detail = app.textViews["Detail"].firstMatch
      func verify() {
        XCTAssertTrue(detail.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(title.value as? String, abstract)
        XCTAssertTrue((detail.value as? String)?.contains("][River surveys reveal seasonal change]]") == true,
                      app.debugDescription)
      }
      verify()
      captureNotebookShelf(mode + " split portrait")
      device.orientation = .landscapeLeft
      XCTAssertTrue(app.staticTexts["River2026"].firstMatch.waitForExistence(timeout: 6), app.debugDescription)
      verify()
      captureNotebookShelf(mode + " split landscape")
      device.orientation = .portrait
      verify()
      tap("Close Reference")
      verify()
      app.terminate()
    }
  }
}

extension MobileTests {
  func testNoteSelectionAndSynthesis() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let device = XCUIDevice.shared
    func tap(_ title: String) {
      let button = app.buttons[title].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 7), title + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame) && button.isHittable, title + app.debugDescription)
      button.tap()
    }
    func select() {
      tap("Select Notes")
      for label in ["River surveys", "Seasons shape"] {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()
        XCTAssertTrue(row.isSelected)
      }
      XCTAssertTrue(app.staticTexts["2 selected"].firstMatch.exists, app.debugDescription)
    }
    for mode in ["light", "dark"] {
      device.orientation = .portrait
      app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle",
                             "-sampleZettelConnections", "-TestAppearance", mode]
      app.launch()
      XCTAssertTrue(app.buttons["book-Field notes"].firstMatch.waitForExistence(timeout: 10))
      tap("library-Notes")
      tap("Permanent")
      select()
      captureNotebookShelf(mode + " selection bar")
      tap("Selection Actions")
      XCTAssertFalse(app.buttons["Merge Fleeting Notes"].firstMatch.isEnabled)
      let delete = app.buttons["Delete Selection"].firstMatch
      XCTAssertTrue(delete.isHittable && app.frame.contains(delete.frame), app.debugDescription)
      captureNotebookShelf(mode + " selection actions")
      tap("Add Tags")
      let field = app.textFields["Tags separated by commas"].firstMatch
      XCTAssertTrue(field.waitForExistence(timeout: 6))
      field.tap()
      field.typeText("seabird")
      tap("Add Tags")
      let tag = app.buttons["#seabird"].firstMatch
      XCTAssertTrue(tag.waitForExistence(timeout: 6), app.debugDescription)
      tap("notesUndo")
      XCTAssertTrue(tag.waitForNonExistence(timeout: 6))
      tap("notesRedo")
      XCTAssertTrue(tag.waitForExistence(timeout: 6))
      tap("notesUndo")
      XCTAssertTrue(tag.waitForNonExistence(timeout: 6))
      select()
      device.orientation = .landscapeLeft
      tap("Selection Actions")
      tap("Synthesize into Permanent Note")
      let body = app.textViews["Detail"].firstMatch
      XCTAssertTrue(body.waitForExistence(timeout: 6), app.debugDescription)
      let bullets = body.value as? String ?? ""
      XCTAssertEqual(bullets.components(separatedBy: "- [[id:").count, 3)
      XCTAssertTrue(bullets.contains(" — River surveys") && bullets.contains(" — Seasons shape"))
      captureNotebookShelf(mode + " selection synthesis")
      app.terminate()
    }
  }
}

extension MobileTests {
  func testVaultHealthAndTriage() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let device = XCUIDevice.shared
    func tap(_ title: String) {
      let button = app.buttons[title].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 6), title + app.debugDescription)
      XCTAssertTrue(app.frame.contains(button.frame) && button.isHittable, title + app.debugDescription)
      button.tap()
    }
    func shows(_ label: String) {
      XCTAssertTrue(app.staticTexts[label].firstMatch.waitForExistence(timeout: 6), label + app.debugDescription)
    }
    for mode in ["light", "dark"] {
      device.orientation = .portrait
      app.launchArguments = ["-isolatedStudyTest", "-validSampleTitle", "-sampleMapBranch",
                             "-sampleZettelConnections", "-sampleVaultHealth", "-TestAppearance", mode]
      app.launch()
      XCTAssertTrue(app.buttons["book-Field notes"].firstMatch.waitForExistence(timeout: 12))
      tap("library-Notes")
      tap("Permanent")
      tap("Vault Health & Inbox Triage")
      shows("0 distilled from Study")
      captureNotebookShelf(mode + " health pulse")
      tap("Inbox")
      shows("River log from spring")
      tap("Next")
      shows("River log from autumn")
      tap("Keep")
      shows("River log from spring")
      captureNotebookShelf(mode + " health inbox")
      tap("Orphans")
      captureNotebookShelf(mode + " health orphan")
      tap("Connect to Seasons shape the migration of swallows")
      shows("Every Permanent note has a connection.")
      tap("Links")
      shows("missing observations")
      captureNotebookShelf(mode + " health broken links")
      tap("Strip Broken Link")
      shows("All internal links resolve.")
      tap("notesUndo")
      shows("missing observations")
      tap("Relink…")
      let target = app.buttons.matching(NSPredicate(format: "label CONTAINS 'River surveys'")).firstMatch
      XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
      target.tap()
      shows("All internal links resolve.")
      tap("Inbox")
      tap("Promote")
      let body = app.textViews["Detail"].firstMatch
      XCTAssertTrue(body.waitForExistence(timeout: 6), app.debugDescription)
      XCTAssertEqual(body.value as? String, "River log from spring")
      XCTAssertTrue(app.textFields["Abstract"].firstMatch.exists)
      app.terminate()
    }
  }
}

extension MobileTests {
  func testImageExcerptOCR() {
    continueAfterFailure = false
    let app = XCUIApplication()
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), name + app.debugDescription)
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), name + app.debugDescription)
      button.tap()
    }
    for appearance in ["light", "dark"] {
      XCUIDevice.shared.orientation = .portrait
      app.launchArguments = ["-isolatedStudyTest", "-sampleOCR", "-sampleMapBranch",
                             "-validSampleTitle", "-TestAppearance", appearance]
      app.launch()
      tap("library-Notes")
      tap("Literature")
      let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'We learn from field observations'")).firstMatch
      XCTAssertTrue(row.waitForExistence(timeout: 8), app.debugDescription)
      row.tap()
      tap("Recognize Text (OCR)")
      let excerpt = app.textFields["Excerpt"].firstMatch
      let result = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS[c] 'evidence'"), object: excerpt)
      XCTAssertEqual(XCTWaiter.wait(for: [result], timeout: 45), .completed, app.debugDescription)
      captureNotebookShelf(appearance + " OCR notes draft")
      tap("Save")
      if app.buttons["Note list"].exists { tap("Note list") }
      tap("notesUndo")
      tap("notesRedo")
      app.terminate()

      XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
      app.launchArguments = ["-isolatedStudyTest", "-sampleOCR", "-TestAppearance", appearance]
      app.launch()
      openStudy(app)
      let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'")).firstMatch
      XCTAssertTrue(book.waitForExistence(timeout: 10))
      book.tap()
      revealDocumentControlsIfNeeded(app)
      tap("Document Options")
      captureNotebookShelf(appearance + " OCR capture menu")
      tap("Capture Image + OCR")
      let crop = app.otherElements["Page crop"].firstMatch
      XCTAssertTrue(crop.waitForExistence(timeout: 6), app.debugDescription)
      crop.coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.48)).press(
        forDuration: 0.15, thenDragTo: crop.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.08)))
      let undo = app.buttons["Undo"].firstMatch
      let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == 'Undo Edit Card'"), object: undo)
      XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 45), .completed, app.debugDescription)
      captureNotebookShelf(appearance + " OCR captured")
      undo.tap()
      tap("Redo")
      if !app.buttons["Edit Card"].firstMatch.exists { tap("Restore study pane") }
      tap("Edit Card")
      let input = app.descendants(matching: .any)["cardEditor.excerptInput"].firstMatch
      XCTAssertTrue(input.waitForExistence(timeout: 8), app.debugDescription)
      XCTAssertTrue((input.value as? String ?? "").localizedCaseInsensitiveContains("evidence"), app.debugDescription)
      XCTAssertTrue(app.buttons["Save"].firstMatch.isEnabled)
      captureNotebookShelf(appearance + " OCR review")
      app.terminate()
    }
  }
}

extension MobileTests {
  func testOfflineTechnicalPreviews() {
    continueAfterFailure = false
    let app = XCUIApplication()
    let device = XCUIDevice.shared, prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), label + app.debugDescription)
      button.tap()
    }
    func verify(_ name: String) {
      let math = app.staticTexts["math.rendered"].firstMatch
      XCTAssertTrue(math.waitForExistence(timeout: 8), name + app.debugDescription)
      XCTAssertTrue(app.staticTexts["PYTHON"].firstMatch.waitForExistence(timeout: 5))
      XCTAssertTrue(app.staticTexts[#"$\missingcommand{n}$"#].firstMatch.exists)
      captureNotebookShelf(name)
      if name.hasPrefix("Math Study") {
        let grade = app.buttons["Good"].firstMatch
        if !grade.isHittable {
          app.scrollViews["Review session"].firstMatch.swipeUp()
          captureNotebookShelf(name + " controls")
        }
        XCTAssertTrue(grade.wait(for: \.isHittable, toEqual: true, timeout: 6), app.debugDescription)
      }
    }
    for mode in ["light", "dark"] {
      let args = ["-isolatedStudyTest", "-sampleMath", "-TestAppearance", mode]
      app.launchArguments = args + ["-sampleMapBranch", "-validSampleTitle", "-sampleZettelConnections"]
      app.launch()
      tap("library-Notes")
      tap("Literature")
      let river = app.buttons.matching(NSPredicate(format: "label CONTAINS 'River surveys'")).firstMatch
      XCTAssertTrue(river.waitForExistence(timeout: 8))
      river.tap()
      tap("Preview Formatted Note")
      verify("Math note " + mode)
      tap("More Actions")
      tap("Add to Review")
      if app.buttons["Note list"].exists { tap("Note list") }
      tap("library-Review")
      tap("review.zettel")
      tap("Show Answer")
      verify("Math Zettel review " + mode)
      app.terminate()

      app.launchArguments = args + ["-sampleReview", "-sampleReviewShelf"]
      app.launch()
      tap("library-Review")
      tap("Practice")
      tap("Show Answer")
      verify("Math Study review " + mode)
      app.terminate()
    }
  }

  func testTechnicalCommentSourceAndPreview() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapBranch", "-validSampleTitle", "-sampleMath"]
    app.launch()
    app.buttons["book-Field notes"].tap()
    chooseStudyMode("Map", in: app)
    app.buttons["We learn from field observations"].firstMatch.tap()
    app.buttons["Edit Card"].firstMatch.tap()
    let notes = app.textViews["Comments & Notes"].firstMatch
    XCTAssertTrue(notes.waitForExistence(timeout: 6))
    let raw = notes.value as? String
    XCTAssertTrue(raw?.contains(#"\frac{1}{n}"#) == true)
    let preview = app.buttons["Preview math and code"].firstMatch
    XCTAssertTrue(preview.waitForExistence(timeout: 5), app.debugDescription)
    preview.tap()
    XCTAssertTrue(app.staticTexts["PYTHON"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
    let code = app.staticTexts["PYTHON"].firstMatch
    if !code.wait(for: \.isHittable, toEqual: true, timeout: 2) { app.collectionViews["cardEditor.form"].firstMatch.swipeUp() }
    captureNotebookShelf("Math comment")
    XCTAssertEqual(notes.value as? String, raw)
    app.buttons["Cancel"].firstMatch.tap()
  }
}

extension MobileTests {
  func testReviewHistoryAndPauses() {
    continueAfterFailure = false
    let device = XCUIDevice.shared, previous = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = previous.isValidInterfaceOrientation ? previous : .portrait }
    let app = XCUIApplication()
    func tap(_ label: String) {
      let button = app.buttons[label].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), label + app.debugDescription)
      if !button.isHittable, app.scrollViews["Review charts"].exists {
        app.scrollViews["Review charts"].firstMatch.swipeUp()
      }
      XCTAssertTrue(app.frame.contains(button.frame), label + app.debugDescription)
      button.tap()
    }
    for mode in ["light", "dark"] {
      app.launchArguments = ["-isolatedStudyTest", "-sampleReview", "-sampleReviewShelf", "-TestAppearance", mode]
      app.launch()
      tap("library-Review")
      tap("Review statistics")
      tap("FSRS")
      tap("Done")
      tap("Practice")
      tap("Bury")
      tap("Undo pause")
      tap("Show Answer")
      XCTAssertEqual(app.buttons["Good"].firstMatch.value as? String, "2 days")
      captureNotebookShelf("Review actions " + mode)
      tap("Good")
      tap("Done")
      tap("Review statistics")
      XCTAssertTrue(app.staticTexts["1-day streak"].waitForExistence(timeout: 8), app.debugDescription)
      XCTAssertTrue(app.staticTexts["1 of 1"].exists)
      captureNotebookShelf("Review history " + mode)
      tap("Done")
      tap("Practice")
      tap("Suspend")
      tap("Done")
      tap("Review statistics")
      tap("Resume")
      XCTAssertTrue(app.buttons["Resume"].waitForNonExistence(timeout: 8))
      tap("Done")
      tap("Practice")
      tap("Edit")
      XCTAssertTrue(app.buttons["Cancel"].firstMatch.waitForExistence(timeout: 8))
      tap("Cancel")
      tap("Close")
      app.terminate()
    }
  }
}

extension MobileTests {
  func testPortableExports() {
    continueAfterFailure = false
    let app = XCUIApplication()
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 10), name + app.debugDescription)
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), name + app.debugDescription)
      button.tap()
    }
    func prepare(_ label: String) {
      tap("Prepare Copy")
      let save = app.buttons["Save to Folder…"].firstMatch
      XCTAssertTrue(save.waitForExistence(timeout: 15), app.debugDescription)
      XCTAssertTrue(save.isHittable && app.frame.contains(save.frame))
      captureNotebookShelf(label)
      tap("Done")
      XCTAssertTrue(save.waitForNonExistence(timeout: 4))
    }
    for mode in ["light", "dark"] {
      XCUIDevice.shared.orientation = .portrait
      app.launchArguments = ["-isolatedStudyTest", "-validSampleTitle", "-sampleMapBranch",
                             "-sampleZettelConnections", "-TestAppearance", mode]
      app.launch()
      tap("library-Notes")
      tap("Permanent")
      tap("Export Notes…")
      prepare(mode + " Markdown vault")
      tap("Export Notes…")
      tap("Offline HTML")
      prepare(mode + " Offline site")
      app.terminate()

      XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
      app.launchArguments = ["-isolatedStudyTest", "-sampleOCR", "-TestAppearance", mode]
      app.launch()
      openStudy(app)
      let book = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Field notes'")).firstMatch
      XCTAssertTrue(book.waitForExistence(timeout: 10))
      book.tap()
      revealDocumentControlsIfNeeded(app)
      tap("Document Options")
      captureNotebookShelf(mode + " Export menu")
      tap("Export Annotated PDF…")
      let callouts = app.switches["Include note callouts"].firstMatch
      XCTAssertTrue(callouts.waitForExistence(timeout: 6), app.debugDescription)
      callouts.tap()
      prepare(mode + " Annotated PDF")
      app.terminate()
    }
    XCUIDevice.shared.orientation = .portrait
  }
}

extension MobileTests {
  func testLectureTransportAndTranscript() {
    continueAfterFailure = false
    let app = XCUIApplication()
    func tap(_ name: String) {
      let button = app.buttons[name].firstMatch
      XCTAssertTrue(button.waitForExistence(timeout: 8), name + app.debugDescription)
      XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), name + app.debugDescription)
      button.tap()
    }
    func checkTime(_ value: String) {
      let clock = app.staticTexts["media.clock"]
      let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH %@", value), object: clock)
      XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 4), .completed, app.debugDescription)
    }
    for mode in ["light", "dark"] {
      XCUIDevice.shared.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
      app.launchArguments = ["-isolatedStudyTest", "-sampleMedia", "-sampleCaptions", "-TestAppearance", mode]
      app.launch()
      tap("book-Field recording")
      checkTime("00:00 / 00:36")
      tap("Playback speed 1.75")
      XCTAssertTrue(app.buttons["Playback speed 1.75"].isSelected)
      app.typeKey("l", modifierFlags: [])
      checkTime("00:05")
      // Exercise consecutive seeks. Hosted UIKit tests dispatch both
      // arrow variants because iOS 18.1 XCTest can drop special keys.
      app.typeKey("l", modifierFlags: [])
      checkTime("00:10")
      app.typeKey("j", modifierFlags: [])
      checkTime("00:05")
      tap("Set loop start A")
      tap("Forward 5 seconds")
      tap("Set loop end B")
      XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 4))
      captureNotebookShelf(mode + " lecture loop")
      tap("Pause")
      tap("Clear loop")
      XCTAssertFalse(app.buttons["Clear loop"].exists)
      tap("Transcript")
      let line = "00:05 A gradient points uphill"
      tap(line)
      XCTAssertTrue(app.buttons[line].firstMatch.isSelected)
      captureNotebookShelf(mode + " lecture transcript")
      let search = app.textFields["Search transcript"].firstMatch
      search.tap()
      search.typeText("gradient")
      XCTAssertTrue(app.buttons["00:00 River measurements"].waitForNonExistence(timeout: 4))
      tap(line)
      tap("transcript.excerpt.1")
      tap("Close transcript")
      playSavedExcerpt("00:05 - 00:09", in: app)
      app.terminate()
    }
    XCUIDevice.shared.orientation = .portrait
  }

  func testToolbarEnlargedGroupedMenusViewToggleAndCleanBackPop() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    device.orientation = pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }

    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()

    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }

    let book = app.buttons["book-Field notes"].firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 8))
    book.tap()
    revealDocumentControlsIfNeeded(app)

    let options = app.buttons["Document Options"].firstMatch
    XCTAssertTrue(options.waitForExistence(timeout: 8), app.debugDescription)

    // Verify large touch target sizes (>= 38pt wide, >= 44pt tall)
    XCTAssertGreaterThanOrEqual(options.frame.width, 38)
    XCTAssertGreaterThanOrEqual(options.frame.height, 44)

    let toggleName = pad ? "Switch to Document Only" : "Switch to Split View"
    let toggle = app.buttons[toggleName].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertGreaterThanOrEqual(toggle.frame.width, 38)
    // Placed immediately before the three-dot Document Options button
    XCTAssertLessThanOrEqual(toggle.frame.maxX, options.frame.minX + 1.5)
    XCTAssertGreaterThanOrEqual(toggle.frame.maxX, options.frame.minX - 6)
    capture(pad ? "iPad Split Toolbar" : "iPhone Document Toolbar")

    // Verify grouped menus stay strictly inside window bounds
    let readingTools = app.buttons["Reading Tools"].firstMatch
    if readingTools.exists {
      tapVisibleCenter(readingTools, in: app)
      let panel = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch
      XCTAssertTrue(panel.waitForExistence(timeout: 5), app.debugDescription)
      XCTAssertTrue(app.frame.contains(panel.frame), "Reading Tools popover must stay inside window")
      capture("Reading Tools Grouped Menu")
      let toc = app.buttons["Table of contents"].firstMatch
      XCTAssertTrue(toc.waitForExistence(timeout: 4))
      tapVisibleCenter(toc, in: app)
      let tocPanel = app.descendants(matching: .any)["pdf.contents"].firstMatch
      XCTAssertTrue(tocPanel.waitForExistence(timeout: 5))
      XCTAssertTrue(app.frame.contains(tocPanel.frame), "TOC popover must stay inside window")
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
      XCTAssertTrue(tocPanel.waitForNonExistence(timeout: 4))
    }

    let markupTools = app.buttons["Markup Tools"].firstMatch
    if markupTools.exists {
      tapVisibleCenter(markupTools, in: app)
      let panel = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch
      XCTAssertTrue(panel.waitForExistence(timeout: 5), app.debugDescription)
      XCTAssertTrue(app.frame.contains(panel.frame), "Markup Tools popover must stay inside window")
      capture("Markup Tools Grouped Menu")
      app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).tap()
      XCTAssertTrue(panel.waitForNonExistence(timeout: 4))
    }

    // Exercise View Mode toggle right before Document Options in both directions
    tapVisibleCenter(toggle, in: app)
    revealDocumentControlsIfNeeded(app)
    let oppositeToggle = app.buttons[pad ? "Switch to Split View" : "Switch to Document Only"].firstMatch
    XCTAssertTrue(oppositeToggle.waitForExistence(timeout: 5), app.debugDescription)
    capture(pad ? "iPad Document Only Toolbar" : "iPhone Split Toolbar")
    tapVisibleCenter(oppositeToggle, in: app)
    revealDocumentControlsIfNeeded(app)
    XCTAssertTrue(app.buttons[toggleName].waitForExistence(timeout: 5), app.debugDescription)

    // Tap Back and verify clean single return to Bookshelf with no phantom nav bar
    let back = app.buttons["Back"].firstMatch
    XCTAssertTrue(back.waitForExistence(timeout: 5))
    tapVisibleCenter(back, in: app)
    XCTAssertTrue(book.waitForExistence(timeout: 6), app.debugDescription)
    // Wait briefly to ensure no delayed phantom screen pops back in
    Thread.sleep(forTimeInterval: 1.0)
    XCTAssertTrue(book.exists && book.isHittable)
    XCTAssertFalse(app.navigationBars.buttons["Bookshelf"].exists, "Phantom navigation bar must not flash on back")
  }

  func testUnifiedMainPagesAndContextualSidebarSearch() {
    continueAfterFailure = false
    let pad = UIDevice.current.userInterfaceIdiom == .pad
    XCUIDevice.shared.orientation = pad ? .landscapeLeft : .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-emptyShelf", "-TestAppearance", "light"]
    app.launch()

    func capture(_ name: String) {
      let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }

    // 1) Document empty state + Help consolidated into ••• + shared trailing controls (List toggle) + unified search bar
    XCTAssertTrue(app.staticTexts["No Documents"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["Library help"].exists, "Standalone ? rail button should live inside ••• menu")
    func checkTrailingControls(_ page: String, listLabel: String) -> (recent: CGRect, name: CGRect, select: CGRect, list: CGRect)? {
      guard pad else { return nil }
      let recent = app.buttons["Recent"].firstMatch
      let name = app.buttons["Name"].firstMatch
      let select = app.buttons["Select"].firstMatch
      let list = app.buttons[listLabel].firstMatch
      XCTAssertTrue(recent.waitForExistence(timeout: 5), "\(page) missing Recent")
      XCTAssertTrue(name.exists, "\(page) missing Name")
      XCTAssertTrue(select.exists, "\(page) missing Select")
      XCTAssertTrue(list.exists, "\(page) missing \(listLabel)")
      // Verify zero horizontal overlap between controls
      XCTAssertLessThanOrEqual(recent.frame.maxX, name.frame.minX + 1, "\(page) Recent overlaps Name")
      XCTAssertLessThanOrEqual(name.frame.maxX + 4, select.frame.minX, "\(page) Name (\(name.frame)) overlaps or crowds Select (\(select.frame))")
      XCTAssertLessThanOrEqual(select.frame.maxX + 4, list.frame.minX, "\(page) Select (\(select.frame)) overlaps List (\(list.frame))")
      return (recent.frame, name.frame, select.frame, list.frame)
    }
    let docTrailing = checkTrailingControls("Document", listLabel: "Show document list")
    capture("01_Document")
    app.buttons["Search library"].firstMatch.tap()
    XCTAssertTrue(app.textFields["Search all folders and books"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(app.buttons["Close Search"].firstMatch.exists, "Document search bar must show × Close Search button")
    XCTAssertFalse(app.buttons["Cancel"].exists, "Search bar must use × Close Search, not Cancel")
    capture("01b_Document_Search")
    app.buttons["Close Search"].firstMatch.tap()
    XCTAssertTrue(app.textFields["Search all folders and books"].firstMatch.waitForNonExistence(timeout: 5))

    // 2) Study empty state + no redundant Search/Add buttons + identical trailing alignment + stable search typing
    app.buttons["library-Study"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["No Study Notebooks"].waitForExistence(timeout: 6))
    XCTAssertTrue(app.buttons["New Notebook"].exists)
    XCTAssertFalse(app.buttons["Search notebooks"].exists, "Study toolbar must not duplicate sidebar Search")
    XCTAssertFalse(app.buttons["Add"].exists, "Study toolbar must not duplicate top-left + New")
    if let doc = docTrailing, let study = checkTrailingControls("Study", listLabel: "Show notebook list") {
      XCTAssertEqual(doc.recent.minX, study.recent.minX, accuracy: 2.0, "Document vs Study Recent X mismatch")
      XCTAssertEqual(doc.name.minX, study.name.minX, accuracy: 2.0, "Document vs Study Name X mismatch")
      XCTAssertEqual(doc.select.minX, study.select.minX, accuracy: 2.0, "Document vs Study Select X mismatch")
      XCTAssertEqual(doc.select.minY, study.select.minY, accuracy: 2.0, "Document vs Study Select Y mismatch")
      XCTAssertEqual(doc.list.minX, study.list.minX, accuracy: 2.0, "Document vs Study List X mismatch")
    }
    capture("02_Study")
    app.buttons["Search library"].firstMatch.tap()
    let studySearch = app.textFields["Search Study"].firstMatch
    XCTAssertTrue(studySearch.waitForExistence(timeout: 5), app.debugDescription)
    studySearch.typeText("test")
    XCTAssertTrue(app.buttons["Close Search"].firstMatch.exists, "Study search bar must show × Close Search button")
    capture("02b_Study_Search")
    app.buttons["Close Search"].firstMatch.tap()
    XCTAssertTrue(studySearch.waitForNonExistence(timeout: 5))

    // 3) Notes empty state + top-left New pill + contextual sidebar search across Fleeting and Literature
    app.buttons["library-Notes"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Fleeting"].firstMatch.waitForExistence(timeout: 6))
    XCTAssertTrue(app.buttons["New Fleeting"].firstMatch.exists, "Notes must show top-left primary New button")
    capture("03_Notes")
    app.buttons["Search library"].firstMatch.tap()
    XCTAssertTrue(app.textFields["Search Fleeting"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    app.buttons["Literature"].firstMatch.tap()
    XCTAssertTrue(app.textFields["Search Literature"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    capture("03b_Notes_Literature_Search")
    app.buttons["Close Search"].firstMatch.tap()
    XCTAssertTrue(app.textFields["Search Literature"].firstMatch.waitForNonExistence(timeout: 5))

    // 4) Review empty state + no redundant Search/Add buttons + identical trailing alignment + stable search typing
    app.buttons["library-Review"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["No custom decks"].waitForExistence(timeout: 6))
    XCTAssertTrue(app.buttons["New Deck"].exists)
    XCTAssertFalse(app.buttons["Search review decks"].exists, "Review toolbar must not duplicate sidebar Search")
    XCTAssertFalse(app.buttons["Add"].exists, "Review toolbar must not duplicate top-left + New")
    if let doc = docTrailing, let review = checkTrailingControls("Review", listLabel: "Show review list") {
      XCTAssertEqual(doc.recent.minX, review.recent.minX, accuracy: 2.0, "Document vs Review Recent X mismatch")
      XCTAssertEqual(doc.name.minX, review.name.minX, accuracy: 2.0, "Document vs Review Name X mismatch")
      XCTAssertEqual(doc.select.minX, review.select.minX, accuracy: 2.0, "Document vs Review Select X mismatch")
      XCTAssertEqual(doc.select.minY, review.select.minY, accuracy: 2.0, "Document vs Review Select Y mismatch")
      XCTAssertEqual(doc.list.minX, review.list.minX, accuracy: 2.0, "Document vs Review List X mismatch")
    }
    capture("04_Review")
    app.buttons["Search library"].firstMatch.tap()
    let reviewSearch = app.textFields["Search card decks…"].firstMatch
    XCTAssertTrue(reviewSearch.waitForExistence(timeout: 5), app.debugDescription)
    reviewSearch.typeText("test")
    XCTAssertTrue(app.buttons["Close Search"].firstMatch.exists, "Review search bar must show × Close Search button")
    capture("04b_Review_Search")
    app.buttons["Close Search"].firstMatch.tap()
    XCTAssertTrue(reviewSearch.waitForNonExistence(timeout: 5))

    // 5) Reference empty state + top-left New pill + unified search bar with × close button
    app.buttons["library-Reference"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["No bibliography open"].waitForExistence(timeout: 6))
    XCTAssertTrue(app.buttons["New Bibliography…"].firstMatch.exists)
    XCTAssertFalse(app.textFields["Search Reference"].exists, "Reference search bar must be hidden until toggled")
    capture("05_Reference")
    app.buttons["Search library"].firstMatch.tap()
    XCTAssertTrue(app.textFields["Search Reference"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(app.buttons["Close Search"].firstMatch.exists, "Reference search bar must show × Close Search button")
    capture("05b_Reference_Search")
    app.buttons["Close Search"].firstMatch.tap()
    XCTAssertTrue(app.textFields["Search Reference"].firstMatch.waitForNonExistence(timeout: 5))
  }

  func testNativeSelectionHandleDragHidesAndRestoresToolbar() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest"]
    app.launch()
    let book = app.buttons["book-Field notes"].firstMatch
    XCTAssertTrue(book.waitForExistence(timeout: 12), app.debugDescription)
    book.tap()
    let collapse = app.buttons["Collapse study pane"].firstMatch
    if collapse.waitForExistence(timeout: 5) { tapVisibleCenter(collapse, in: app) }
    let page = app.otherElements["document.reading"].firstMatch
    XCTAssertTrue(page.waitForExistence(timeout: 8), app.debugDescription)

    // Hold a word on page 1 ("Select a sentence, then tap Excerpt...") to select it.
    let startWord = page.coordinate(withNormalizedOffset: CGVector(dx: 0.20, dy: 0.14))
    startWord.press(forDuration: 0.9)
    let bar = app.scrollViews["PDF selection actions"].firstMatch
    XCTAssertTrue(bar.waitForExistence(timeout: 5), app.debugDescription)

    // Drag across the sentence to adjust selection and verify toolbar restores on release.
    let dragStart = page.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.14))
    let dragEnd = page.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.18))
    dragStart.press(forDuration: 0.7, thenDragTo: dragEnd, withVelocity: .slow, thenHoldForDuration: 0.4)
    XCTAssertTrue(bar.waitForExistence(timeout: 5), app.debugDescription)
  }

  func testPomodoroSettingsDefaultAndControls() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleShelfFolders", "-cloudPickerTest"]
    app.launch()

    // Wait for -sampleShelfFolders fixture copying to finish before tapping Settings.
    let sampleBook = app.staticTexts["Field notes"].firstMatch
    XCTAssertTrue(sampleBook.waitForExistence(timeout: 15), app.debugDescription)

    let settingsButton = app.buttons["Settings"].firstMatch
    XCTAssertTrue(settingsButton.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertTrue(settingsButton.isEnabled && settingsButton.isHittable, app.debugDescription)
    settingsButton.tap()

    let toggle = app.switches["settings.pomodoro.enabled"].firstMatch
    XCTAssertTrue(toggle.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertEqual(toggle.value as? String, "1", "Pomodoro should be enabled by default on iOS")
    XCTAssertTrue(app.frame.contains(toggle.frame), "Toggle should stay inside app window")

    let durationValue = app.staticTexts["settings.pomodoro.durationValue"].firstMatch
    XCTAssertTrue(durationValue.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertEqual(durationValue.label, "25 min")

    let preset15 = app.buttons["settings.pomodoro.preset.15"].firstMatch
    XCTAssertTrue(preset15.waitForExistence(timeout: 5) && app.frame.contains(preset15.frame))
    preset15.tap()
    XCTAssertEqual(durationValue.label, "15 min")

    let preset45 = app.buttons["settings.pomodoro.preset.45"].firstMatch
    XCTAssertTrue(preset45.waitForExistence(timeout: 5) && app.frame.contains(preset45.frame))
    preset45.tap()
    XCTAssertEqual(durationValue.label, "45 min")

    captureNotebookShelf("Pomodoro settings iOS")

    let preset25 = app.buttons["settings.pomodoro.preset.25"].firstMatch
    preset25.tap()
    XCTAssertEqual(durationValue.label, "25 min")

    // Verify disabling hides active status/disables presets cleanly.
    toggle.tap()
    XCTAssertEqual(toggle.value as? String, "0")
    XCTAssertFalse(preset15.isEnabled)

    // Restore default enabled state.
    toggle.tap()
    XCTAssertEqual(toggle.value as? String, "1")
    XCTAssertTrue(preset15.isEnabled)

    app.buttons["Done"].firstMatch.tap()
  }

  func testPomodoroBreakAndImBackFlow() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = [
      "-isolatedStudyTest", "-sampleShelfFolders", "-cloudPickerTest",
      "-pomodoroTestSeconds", "2"
    ]
    app.launch()

    let sampleBook = app.buttons["book-Field notes"].firstMatch
    XCTAssertTrue(sampleBook.waitForExistence(timeout: 15), app.debugDescription)
    sampleBook.tap()

    let takeBreakButton = app.buttons["pomodoro.takeBreak"].firstMatch
    XCTAssertTrue(takeBreakButton.waitForExistence(timeout: 10), app.debugDescription)
    XCTAssertTrue(app.staticTexts["Time for a Break"].exists)
    XCTAssertTrue(app.buttons["pomodoro.snooze"].exists)
    XCTAssertTrue(app.frame.contains(takeBreakButton.frame))
    captureNotebookShelf("Pomodoro reminder popup iOS")

    // Tapping "Take a Break" keeps the popup visible and switches to "I'm Back".
    takeBreakButton.tap()
    let imBackButton = app.buttons["pomodoro.imBack"].firstMatch
    XCTAssertTrue(imBackButton.waitForExistence(timeout: 5), app.debugDescription)
    XCTAssertTrue(app.staticTexts["On a Break"].exists)
    XCTAssertFalse(app.buttons["pomodoro.snooze"].exists)
    XCTAssertFalse(app.buttons["pomodoro.takeBreak"].exists)
    XCTAssertTrue(app.frame.contains(imBackButton.frame))
    captureNotebookShelf("Pomodoro on a break iOS")

    // Tapping "I'm Back" dismisses the popup and restarts the timer.
    imBackButton.tap()
    XCTAssertTrue(imBackButton.waitForNonExistence(timeout: 5), app.debugDescription)
    XCTAssertFalse(app.staticTexts["On a Break"].exists)

    // Restarted timer fires again automatically after the configured interval.
    XCTAssertTrue(takeBreakButton.waitForExistence(timeout: 10), app.debugDescription)
  }

  func testPomodoroBackgroundAutoBreakReset() {
    continueAfterFailure = false
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = [
      "-isolatedStudyTest", "-sampleShelfFolders", "-cloudPickerTest",
      "-pomodoroTestSeconds", "4",
      "-pomodoroTestAutoBreakSeconds", "2"
    ]
    app.launch()

    let sampleBook = app.buttons["book-Field notes"].firstMatch
    XCTAssertTrue(sampleBook.waitForExistence(timeout: 15), app.debugDescription)
    sampleBook.tap()

    let takeBreakButton = app.buttons["pomodoro.takeBreak"].firstMatch
    XCTAssertTrue(takeBreakButton.waitForExistence(timeout: 10), app.debugDescription)

    // Background longer than the auto-break threshold (simulating leaving/locking).
    XCUIDevice.shared.press(.home)
    Thread.sleep(forTimeInterval: 2.8)
    app.activate()

    // Stale reminder must be dismissed and timer must restart from full duration.
    XCTAssertTrue(takeBreakButton.waitForNonExistence(timeout: 3), app.debugDescription)
    XCTAssertTrue(takeBreakButton.waitForExistence(timeout: 10), app.debugDescription)
  }

  func testMotionMenuReopenZoomRetargetAndCardFollowUp() {
    continueAfterFailure = false
    let device = XCUIDevice.shared
    let prior = device.orientation
    device.orientation = UIDevice.current.userInterfaceIdiom == .pad ? .landscapeLeft : .portrait
    defer { device.orientation = prior.isValidInterfaceOrientation ? prior : .portrait }

    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleReview"]
    app.launch()

    func wait(_ element: XCUIElement, _ format: String, timeout: TimeInterval = 6, _ message: String) {
      let predicate = format.hasSuffix("%") ? NSPredicate(format: "label == %@", format) : NSPredicate(format: format)
      let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
      XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: timeout), .completed, message)
    }

    let book = app.buttons["book-Field notes"].firstMatch
    wait(book, "exists == true && isHittable == true", timeout: 10, "Field notes book should appear")
    book.tap()
    chooseStudyMode("Map", in: app)
    if !app.buttons["Document Options"].exists { notebookSetting("Show document", in: app) }

    let options = app.buttons["Document Options"].firstMatch
    let panel = app.descendants(matching: .any)["notebook.actionPanel"].firstMatch
    let canvas = app.scrollViews["Mind map canvas"].firstMatch
    let zoomPercent = app.buttons["Map zoom percentage"].firstMatch
    let zoomIn = app.buttons["Zoom in"].firstMatch
    let zoomOut = app.buttons["Zoom out"].firstMatch
    let card = app.buttons["Active recall"].firstMatch

    wait(options, "exists == true && isHittable == true", timeout: 8, "Document Options should be visible in split view")
    wait(canvas, "exists == true", timeout: 8, "Mind map canvas should be visible in split view")
    wait(card, "exists == true && isHittable == true", timeout: 8, "Sample card should be visible")
    wait(zoomPercent, "exists == true && isHittable == true", timeout: 8, "Map zoom controls should be visible")

    // Open More menu in split view, retain a screenshot, then rapidly dismiss and reopen.
    tapVisibleCenter(options, in: app)
    wait(panel, "exists == true", "More menu should open")
    XCTAssertTrue(app.frame.contains(panel.frame), "More menu must stay inside app window")
    captureNotebookShelf("Split More menu open")

    for cycle in 1...2 {
      app.typeKey(".", modifierFlags: .command)
      wait(panel, "exists == false", "More menu should dismiss on cycle \(cycle)")
      tapVisibleCenter(options, in: app)
      wait(panel, "exists == true", "More menu should reopen on cycle \(cycle)")
      XCTAssertTrue(app.frame.contains(panel.frame), "Reopened More menu must stay inside app window")
    }
    app.typeKey(".", modifierFlags: .command)
    wait(panel, "exists == false", "More menu should dismiss before zoom retargeting")
    wait(options, "isHittable == true", "Document Options should stay hittable after dismissal")

    // Retarget map zoom in opposite directions without waiting between steps.
    tapVisibleCenter(zoomPercent, in: app)
    wait(zoomPercent, "100%", "Map zoom should reset to 100%")
    tapVisibleCenter(zoomIn, in: app)
    tapVisibleCenter(zoomIn, in: app)
    tapVisibleCenter(zoomOut, in: app)
    wait(zoomPercent, "120%", "Retargeted map zoom should settle at 120%")

    // Immediately interact with the map card after zoom retargeting.
    wait(card, "isHittable == true", "Sample card should remain hittable after zoom retargeting")
    XCTAssertTrue(canvas.frame.contains(card.frame), "Sample card should remain inside map canvas")
    tapVisibleCenter(card, in: app)
    wait(card, "selected == true", "Map card should select immediately after zoom retargeting")
    wait(app.buttons["Edit selected card"].firstMatch, "exists == true", "Card toolbar should appear immediately")
    wait(pdfTab(at: "2 / 2", in: app), "exists == true", "Selecting card should jump PDF pane to linked page")
  }

  func testPDFScaleAdaptsAcrossSplitAndDocumentSwitch() {
    continueAfterFailure = false
    guard UIDevice.current.userInterfaceIdiom == .pad else { return }
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .landscapeLeft
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }

    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()

    let heading = app.otherElements["Field notes"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 8), app.debugDescription)
    let splitPane = app.otherElements["document.pane"].firstMatch
    XCTAssertTrue(splitPane.waitForExistence(timeout: 5))
    let initialWidth = heading.frame.width
    let initialPaneWidth = splitPane.frame.width

    // Drag the divider first so ReaderPDFHost applies scaleFactor = fit
    // (which previously disabled PDFView.autoScales).
    let grip = app.descendants(matching: .any)["Resize panes"].firstMatch
    XCTAssertTrue(grip.waitForExistence(timeout: 5))
    let start = grip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    start.press(forDuration: 0.15, thenDragTo: start.withOffset(CGVector(dx: -80, dy: 0)))

    let resized = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      abs(splitPane.frame.width - initialPaneWidth) > 30
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [resized], timeout: 5), .completed)
    let resizedWidth = heading.frame.width
    let resizedPaneWidth = splitPane.frame.width
    XCTAssertGreaterThan(resizedWidth, initialWidth * 1.05,
                         "PDF heading should grow when widening split pane (\(initialWidth) -> \(resizedWidth))")

    // Switch Split View -> Document View (moves topBars out of the VStack,
    // changing both width and height).
    app.buttons["Collapse study pane"].firstMatch.tap()
    let reading = app.otherElements["document.reading"].firstMatch
    XCTAssertTrue(reading.waitForExistence(timeout: 5))
    let expanded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      heading.exists && heading.frame.width > resizedWidth * 1.2
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 5), .completed,
                   "PDF heading failed to expand in Document View (resized \(resizedWidth), now \(heading.frame.width))")
    let docWidth = heading.frame.width

    // Switch Document View -> Split View and verify scale shrinks back.
    app.typeKey("2", modifierFlags: .command)
    XCTAssertTrue(splitPane.waitForExistence(timeout: 5))
    let shrunken = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      heading.exists && heading.frame.width < docWidth * 0.8
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [shrunken], timeout: 5), .completed,
                   "PDF heading failed to shrink back in Split View (doc \(docWidth), now \(heading.frame.width), pane \(resizedPaneWidth))")
    let restoredSplitWidth = heading.frame.width
    XCTAssertEqual(restoredSplitWidth, resizedWidth, accuracy: 4,
                   "Restored Split View heading width should match previous Split View width")

    // Pinch in Split View (disables PDFView.autoScales), then switch to
    // Document View and verify scale still adapts to the full window width.
    splitPane.pinch(withScale: 1.5, velocity: 1)
    let zoomed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      heading.exists && heading.frame.width > restoredSplitWidth * 1.1
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [zoomed], timeout: 5), .completed)
    app.buttons["Collapse study pane"].firstMatch.tap()
    XCTAssertTrue(reading.waitForExistence(timeout: 5))
    let refitInDoc = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      heading.exists && abs(heading.frame.width - docWidth) <= 6
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [refitInDoc], timeout: 5), .completed,
                   "PDF heading failed to refit after pinch + Split->Document switch (expected ~\(docWidth), got \(heading.frame.width))")

    // Also switch back from Document View -> Split View with a pinch active
    // and verify Split View refits cleanly to the pane width.
    reading.pinch(withScale: 1.4, velocity: 1)
    let docZoomed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      heading.exists && heading.frame.width > docWidth * 1.1
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [docZoomed], timeout: 5), .completed)
    app.typeKey("2", modifierFlags: .command)
    XCTAssertTrue(splitPane.waitForExistence(timeout: 5))
    let refitInSplit = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      heading.exists && abs(heading.frame.width - resizedWidth) <= 6
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [refitInSplit], timeout: 5), .completed,
                   "PDF heading failed to refit after pinch + Document->Split switch (expected ~\(resizedWidth), got \(heading.frame.width))")
  }

  func testPhoneDocumentOnlyRotationAdaptsScale() {
    continueAfterFailure = false
    guard UIDevice.current.userInterfaceIdiom == .phone else { return }
    let device = XCUIDevice.shared
    let original = device.orientation
    device.orientation = .portrait
    defer { device.orientation = original.isValidInterfaceOrientation ? original : .portrait }

    let app = XCUIApplication()
    app.launchArguments = ["-isolatedStudyTest", "-sampleMapText"]
    app.launch()
    app.buttons["book-Field notes"].tap()

    let reading = app.otherElements["document.reading"].firstMatch
    let heading = app.otherElements["Field notes"].firstMatch
    XCTAssertTrue(heading.waitForExistence(timeout: 8), app.debugDescription)
    // Ensure Document Only mode even in landscape.
    app.typeKey("1", modifierFlags: .command)
    XCTAssertTrue(reading.waitForExistence(timeout: 5))

    let portraitWidth = heading.frame.width
    let portraitScreen = app.frame.width

    // Rotate Portrait -> Landscape
    device.orientation = .landscapeLeft
    let rotatedToLandscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      app.frame.width > portraitScreen * 1.4
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [rotatedToLandscape], timeout: 6), .completed)
    let landscapeAdapted = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      heading.exists && heading.frame.width > portraitWidth * 1.3
    }, object: nil)
    XCTAssertEqual(
      XCTWaiter.wait(for: [landscapeAdapted], timeout: 5),
      .completed,
      "PDF failed to adapt on Portrait->Landscape (portrait heading=\(portraitWidth), landscape heading=\(heading.frame.width), app=\(app.frame))"
    )
    let landscapeWidth = heading.frame.width

    // Rotate Landscape -> Portrait
    device.orientation = .portrait
    let rotatedToPortrait = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      app.frame.width < portraitScreen * 1.1
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [rotatedToPortrait], timeout: 6), .completed)
    let portraitAdapted = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      heading.exists && abs(heading.frame.width - portraitWidth) <= 8
    }, object: nil)
    XCTAssertEqual(
      XCTWaiter.wait(for: [portraitAdapted], timeout: 5),
      .completed,
      "PDF failed to adapt on Landscape->Portrait (expected ~\(portraitWidth), landscape=\(landscapeWidth), now=\(heading.frame.width), app=\(app.frame))"
    )

    // Zoom in and return to normal scale via double-tap (leaves autoScales = false),
    // then rotate again and verify scale still adapts cleanly.
    reading.doubleTap()
    let zoomedIn = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      heading.exists && heading.frame.width > portraitWidth * 1.2
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [zoomedIn], timeout: 5), .completed)
    reading.doubleTap()
    let returnedToFit = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      heading.exists && abs(heading.frame.width - portraitWidth) <= 8
    }, object: nil)
    XCTAssertEqual(XCTWaiter.wait(for: [returnedToFit], timeout: 5), .completed,
                   "Expected double-tap zoom out to return to fit width (~\(portraitWidth), got \(heading.frame.width))")

    device.orientation = .landscapeLeft
    let landscapeAfterZoom = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      heading.exists && heading.frame.width > portraitWidth * 1.3
    }, object: nil)
    XCTAssertEqual(
      XCTWaiter.wait(for: [landscapeAfterZoom], timeout: 5),
      .completed,
      "PDF failed to adapt after zoom round-trip on Portrait->Landscape (portrait=\(portraitWidth), now=\(heading.frame.width))"
    )
    device.orientation = .portrait
    let portraitAfterZoom = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      heading.exists && abs(heading.frame.width - portraitWidth) <= 8
    }, object: nil)
    XCTAssertEqual(
      XCTWaiter.wait(for: [portraitAfterZoom], timeout: 5),
      .completed,
      "PDF failed to adapt after zoom round-trip on Landscape->Portrait (expected ~\(portraitWidth), now=\(heading.frame.width))"
    )
  }
}
